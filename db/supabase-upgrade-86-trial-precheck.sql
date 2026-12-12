-- ============================================================================
-- Upgrade 86 — فحص مسبق للتسجيل التجريبي (بدون إنشاء أي حساب)
-- السبب: صفحة التسجيل كانت بتنشئ حساب auth الأول وبعدها mizan_trial_register
-- بيرفض (رقم مستخدم / اسم مستخدم موجود)، فكان بيفضل حساب يتيم في auth.users
-- واسم المستخدم بيتحجز من غير شركة.
-- الحل: دالة قراءة فقط بترجع سبب الرفض قبل signUp، ومحمية بتوكن صفحة التسجيل
-- (نفس توكن mizan_trial_public) علشان ميبقاش فيه أوراكل لعد الأرقام.
-- إضافي بحت: مش بتغيّر أي جدول ولا أي دالة موجودة.
-- ============================================================================

create or replace function public.mizan_trial_precheck(p_phone text, p_username text, p_token text default null)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  r public.program_settings;
  v_phone text := regexp_replace(coalesce(p_phone,''), '[^0-9]', '', 'g');
  v_user  text := lower(btrim(coalesce(p_username,'')));
begin
  select * into r from public.program_settings where id = 1;
  if r.id is null or not coalesce(r.trial_enabled,false) then
    return jsonb_build_object('ok', false, 'reason', 'closed');
  end if;
  if r.trial_token is not null and coalesce(p_token,'') <> r.trial_token then
    return jsonb_build_object('ok', false, 'reason', 'token');
  end if;

  if left(v_phone,2) = '20' and length(v_phone) = 12 then v_phone := '0' || substr(v_phone,3); end if;
  if left(v_phone,3) = '002' and length(v_phone) = 13 then v_phone := '0' || substr(v_phone,4); end if;

  if exists (select 1 from public.organizations o
              where regexp_replace(coalesce(o.phone,''), '[^0-9]','','g') = v_phone) then
    return jsonb_build_object('ok', false, 'reason', 'phone_taken');
  end if;

  if v_user <> '' and exists (select 1 from auth.users u where u.email = v_user || '@mizan.app') then
    return jsonb_build_object('ok', false, 'reason', 'user_taken');
  end if;

  return jsonb_build_object('ok', true);
end $function$;

revoke all on function public.mizan_trial_precheck(text,text,text) from public;
grant execute on function public.mizan_trial_precheck(text,text,text) to anon, authenticated;

-- rollback
-- drop function if exists public.mizan_trial_precheck(text,text,text);
