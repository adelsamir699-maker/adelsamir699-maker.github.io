-- رجوع ترقية ٨٥ — يرجع دالة المزامنة لجسمها الأصلي حرفيًا ويحذف كل ما أضافته الترقية.
-- الجسم الأصلي محفوظ في db/supabase-upgrade-85-sync-original.sql (بصمة md5 276a1514d576d34d8c911cf9b79f3ef6 · 3587 حرفًا).
\i supabase-upgrade-85-sync-original.sql
drop function if exists public.mizan_trial_close(uuid,boolean);
drop function if exists public.mizan_trial_extend(uuid,integer);
drop function if exists public.mizan_trial_signups();
drop function if exists public.mizan_trial_invoice_cap_hit(uuid);
drop function if exists public.mizan_org_writable(uuid);
drop function if exists public.mizan_trial_register(text,text,text,text,text);
drop function if exists public.mizan_trial_public(text);
drop function if exists public.mizan_trial_settings_save(boolean,integer,integer,boolean);
drop function if exists public.mizan_trial_settings_get();
drop table if exists public.program_settings;
