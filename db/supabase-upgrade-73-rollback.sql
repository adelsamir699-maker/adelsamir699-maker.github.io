-- rollback for 73 (safe: the current client does not call v2)
begin;
drop function if exists public.mizan_stock_audit();
drop function if exists public.mizan_sync_batch_v2(jsonb,bigint);
drop table if exists public.stock_moves_applied;
commit;
