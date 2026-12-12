-- ============================================================================
-- ترقية ٨٥ — «التسجيل التجريبي الذاتي + تحكم المالك» (فرع feature/trial-registration)
-- ----------------------------------------------------------------------------
-- طلب المالك (12/12): مفتاح تشغيل/إيقاف للتسجيل الذاتي، مدة التجربة بالأيام (قابلة
--   للتعديل وتمس الجديد فقط)، سقف عدد فواتير حساب التجربة، لينك تسجيل قابل للمشاركة،
--   وقائمة بالمسجّلين في لوحة المالك. والحساب يُنشأ تلقائيًا ببيانات العميل لحظة
--   التسجيل (اسم المحفظة = اسم الشركة، شجرة حسابات بصفر أرصدة، يدخل البرنامج جاهزًا).
--   والتجربة تنتهي لوحدها ⇒ قراءة فقط والبيانات محفوظة.
--
-- ماذا تفعل هذه الترقية:
--   ١) جدول جديد سطر واحد `program_settings` (مفتاح + أيام + سقف + توكن). لا لمس لأي
--      جدول قائم، ولا عمود، ولا صف بيانات.
--   ٢) `mizan_trial_settings_get/save` — للمالك ومساعِديه (نفس `mizan_invite_manager`).
--   ٣) `mizan_trial_public` — anon: هل التسجيل مفتوح (بلا أي رقم عن مدة التجربة).
--   ٤) `mizan_trial_register` — إنشاء شركة تجربة + ملف مالك + شجرة الحسابات (نفس بذور
--      `create_org_and_profile` بصفر أرصدة، قرار ٤٤) داخل معاملة واحدة.
--   ٥) `mizan_org_writable` + حراسة على `mizan_sync_batch_v2` (الدالة القديمة تتحوّل
--      `_inner` ويُمنع نداءها مباشرة) ⇒ انتهاء التجربة أو بلوغ السقف = رفض الكتابة
--      برسالة عربية، والقراءة شغالة، والبيانات كما هي.
--
-- ملاحظات:
--   • الملف بلا begin/commit (نمط ٢٤/٦٤/٨٤) — المشغّل يفتح معاملة واحدة.
--   • إضافي فقط: لا تعديل لجدول أو دالة قائمة عدا إعادة تسمية دالة المزامنة + غلاف.
--   • الرجوع: db/supabase-upgrade-85-rollback.sql
-- ============================================================================

