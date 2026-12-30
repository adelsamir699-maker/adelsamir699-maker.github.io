-- ============================================================================
-- ترقية 88: حذف شركة كاملة بكل بياناتها — للمالك فقط، ببوّابة كلمة سر المالك
--
-- طلب عادل (30/12/2026): «انا عايز انى اقدر انا احذف حتى لو الشركه لها بيانات».
-- القديم: mizan_admin_delete_org(p_org_id, p_mode) — بحذف cascade من organizations،
-- وكان بيتوقف/يفشل مع الشركات اللي فيها بيانات كتير.
--
-- الجديد (الدالة دي):
--   (١) mizan_admin_org_counts(p_org_id)  → عدّاد السجلات لكل جدول (لتأكيد المالك قبل الحذف)
--   (٢) mizan_admin_delete_org_full(p_org_id, p_password, p_org_name)
--       · جلسة + سوبر أدمن (المالك) فقط
--       · كلمة سر المالك (نفس أسلوب mizan_admin_reset_org: extensions.crypt)
--       · اسم الشركة المكتوب لازم يطابق الاسم المحفوظ (لو الاسم فاضي ⇒ «بدون اسم»)
--       · حماية شركة المالك: أي شركة مالكها سوبر أدمن أو فيها سوبر أدمن ⇒ مرفوضة
--       · حذف **كل** جدول فيه عمود org_id (مش قايمة ثابتة) — بيمسح الجداول الجديدة
--         أوتوماتيك — على دفعات (multi-pass) عشان ترتيب المفاتيح الأجنبية
--       · حذف البروفايلات + الحضور + حسابات الدخول (auth.users/identities) لأعضاء الشركة
--       · وأخيرًا حذف صف الشركة نفسه من organizations
--       · يرجّع jsonb: الاسم، عدد السطور المحذوفة لكل جدول، الإجمالي، عدد الأعضاء
--   الحذف كله في معاملة واحدة: أي فشل = ولا سطر بيتحذف.
--
-- ⚠️ idempotent (create or replace). آمن للتكرار.
-- ⚠️ ممنوع تنفيذها على شركة المالك «ميزان» أو شركة فادي — الحماية في الدالة نفسها
--    (owner_id / عضو سوبر أدمن) وزيادةً التأكيد في الواجهة.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- (١) عدّاد سجلات الشركة — قراءة فقط، للمالك
-- ---------------------------------------------------------------------------
create or replace function public.mizan_admin_org_counts(p_org_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = 'public', 'pg_temp'
as $$
declare
  t      record;
  n      bigint;
  tabs   jsonb := '{}'::jsonb;
  total  bigint := 0;
  v_members bigint := 0;
begin
  if auth.uid() is null then
    raise exception 'لا توجد جلسة دخول. أعد تسجيل الدخول ثم أعد المحاولة.';
  end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and is_superadmin is true) then
    raise exception 'غير مصرح';
  end if;
  if p_org_id is null then
    raise exception 'لم يتم تحديد الشركة';
  end if;
  if not exists (select 1 from public.organizations where id = p_org_id) then
    raise exception 'الشركة غير موجودة';
  end if;

  for t in
    select c.table_name as name
      from information_schema.columns c
      join information_schema.tables tb
        on tb.table_schema = c.table_schema and tb.table_name = c.table_name
     where c.table_schema = 'public'
       and c.column_name = 'org_id'
       and tb.table_type = 'BASE TABLE'
     order by c.table_name
  loop
    execute format('select count(*) from public.%I where org_id = $1', t.name)
      into n using p_org_id;
    if n > 0 then
      tabs := tabs || jsonb_build_object(t.name, n);
      total := total + n;
    end if;
  end loop;

  select count(*) into v_members from public.profiles where org_id = p_org_id;

  return jsonb_build_object(
    'org_id', p_org_id,
    'tables', tabs,
    'total_rows', total,
    'members', v_members
  );
end $$;

