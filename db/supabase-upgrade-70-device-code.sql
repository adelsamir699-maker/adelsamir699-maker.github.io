create or replace function public.mizan_device_code_claim(p_org uuid, p_device text)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_settings jsonb;
  v_nb jsonb;
  v_map jsonb;
  v_code integer := 0;
  v_i integer;
begin
  if p_org is null or coalesce(btrim(p_device), '') = '' then
    raise exception 'device_code_claim: org and device are required';
  end if;
  if not exists (select 1 from profiles p where p.id = auth.uid() and p.org_id = p_org) then
    raise exception 'device_code_claim: not a member of this organization';
  end if;
  select coalesce(settings, '{}'::jsonb) into v_settings from organizations where id = p_org for update;
  if not found then
    raise exception 'device_code_claim: organization not found';
  end if;
  v_nb  := coalesce(v_settings->'numBlocks', '{}'::jsonb);
  v_map := coalesce(v_nb->'map', '{}'::jsonb);
  if v_map ? p_device then
    begin
      v_code := coalesce((v_map->>p_device)::int, 0);
    exception when others then
      v_code := 0;
    end;
    if v_code between 1 and 998 then
      return v_code;
    end if;
    v_code := 0;
  end if;
  for v_i in 1..998 loop
    if not exists (select 1 from jsonb_each_text(v_map) e where (e.value)::int = v_i) then
      v_code := v_i;
      exit;
    end if;
  end loop;
  if v_code = 0 then
    raise exception 'device_code_claim: all 998 device codes are in use';
  end if;
  v_map := v_map || jsonb_build_object(p_device, v_code);
  v_nb := v_nb || jsonb_build_object(
    'map', v_map,
    'names', coalesce(v_nb->'names', '{}'::jsonb),
    'v', coalesce((v_nb->>'v')::int, 1) + 1,
    'at', to_jsonb(now())
  );
  update organizations set settings = jsonb_set(v_settings, '{numBlocks}', v_nb, true) where id = p_org;
  return v_code;
end;
$$;
revoke all on function public.mizan_device_code_claim(uuid, text) from public;
grant execute on function public.mizan_device_code_claim(uuid, text) to authenticated;