-- (١) جدول الإعدادات — سطر واحد
create table if not exists public.program_settings (
  id integer primary key default 1 check (id = 1),
  trial_enabled boolean not null default false,
  trial_days integer not null default 14 check (trial_days between 1 and 365),
  trial_invoice_cap integer not null default 50 check (trial_invoice_cap between 1 and 100000),
  trial_token text,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
insert into public.program_settings (id) values (1) on conflict (id) do nothing;
alter table public.program_settings enable row level security;
revoke all on public.program_settings from public, anon, authenticated;
comment on table public.program_settings is
  'إعدادات برنامج ميزان العامة (ترقية ٨٥): مفتاح التسجيل التجريبي + مدة التجربة + سقف الفواتير + توكن اللينك. الوصول عبر الدوال فقط.';

-- (٢) قراءة الإعدادات — للمالك ومساعِديه
create or replace function public.mizan_trial_settings_get()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare r public.program_settings;
begin
  if not public.mizan_invite_manager() then raise exception 'غير مصرح'; end if;
  select * into r from public.program_settings where id = 1;
  return jsonb_build_object(
    'enabled', coalesce(r.trial_enabled,false),
    'days', coalesce(r.trial_days,14),
    'cap', coalesce(r.trial_invoice_cap,50),
    'token', r.trial_token,
    'updated_at', r.updated_at
  );
end $function$;

-- (٣) حفظ الإعدادات — للمالك ومساعِديه
create or replace function public.mizan_trial_settings_save(p_enabled boolean, p_days integer, p_cap integer, p_rotate boolean default false)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare v_tok text; v_old text;
begin
  if not public.mizan_invite_manager() then raise exception 'غير مصرح'; end if;
  if p_days is null or p_days < 1 or p_days > 365 then
    raise exception 'مدة التجربة لازم تكون من ١ إلى ٣٦٥ يوم';
  end if;
  if p_cap is null or p_cap < 1 or p_cap > 100000 then
    raise exception 'سقف الفواتير لازم يكون من ١ إلى ١٠٠٠٠٠';
  end if;
  select trial_token into v_old from public.program_settings where id = 1;
  v_tok := v_old;
  if v_tok is null or coalesce(p_rotate,false) then
    v_tok := lower(substr(md5(random()::text || clock_timestamp()::text), 1, 16));
  end if;
  update public.program_settings
     set trial_enabled = coalesce(p_enabled,false),
         trial_days = p_days,
         trial_invoice_cap = p_cap,
         trial_token = v_tok,
         updated_at = now(),
         updated_by = auth.uid()
   where id = 1;
  return public.mizan_trial_settings_get();
end $function$;

-- (٤) بوابة عامة للتسجيل — بلا أي رقم عن مدة التجربة
create or replace function public.mizan_trial_public(p_token text default null)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare r public.program_settings;
begin
  select * into r from public.program_settings where id = 1;
  if r.id is null or not coalesce(r.trial_enabled,false) then
    return jsonb_build_object('ok', false, 'reason', 'closed');
  end if;
  if r.trial_token is not null and coalesce(p_token,'') <> r.trial_token then
    return jsonb_build_object('ok', false, 'reason', 'token');
  end if;
  return jsonb_build_object('ok', true);
end $function$;

-- (٥) إنشاء حساب تجربة كامل داخل معاملة واحدة
create or replace function public.mizan_trial_register(p_shop text, p_name text, p_phone text, p_username text, p_token text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_set public.program_settings;
  v_shop text := nullif(btrim(coalesce(p_shop,'')), '');
  v_name text := nullif(btrim(coalesce(p_name,'')), '');
  v_phone text := regexp_replace(coalesce(p_phone,''), '\s', '', 'g');
  v_user text := lower(nullif(btrim(coalesce(p_username,'')), ''));
  v_end date;
begin
  if v_uid is null then raise exception 'لا توجد جلسة دخول. أعد المحاولة.'; end if;
  if exists (select 1 from public.profiles p where p.id = v_uid) then
    raise exception 'الحساب ده عنده شركة بالفعل. سجّل الدخول من البرنامج.';
  end if;

  select * into v_set from public.program_settings where id = 1;
  if v_set.id is null or not coalesce(v_set.trial_enabled,false) then
    raise exception 'التسجيل التجريبي مقفول حاليًا.';
  end if;
  if v_set.trial_token is not null and coalesce(p_token,'') <> v_set.trial_token then
    raise exception 'لينك التسجيل غير صالح. اطلب اللينك من إدارة البرنامج.';
  end if;

  if v_shop is null then raise exception 'اكتب اسم المحل أو الشركة.'; end if;
  if v_name is null then raise exception 'اكتب اسمك.'; end if;
  if v_phone !~ '^01[0125][0-9]{8}$' then raise exception 'رقم الموبايل مش صحيح (١١ رقم يبدأ بـ 010/011/012/015).'; end if;
  if v_user is null or v_user !~ '^[a-z0-9_]{3,20}$' then raise exception 'اسم المستخدم لازم ٣-٢٠ حرف إنجليزي أو رقم أو _.'; end if;

  if exists (select 1 from public.organizations o where regexp_replace(coalesce(o.phone,''), '\s','','g') = v_phone) then
    raise exception 'الرقم ده مستخدم بالفعل. كل رقم بياخد تجربة واحدة.';
  end if;
  if exists (select 1 from public.profiles p where lower(coalesce(p.login_name,'')) = v_user)
     or exists (select 1 from auth.users u where lower(u.email) = v_user || '@mizan.app') then
    raise exception 'اسم المستخدم محجوز. جرّب اسم تاني.';
  end if;

  v_end := current_date + coalesce(v_set.trial_days,14);

  insert into public.organizations (name, phone, plan, plan_status, plan_start, plan_end, owner_id, invite_code, features)
  values (v_shop, v_phone, 'trial', 'active', current_date, v_end, v_uid,
          upper(substr(md5(random()::text),1,8)),
          jsonb_build_object('invoiceCap', coalesce(v_set.trial_invoice_cap,50), 'trial', true))
  returning id into v_org;

  insert into public.profiles (id, org_id, full_name, role, login_name)
  values (v_uid, v_org, v_name, 'admin', v_user);

  insert into public.accounts (org_id, local_id, code, name_ar, type, parent_id, opening_debit, opening_credit, is_active) values
    (v_org, 1, '1', 'الأصول', 'group', NULL, 0, 0, true),
    (v_org, 2, '11', 'الأصول المتداولة', 'group', NULL, 0, 0, true),
    (v_org, 3, '111', 'الصناديق النقدية', 'asset', NULL, 0, 0, true),
    (v_org, 4, '112', 'البنوك', 'asset', NULL, 0, 0, true),
    (v_org, 5, '113', 'المحافظ الإلكترونية', 'asset', NULL, 0, 0, true),
    (v_org, 6, '114', 'المخزون', 'asset', NULL, 0, 0, true),
    (v_org, 7, '115', 'مديونيات العملاء', 'asset', NULL, 0, 0, true),
    (v_org, 8, '12', 'الأصول الثابتة', 'group', NULL, 0, 0, true),
    (v_org, 9, '13', 'الالتزامات', 'group', NULL, 0, 0, true),
    (v_org, 10, '131', 'الالتزامات المتداولة', 'liability', NULL, 0, 0, true),
    (v_org, 11, '132', 'مستحقات الموردين', 'liability', NULL, 0, 0, true),
    (v_org, 12, '133', 'ضريبة المبيعات المستحقة', 'liability', NULL, 0, 0, true),
    (v_org, 13, '14', 'حقوق الملكية', 'group', NULL, 0, 0, true),
    (v_org, 14, '141', 'رأس المال', 'equity', NULL, 0, 0, true),
    (v_org, 15, '142', 'الأرباح المحتجزة', 'equity', NULL, 0, 0, true),
    (v_org, 16, '2', 'الإيرادات', 'group', NULL, 0, 0, true),
    (v_org, 17, '21', 'إيرادات المبيعات', 'revenue', NULL, 0, 0, true),
    (v_org, 18, '22', 'إيرادات أخرى', 'revenue', NULL, 0, 0, true),
    (v_org, 19, '3', 'المصروفات', 'group', NULL, 0, 0, true),
    (v_org, 20, '31', 'مصروفات عمومية وإدارية', 'expense', NULL, 0, 0, true),
    (v_org, 21, '32', 'إيجارات وما شابه', 'expense', NULL, 0, 0, true);

  insert into public.treasury (org_id, local_id, name, type, opening_balance, balance, is_active)
  values (v_org, 1, 'الصندوق الرئيسي', 'cash', 0, 0, true);

  return jsonb_build_object('ok', true, 'org_id', v_org, 'plan_end', v_end);
end $function$;

-- (٦) هل الشركة قابلة للكتابة؟ (انتهاء التجربة = قراءة فقط)
create or replace function public.mizan_org_writable(p_org uuid)
 returns jsonb
 language sql
 stable
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
  select case
    when o.id is null then jsonb_build_object('ok', false, 'reason', 'لا توجد شركة للجلسة')
    when coalesce(o.plan,'') = 'trial' and o.plan_end is not null and current_date > o.plan_end
      then jsonb_build_object('ok', false, 'reason', 'انتهت فترة التجربة (' || to_char(o.plan_end,'YYYY-MM-DD') || '). البيانات محفوظة، والحساب للقراءة فقط. للاستمرار كلّم إدارة ميزان.')
    else jsonb_build_object('ok', true)
  end
  from (select * from public.organizations where id = p_org) o
  union all
  select jsonb_build_object('ok', false, 'reason', 'لا توجد شركة للجلسة')
  where not exists (select 1 from public.organizations where id = p_org)
  limit 1;
$function$;

-- سقف الفواتير لحساب تجربة
create or replace function public.mizan_trial_invoice_cap_hit(p_org uuid)
 returns boolean
 language sql
 stable
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
  select coalesce(
    (select (o.features->>'invoiceCap')::int is not null
            and (o.features->>'invoiceCap')::int > 0
            and (select count(*) from public.sales s where s.org_id = p_org) >= (o.features->>'invoiceCap')::int
       from public.organizations o where o.id = p_org),
    false);
$function$;

-- (٧) حراسة المزامنة: الدالة الحيّة تتحوّل _inner + غلاف يفحص قبل التنفيذ
do $do$
begin
  if to_regprocedure('public.mizan_sync_batch_v2_inner(jsonb,bigint)') is null then
    execute 'alter function public.mizan_sync_batch_v2(jsonb,bigint) rename to mizan_sync_batch_v2_inner';
  end if;
end $do$;
revoke all on function public.mizan_sync_batch_v2_inner(jsonb,bigint) from public, anon, authenticated;

create or replace function public.mizan_sync_batch_v2(p_ops jsonb, p_epoch bigint default null)
 returns jsonb
 language plpgsql
 security invoker
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_org uuid := public.current_org();
  v_w jsonb;
begin
  if v_org is null then raise exception 'مزامنة v2: لا توجد شركة للجلسة' using errcode='42501'; end if;
  v_w := public.mizan_org_writable(v_org);
  if not coalesce((v_w->>'ok')::boolean, false) then
    raise exception '%', coalesce(v_w->>'reason','الكتابة مقفولة') using errcode='42501';
  end if;
  if exists (
    select 1 from jsonb_array_elements(coalesce(p_ops,'[]'::jsonb)) e
     where e->>'table' = 'sales' and jsonb_array_length(coalesce(e->'rows','[]'::jsonb)) > 0
  ) and public.mizan_trial_invoice_cap_hit(v_org) then
    raise exception 'وصلت لسقف عدد الفواتير المسموح في حساب التجربة. البيانات محفوظة وتقدر تكمل بعد ترقية الحساب.' using errcode='42501';
  end if;
  return public.mizan_sync_batch_v2_inner(p_ops, p_epoch);
end $function$;

-- (٨) الصلاحيات
revoke all on function public.mizan_trial_settings_get() from public, anon;
revoke all on function public.mizan_trial_settings_save(boolean,integer,integer,boolean) from public, anon;
revoke all on function public.mizan_trial_register(text,text,text,text,text) from public, anon;
revoke all on function public.mizan_trial_public(text) from public;
revoke all on function public.mizan_org_writable(uuid) from public, anon;
revoke all on function public.mizan_trial_invoice_cap_hit(uuid) from public, anon;
revoke all on function public.mizan_sync_batch_v2(jsonb,bigint) from public, anon;

grant execute on function public.mizan_trial_settings_get() to authenticated;
grant execute on function public.mizan_trial_settings_save(boolean,integer,integer,boolean) to authenticated;
grant execute on function public.mizan_trial_register(text,text,text,text,text) to authenticated;
grant execute on function public.mizan_trial_public(text) to anon, authenticated;
grant execute on function public.mizan_org_writable(uuid) to authenticated;
grant execute on function public.mizan_trial_invoice_cap_hit(uuid) to authenticated;
grant execute on function public.mizan_sync_batch_v2(jsonb,bigint) to authenticated;

-- (٩) فحص ذاتي
do $do$
declare v int;
begin
  select count(*) into v from public.program_settings where id = 1;
  if v <> 1 then raise exception 'ترقية ٨٥: جدول الإعدادات مش سطر واحد'; end if;
  if to_regprocedure('public.mizan_sync_batch_v2_inner(jsonb,bigint)') is null then
    raise exception 'ترقية ٨٥: الدالة الداخلية للمزامنة مش موجودة';
  end if;
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                  where n.nspname='public' and p.proname='mizan_trial_register') then
    raise exception 'ترقية ٨٥: دالة التسجيل مش موجودة';
  end if;
end $do$;

-- (١٠) قائمة المسجّلين في التجربة — للمالك ومساعِديه
create or replace function public.mizan_trial_signups()
 returns table (org_id uuid, shop text, owner_name text, phone text, username text,
                plan_start date, plan_end date, invoices bigint, status text, created_at timestamptz)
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
           o.created_at
      from public.organizations o
     where coalesce(o.plan,'') = 'trial'
     order by o.created_at desc;
end $function$;
revoke all on function public.mizan_trial_signups() from public, anon;
grant execute on function public.mizan_trial_signups() to authenticated;

-- (١١) تحكم المالك في حساب تجربة واحد: تمديد المدة / إغلاق وفتح
create or replace function public.mizan_trial_extend(p_org uuid, p_days integer)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare v_end date;
begin
  if not public.mizan_invite_manager() then raise exception 'غير مصرح'; end if;
  if p_days is null or p_days < 1 or p_days > 365 then raise exception 'عدد الأيام لازم من ١ إلى ٣٦٥'; end if;
  if not exists (select 1 from public.organizations where id = p_org and coalesce(plan,'') = 'trial') then
    raise exception 'الشركة دي مش حساب تجربة';
  end if;
  update public.organizations
     set plan_end = greatest(coalesce(plan_end, current_date), current_date) + p_days,
         plan_status = 'active'
   where id = p_org
   returning plan_end into v_end;
  return jsonb_build_object('ok', true, 'plan_end', v_end);
end $function$;

create or replace function public.mizan_trial_close(p_org uuid, p_close boolean)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
begin
  if not public.mizan_invite_manager() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from public.organizations where id = p_org and coalesce(plan,'') = 'trial') then
    raise exception 'الشركة دي مش حساب تجربة';
  end if;
  update public.organizations
     set plan_status = case when coalesce(p_close,true) then 'suspended' else 'active' end,
         locked = coalesce(p_close,true)
   where id = p_org;
  return jsonb_build_object('ok', true, 'closed', coalesce(p_close,true));
end $function$;

revoke all on function public.mizan_trial_extend(uuid,integer) from public, anon;
revoke all on function public.mizan_trial_close(uuid,boolean) from public, anon;
grant execute on function public.mizan_trial_extend(uuid,integer) to authenticated;
grant execute on function public.mizan_trial_close(uuid,boolean) to authenticated;