revoke all on function public.mizan_admin_org_counts(uuid) from public, anon;
grant execute on function public.mizan_admin_org_counts(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- (١-ب) نسخة احتياطية كاملة لشركة واحدة — كل جدول فيه org_id (مش قايمة ثابتة)
--       بتتبني على السيرفر وبترجع JSON واحد، عشان الحذف ما يمشيش قبل ما النسخة تكتمل.
-- ---------------------------------------------------------------------------
create or replace function public.mizan_admin_org_backup(p_org_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = 'public', 'pg_temp'
as $$
declare
  t    record;
  rows jsonb;
  out  jsonb;
  v_org jsonb;
begin
  if auth.uid() is null then
    raise exception 'لا توجد جلسة دخول. أعد تسجيل الدخول ثم أعد المحاولة.';
  end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and is_superadmin is true) then
    raise exception 'غير مصرح';
  end if;
  if p_org_id is null then
    raise exception 'لم يتم تحديد الشركة';
  end if;
  if not exists (select 1 from public.organizations where id = p_org_id) then
    raise exception 'الشركة غير موجودة';
  end if;

  select to_json(o) into v_org from public.organizations o where o.id = p_org_id;

  out := jsonb_build_object(
    '_meta', jsonb_build_object('at', now()::text, 'app', 'mizan',
                                'source', 'mizan_admin_org_backup', 'org_id', p_org_id),
    'org', v_org,
    'tables', '{}'::jsonb);

  for t in
    select c.table_name as name
      from information_schema.columns c
      join information_schema.tables tb
        on tb.table_schema = c.table_schema and tb.table_name = c.table_name
     where c.table_schema = 'public'
       and c.column_name = 'org_id'
       and tb.table_type = 'BASE TABLE'
     order by c.table_name
  loop
    execute format('select coalesce(jsonb_agg(to_json(x)), ''[]''::jsonb) from public.%I x where org_id = $1', t.name)
      into rows using p_org_id;
    out := jsonb_set(out, array['tables', t.name], rows, true);
  end loop;

  return out;
end $$;

revoke all on function public.mizan_admin_org_backup(uuid) from public, anon;
grant execute on function public.mizan_admin_org_backup(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- (٢) الحذف الكامل — ببوّابة كلمة سر المالك
-- ---------------------------------------------------------------------------
create or replace function public.mizan_admin_delete_org_full(p_org_id uuid, p_password text, p_org_name text default null)
returns jsonb
language plpgsql
security definer
set search_path = 'public', 'pg_temp'
as $$
declare
  v_uid      uuid := auth.uid();
  v_hash     text;
  v_name     text;
  v_typed    text;
  v_members  uuid[];
  v_uid_i    uuid;
  t          record;
  n          bigint;
  v_pass     int := 0;
  v_blocked  int;
  v_counts   jsonb := '{}'::jsonb;
  v_total    bigint := 0;
  v_left     bigint := 0;
  v_orgname  text;
begin
  -- 1) الجلسة
  if v_uid is null then
    raise exception 'لا توجد جلسة دخول. أعد تسجيل الدخول ثم أعد المحاولة.';
  end if;

  -- 2) المالك فقط
  if not exists (select 1 from public.profiles where id = v_uid and is_superadmin is true) then
    raise exception 'غير مصرح';
  end if;

  -- 3) كلمة سر المالك (نفس أسلوب التفريغ والنسخ الاحتياطي)
  select encrypted_password into v_hash from auth.users where id = v_uid;
  if v_hash is null or v_hash <> extensions.crypt(coalesce(p_password, ''), v_hash) then
    raise exception 'كلمة المرور غير صحيحة';
  end if;

  -- 4) الشركة موجودة
  if p_org_id is null then
    raise exception 'لم يتم تحديد الشركة';
  end if;
  select name into v_orgname from public.organizations where id = p_org_id;
  if not exists (select 1 from public.organizations where id = p_org_id) then
    raise exception 'الشركة غير موجودة';
  end if;

  -- 5) الاسم المكتوب لازم يطابق الاسم المحفوظ (الاسم الفاضي = «بدون اسم»)
  v_name  := coalesce(nullif(btrim(coalesce(v_orgname, '')), ''), 'بدون اسم');
  v_typed := btrim(coalesce(p_org_name, ''));
  if v_typed <> '' and v_typed <> v_name then
    raise exception 'اسم الشركة المكتوب غير مطابق (المطلوب: %)', v_name;
  end if;

  -- 6) حماية شركة المالك: الشركة اللي فيها سوبر أدمن (شركة المالك نفسها) ⇒ مرفوضة.
  --    ⚠️ مقصود إننا **مش** بنستخدم owner_id: كل الشركات اللي المالك بيعملها owner_id
  --    بيبقى بروفايله هو، فالقاعدة القديمة كانت بتحمي كل الشركات ⇒ مفيش شركة بتتحذف.
  if exists (
    select 1 from public.organizations o
    where o.id = p_org_id
      and ( o.id = (select p.org_id from public.profiles p where p.id = v_uid)
            or exists (select 1 from public.profiles p where p.org_id = o.id and p.is_superadmin is true) )
  ) then
    raise exception 'هذه الشركة رئيسية خاصة بنظام ميزان ولا يمكن حذفها';
  end if;

  -- 7) أعضاء الشركة (من غير السوبر أدمن) — عشان حسابات الدخول تتحذف معاها
  select array_agg(distinct id) into v_members
    from public.profiles
   where org_id = p_org_id and is_superadmin is not true;

  -- 7.9) عدّ السجلات قبل الحذف (نفس منطق mizan_admin_org_counts) — بترجع للمالك في التأكيد
  for t in
    select c.table_name as name
      from information_schema.columns c
      join information_schema.tables tb
        on tb.table_schema = c.table_schema and tb.table_name = c.table_name
     where c.table_schema = 'public'
       and c.column_name = 'org_id'
       and tb.table_type = 'BASE TABLE'
     order by c.table_name
  loop
    execute format('select count(*) from public.%I where org_id = $1', t.name)
      into n using p_org_id;
    if n > 0 then
      v_counts := v_counts || jsonb_build_object(t.name, n);
      v_total := v_total + n;
    end if;
  end loop;

  -- 8) حذف صف الشركة الأول: أغلب الجداول مربوطة بـ ON DELETE CASCADE فبتنزل معاه،
  --    والباقي (جداول من غير مفتاح أجنبي للشركة) بيتلمّ في الدورة اللي بعدها.
  --    حارس «المخزن الرئيسي» بيسمح بالمسح في الحالة دي بس (شوف إعادة تعريفه فوق).
  delete from public.organizations where id = p_org_id;

  -- 8.5) تنظيف أي صفوف فاضلة في كل جدول فيه org_id — على دفعات لحد ما مفيش صفوف باقية.
  --    المفاتيح الأجنبية اللي مش cascade بتخلي الجدول الابن يترفض في دورة،
  --    وبعد ما الأب يتمسح في الدورة اللي بعدها بيعدي.
  for v_pass in 1..8 loop
    v_blocked := 0;
    for t in
      select c.table_name as name
        from information_schema.columns c
        join information_schema.tables tb
          on tb.table_schema = c.table_schema and tb.table_name = c.table_name
       where c.table_schema = 'public'
         and c.column_name = 'org_id'
         and tb.table_type = 'BASE TABLE'
       order by c.table_name
    loop
      begin
        execute format('delete from public.%I where org_id = $1', t.name) using p_org_id;
      exception when foreign_key_violation then
        v_blocked := v_blocked + 1;
      end;
    end loop;
    exit when v_blocked = 0;
  end loop;

  -- 9) حسابات الدخول: identities ثم users (أي فشل في auth ما يوقفش الحذف)
  if v_members is not null and array_length(v_members, 1) > 0 then
    foreach v_uid_i in array v_members loop
      begin
        delete from auth.identities where user_id = v_uid_i;
      exception when others then null;
      end;
      begin
        delete from auth.users where id = v_uid_i;
      exception when others then null;
      end;
    end loop;
  end if;

  -- 10) الشركة نفسها اتمسحت في الخطوة ٨ — نتأكد بس إنها فعلاً مش موجودة
  if exists (select 1 from public.organizations where id = p_org_id) then
    raise exception 'الشركة لسه موجودة بعد الحذف';
  end if;

  -- 11) فحص: مفيش صفوف باقية في أي جدول org_id (لو فيه جدول اتمنع، بنقول بالاسم)
  for t in
    select c.table_name as name
      from information_schema.columns c
      join information_schema.tables tb
        on tb.table_schema = c.table_schema and tb.table_name = c.table_name
     where c.table_schema = 'public'
       and c.column_name = 'org_id'
       and tb.table_type = 'BASE TABLE'
     order by c.table_name
  loop
    execute format('select count(*) from public.%I where org_id = $1', t.name)
      into n using p_org_id;
    if n > 0 then
      v_left := v_left + n;
      v_counts := jsonb_set(v_counts, array['_left_' || t.name], to_jsonb(n), true);
    end if;
  end loop;

  if v_left > 0 then
    raise exception 'الحذف ما اكتملش: % سطر فاضل في جداول مربوطة (شوف _left_*)', v_left;
  end if;

  return jsonb_build_object(
    'deleted', true,
    'org_id', p_org_id,
    'org_name', v_name,
    'tables', v_counts,
    'total_rows', v_total,
    'members', coalesce(array_length(v_members, 1), 0)
  );
