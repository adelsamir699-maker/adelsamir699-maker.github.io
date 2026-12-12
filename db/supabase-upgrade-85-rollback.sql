-- رجوع ترقية ٨٥ — يعيد المزامنة لوضعها ويحذف كل ما أضافته الترقية.
do $do$
begin
  if to_regprocedure('public.mizan_sync_batch_v2_inner(jsonb,bigint)') is not null then
    drop function if exists public.mizan_sync_batch_v2(jsonb,bigint);
    execute 'alter function public.mizan_sync_batch_v2_inner(jsonb,bigint) rename to mizan_sync_batch_v2';
    grant execute on function public.mizan_sync_batch_v2(jsonb,bigint) to authenticated;
  end if;
end $do$;
drop function if exists public.mizan_trial_invoice_cap_hit(uuid);
drop function if exists public.mizan_org_writable(uuid);
drop function if exists public.mizan_trial_register(text,text,text,text,text);
drop function if exists public.mizan_trial_public(text);
drop function if exists public.mizan_trial_settings_save(boolean,integer,integer,boolean);
drop function if exists public.mizan_trial_settings_get();
drop table if exists public.program_settings;
