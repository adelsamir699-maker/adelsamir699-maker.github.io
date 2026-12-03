-- 84: each stock move records the document (type + number) that caused it. Backward compatible:
-- old clients omit the fields (stored as NULL). Run on the web project. Rollback = 73 function body again.
begin;
alter table public.stock_moves_applied add column if not exists doc_type text;
alter table public.stock_moves_applied add column if not exists doc_ref text;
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
    insert into public.stock_moves_applied(org_id, move_uid, product_local_id, wh, kind, amount, doc_type, doc_ref)
      values (v_org, v_uid, v_pl, v_wh, v_kind, v_amt, left(nullif(v_m->>'doc_type',''),60), left(nullif(v_m->>'doc_ref',''),120)) on conflict do nothing;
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
commit;