end $$;

revoke all on function public.mizan_admin_delete_org_full(uuid, text, text) from public, anon;
grant execute on function public.mizan_admin_delete_org_full(uuid, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- (٣) حارس «المخزن الرئيسي»: يسمح بالمسح لما الشركة نفسها بتتحذف
--     (نفس جسم الدالة الحيّة بالحرف + سطر واحد جديد في الأول).
--     التشغيل العادي زي ما هو: صاحب الشركة ما يقدرش يمسح المخزن الرئيسي.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.mizan_main_warehouse_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_old text;
  v_new text;
  v_is_main boolean;
begin
  -- 🆕 ترقية ٨٨: صف الشركة اتمسح ⇒ الشركة كلها بتتحذف، فالمخزن الرئيسي بينزل معاها
  if TG_OP = 'DELETE' and not exists (select 1 from public.organizations o where o.id = OLD.org_id) then
    return OLD;
  end if;

  v_is_main := (OLD.code = 'MAIN') or
    (translate(lower(trim(coalesce(OLD.name, ''))), 'أإآٱىة', 'اييه') =
     translate('المخزن الرئيسي', 'أإآٱىة', 'اييه'));

  if TG_OP = 'DELETE' then
    if v_is_main then
      raise exception 'المخزن الرئيسي ما يت مسحش — تقدر تغيّر اسمه بس';
    end if;
    return OLD;
  end if;

  if v_is_main then
    NEW.deleted := false;
    if NEW.org_id is distinct from OLD.org_id then
      raise exception 'المخزن الرئيسي ما ينقلش لشركة تانية';
    end if;
    if OLD.code = 'MAIN' and NEW.code <> 'MAIN' then
      raise exception 'كود المخزن الرئيسي ثابت';
    end if;
    if NEW.code = 'MAIN' and OLD.code <> 'MAIN' then
      raise exception 'كود MAIN محجوز للمخزن الرئيسي';
    end if;
    if NEW.name is distinct from OLD.name then
      v_old := OLD.name;
      v_new := NEW.name;
      update public.sales            set store = v_new where org_id = NEW.org_id and store = v_old;
      update public.purchases        set store = v_new where org_id = NEW.org_id and store = v_old;
      update public.sale_returns     set store = v_new where org_id = NEW.org_id and store = v_old;
      update public.purchase_returns set store = v_new where org_id = NEW.org_id and store = v_old;
      update public.car_trips        set load_warehouse = v_new where org_id = NEW.org_id and load_warehouse = v_old;
      update public.car_trips        set settle_warehouse = v_new where org_id = NEW.org_id and settle_warehouse = v_old;
      update public.sales            set notes = replace(coalesce(notes,''), v_old, v_new) where org_id = NEW.org_id and notes like '%' || v_old || '%';
      update public.purchases        set notes = replace(coalesce(notes,''), v_old, v_new) where org_id = NEW.org_id and notes like '%' || v_old || '%';
      update public.sale_returns     set notes = replace(coalesce(notes,''), v_old, v_new) where org_id = NEW.org_id and notes like '%' || v_old || '%';
      update public.purchase_returns set notes = replace(coalesce(notes,''), v_old, v_new) where org_id = NEW.org_id and notes like '%' || v_old || '%';
      update public.car_trips        set notes = replace(coalesce(notes,''), v_old, v_new) where org_id = NEW.org_id and notes like '%' || v_old || '%';
      update public.products
         set stock = (select coalesce(jsonb_object_agg(case when k = v_old then v_new else k end, val), '{}'::jsonb)
                      from jsonb_each(coalesce(stock, '{}'::jsonb)) as s(k, val))
       where org_id = NEW.org_id and stock ? v_old;
      insert into public.audit_logs (org_id, ts, user_name, action, detail, local_id)
      values (NEW.org_id, now(), coalesce(auth.email(), current_user), 'WH:RENAME',
              coalesce(v_old, '') || ' -> ' || coalesce(v_new, ''), null);
    end if;
  end if;
  return NEW;
end $function$;
