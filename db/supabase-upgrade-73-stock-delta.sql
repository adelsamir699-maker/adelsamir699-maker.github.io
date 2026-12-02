-- 73: server-side additive stock (Phase 2). DRAFT, not applied.
-- Problem: mizan_sync_batch upserts ABSOLUTE products.stock/stock_qty, so two devices overwrite each other.
-- Fix: a v2 entry point. Same single transaction, same body (calls mizan_sync_batch), plus:
--   (1) products rows that already exist on the server keep the SERVER stock (client stock ignored);
--       new products take the client stock as their opening value.
--   (2) a pseudo table "stock_moves" carries deltas/sets. Each move has a client uid; the ledger makes it idempotent.
-- Old mizan_sync_batch is untouched, so the current client keeps working. Nothing changes until the client calls v2.
begin;

create table if not exists public.stock_moves_applied (
  org_id uuid not null,
  move_uid text not null,
  product_local_id bigint,
  wh text,
  kind text,
  amount numeric,
  applied_at timestamptz not null default now(),
  primary key (org_id, move_uid)
);
alter table public.stock_moves_applied enable row level security;
drop policy if exists sma_select on public.stock_moves_applied;
create policy sma_select on public.stock_moves_applied for select using (org_id = public.current_org());
drop policy if exists sma_insert on public.stock_moves_applied;
create policy sma_insert on public.stock_moves_applied for insert with check (org_id = public.current_org());
grant insert on public.stock_moves_applied to authenticated;
grant select on public.stock_moves_applied to authenticated;

create or replace function public.mizan_sync_batch_v2(p_ops jsonb, p_epoch bigint default null)
returns jsonb language plpgsql security invoker set search_path to 'public','pg_temp' as $f$
declare
  v_org uuid := public.current_org();
  v_op jsonb; v_ops jsonb := '[]'::jsonb; v_moves jsonb := '[]'::jsonb;
  v_rows jsonb; v_newrows jsonb; v_row jsonb; v_ex record;
  v_res jsonb; v_m jsonb; v_uid text; v_pl bigint; v_wh text; v_kind text; v_amt numeric;
  v_applied int; v_stock jsonb; v_total numeric; v_cnt_applied int := 0;
begin
  if v_org is null then raise exception 'مزامنة v2: لا توجد شركة للجلسة' using errcode='42501'; end if;
  if p_ops is null or jsonb_typeof(p_ops) <> 'array' then raise exception 'مزامنة v2: p_ops يجب أن يكون مصفوفة' using errcode='22023'; end if;
  -- split the stock_moves pseudo table out; rewrite products rows
  for v_op in select value from jsonb_array_elements(p_ops) loop
    if v_op->>'table' = 'stock_moves' then
      v_moves := v_moves || coalesce(v_op->'rows','[]'::jsonb);
    elsif v_op->>'table' = 'products' then
      v_newrows := '[]'::jsonb;
      for v_row in select value from jsonb_array_elements(coalesce(v_op->'rows','[]'::jsonb)) loop
        select p.stock, p.stock_qty into v_ex from public.products p
          where p.org_id = v_org and (p.id = nullif(v_row->>'id','')::uuid or p.local_id = nullif(v_row->>'local_id','')::bigint)
          order by (p.id = nullif(v_row->>'id','')::uuid) desc nulls last limit 1;
        if found then
          v_row := jsonb_set(jsonb_set(v_row, '{stock}', coalesce(v_ex.stock,'{}'::jsonb)), '{stock_qty}', to_jsonb(coalesce(v_ex.stock_qty,0)));
        end if;
        v_newrows := v_newrows || jsonb_build_array(v_row);
      end loop;
      v_ops := v_ops || jsonb_build_array(jsonb_set(v_op, '{rows}', v_newrows));
    else
      v_ops := v_ops || jsonb_build_array(v_op);
    end if;
  end loop;
  if jsonb_array_length(v_moves) > 5000 then raise exception 'مزامنة v2: حركات مخزون كثيرة' using errcode='22023'; end if;
  -- existing body, same transaction (it also checks the reset epoch)
  v_res := public.mizan_sync_batch(v_ops, p_epoch);
  -- apply moves in order, idempotent
  for v_m in select value from jsonb_array_elements(v_moves) loop
    v_uid := v_m->>'uid'; v_pl := nullif(v_m->>'product_local_id','')::bigint;
    v_wh := v_m->>'wh'; v_kind := coalesce(v_m->>'kind','delta');
    v_amt := case when v_kind='set' then (v_m->>'value')::numeric else (v_m->>'delta')::numeric end;
    if v_uid is null or v_pl is null or v_wh is null or v_amt is null or v_kind not in ('delta','set') then
      raise exception 'مزامنة v2: حركة مخزون ناقصة' using errcode='22023';
    end if;
    insert into public.stock_moves_applied(org_id, move_uid, product_local_id, wh, kind, amount)
      values (v_org, v_uid, v_pl, v_wh, v_kind, v_amt) on conflict do nothing;
    get diagnostics v_applied = row_count;
    if v_applied = 1 then
      select stock into v_stock from public.products where org_id=v_org and local_id=v_pl for update;
      if not found then raise exception 'مزامنة v2: صنف غير موجود %', v_pl using errcode='22023'; end if;
      v_stock := coalesce(v_stock,'{}'::jsonb);
      v_stock := jsonb_set(v_stock, array[v_wh], to_jsonb(round(case when v_kind='set' then v_amt
                  else coalesce((v_stock->>v_wh)::numeric,0) + v_amt end, 2)), true);
      select coalesce(sum(value::numeric),0) into v_total from jsonb_each_text(v_stock);
      update public.products set stock = v_stock, stock_qty = round(v_total,2) where org_id=v_org and local_id=v_pl;
      v_cnt_applied := v_cnt_applied + 1;
    end if;
  end loop;
  return v_res || jsonb_build_object('stock_moves_applied', v_cnt_applied);
end $f$;
revoke all on function public.mizan_sync_batch_v2(jsonb,bigint) from public;
grant execute on function public.mizan_sync_batch_v2(jsonb,bigint) to authenticated;

-- read-only consistency check: stock_qty must equal the sum of the per-warehouse map
create or replace function public.mizan_stock_audit()
returns table(local_id bigint, code text, stock_qty numeric, map_sum numeric)
language sql stable security invoker set search_path to 'public','pg_temp' as $a$
  select p.local_id, p.code, p.stock_qty, s.t from public.products p
  cross join lateral (select coalesce(sum(value::numeric),0) t from jsonb_each_text(coalesce(p.stock,'{}'::jsonb))) s
  where p.org_id = public.current_org() and coalesce(p.deleted,false)=false and abs(p.stock_qty - s.t) > 0.005
$a$;
grant execute on function public.mizan_stock_audit() to authenticated;
commit;
