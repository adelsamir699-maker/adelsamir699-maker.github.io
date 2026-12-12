-- ============================================================================
-- Upgrade 87 — تحكم المالك في كل حساب تجربة على حدة:
--   (١) مدة التجربة (تاريخ نهاية محدد)
--   (٢) سقف الفواتير لهذا الحساب
--   (٣) عدد المستخدمين المسموح بيهم لهذا الحساب (max_members)
-- القيود: شركة تجربة فقط، ودالة mizan_invite_manager (سوبر أدمن) فقط.
-- كل القيم اختيارية: اللي يتبعت null يفضل زي ما هو.
-- ============================================================================

create or replace function public.mizan_trial_update(
  p_org uuid,
  p_plan_end date default null,
  p_invoice_cap integer default null,
  p_max_members integer default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_feat jsonb;
  v_end date;
  v_cap integer;
  v_max integer;
begin
  if not public.mizan_invite_manager() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from public.organizations where id = p_org and coalesce(plan,'') = 'trial') then
    raise exception 'الشركة دي مش حساب تجربة';
  end if;

  if p_plan_end is not null and (p_plan_end < current_date - 365 or p_plan_end > current_date + 365) then
    raise exception 'تاريخ النهاية لازم يكون خلال سنة من النهاردة';
  end if;
  if p_invoice_cap is not null and (p_invoice_cap < 0 or p_invoice_cap > 100000) then
    raise exception 'سقف الفواتير لازم يكون من ٠ إلى ١٠٠٠٠٠';
  end if;
  if p_max_members is not null and (p_max_members < 1 or p_max_members > 50) then
    raise exception 'عدد المستخدمين لازم يكون من ١ إلى ٥٠';
  end if;

  update public.organizations o
     set plan_end    = coalesce(p_plan_end, o.plan_end),
         features    = case when p_invoice_cap is null then o.features
                            else jsonb_set(coalesce(o.features,'{}'::jsonb), '{invoiceCap}', to_jsonb(p_invoice_cap), true)
                       end,
         max_members = coalesce(p_max_members, o.max_members)
   where o.id = p_org
   returning o.features, o.plan_end, o.max_members into v_feat, v_end, v_max;

  v_cap := nullif(v_feat->>'invoiceCap','')::int;

  return jsonb_build_object('ok', true, 'plan_end', v_end, 'invoice_cap', v_cap, 'max_members', v_max);
end $function$;

revoke all on function public.mizan_trial_update(uuid,date,integer,integer) from public, anon;
grant execute on function public.mizan_trial_update(uuid,date,integer,integer) to authenticated;

-- قائمة الحسابات التجريبية بقت ترجّع كمان سقف الفواتير وعدد المستخدمين
-- (تغيير أعمدة الإرجاع لازم drop + create، والاتنين في نفس المعاملة).
drop function if exists public.mizan_trial_signups();

create or replace function public.mizan_trial_signups()
 returns table (org_id uuid, shop text, owner_name text, phone text, username text,
                plan_start date, plan_end date, invoices bigint, status text, created_at timestamptz,
                first_invoice_hours numeric, invoice_cap integer, max_members integer)
 language plpgsql
 stable
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
begin
  if not public.mizan_invite_manager() then raise exception 'غير مصرح'; end if;
  return query
    select o.id, o.name,
           (select p.full_name from public.profiles p where p.org_id = o.id and p.role = 'admin' limit 1),
           o.phone,
           (select p.login_name from public.profiles p where p.org_id = o.id and p.role = 'admin' limit 1),
           o.plan_start, o.plan_end,
           (select count(*) from public.sales s where s.org_id = o.id),
           case
             when o.plan_status = 'suspended' then 'موقوفة'
             when o.plan_end is not null and current_date > o.plan_end then 'منتهية'
             else 'شغالة'
           end,
           o.created_at,
           (select round(extract(epoch from (min(s.created_at) - o.created_at)) / 3600.0, 1)
              from public.sales s where s.org_id = o.id),
           nullif(o.features->>'invoiceCap','')::int,
           o.max_members
      from public.organizations o
     where coalesce(o.plan,'') = 'trial'
     order by o.created_at desc;
end $function$;

revoke all on function public.mizan_trial_signups() from public, anon;
grant execute on function public.mizan_trial_signups() to authenticated;

-- rollback:
-- drop function if exists public.mizan_trial_update(uuid,date,integer,integer);
-- (وإعادة إنشاء mizan_trial_signups بالنسخة القديمة من db/supabase-upgrade-85-trial-signup.sql)
