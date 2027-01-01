-- ACC-07. Old clients keep their existing registration and column grants.
-- Only the definer functions can write these fields. A binding identifies the
-- exact set of sessions the person saw before confirming sign-out.
alter table public.devices
  add column native_sessions uuid[] not null default '{}',
  add column native_binding uuid,
  add column native_matrix text;

create function public.bind_native_device(p_owner uuid, p_key bytea, p_name text, p_platform text, p_matrix text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  sid uuid := public.current_session_id();
  d public.devices%rowtype;
  live uuid[];
begin
  if me is null or me is distinct from p_owner or sid is null or not gate.session_ok()
     or exists (select 1 from public.web_browsers where session_id = sid)
     or p_matrix is not null and p_matrix !~ '^[A-Za-z0-9_.-]{1,64}$' then
    raise exception 'invalid device session' using errcode = '42501';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(me::text, 0));
  perform 1 from auth.sessions where id = sid and user_id = me for update;
  if not found then raise exception 'session ended' using errcode = '42501'; end if;
  if exists (select 1 from public.devices where owner_id = me and sid = any(native_sessions) and device_pub <> p_key) then
    raise exception 'session already linked' using errcode = '42501';
  end if;
  select * into d from public.devices where owner_id = me and device_pub = p_key
    order by created_at, id limit 1 for update;
  if not found then
    insert into public.devices(owner_id, name, platform, device_pub)
      values (me, p_name, p_platform, p_key) returning * into d;
  end if;
  select array_agg(id order by id) into live from auth.sessions
    where user_id = me and (id = sid or id = any(d.native_sessions));
  update public.devices set native_sessions = live, last_seen_at = now(),
    native_matrix = coalesce(p_matrix, d.native_matrix),
    native_binding = case when d.native_sessions = live and (p_matrix is null or p_matrix = d.native_matrix)
                          then d.native_binding else gen_random_uuid() end
    where id = d.id;
end $$;

-- Keep the binding for retry if Matrix is unreachable. A new sign-in changes
-- it, so an old confirmation can never end or remove a replacement session.
create function public.revoke_native_device(p_id uuid, p_binding uuid, p_finish boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  sid uuid := public.current_session_id();
  d public.devices%rowtype;
begin
  if me is null or sid is null or not gate.session_ok() or p_binding is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(me::text, 0));
  select * into d from public.devices
    where owner_id = me and id = p_id and native_binding = p_binding for update;
  if not found or sid = any(d.native_sessions) or cardinality(d.native_sessions) = 0 then
    raise exception 'device changed' using errcode = '42501';
  end if;
  if p_finish then
    if exists (select 1 from auth.sessions where user_id = me and id = any(d.native_sessions)) then
      raise exception 'session still active' using errcode = '42501';
    end if;
    delete from public.devices where id = d.id and owner_id = me;
  else
    delete from auth.sessions where user_id = me and id = any(d.native_sessions) and id <> sid;
  end if;
end $$;

revoke all on function public.bind_native_device(uuid, bytea, text, text, text),
  public.revoke_native_device(uuid, uuid, boolean) from public, anon;
grant execute on function public.bind_native_device(uuid, bytea, text, text, text),
  public.revoke_native_device(uuid, uuid, boolean) to authenticated;

-- Direct owner deletes from earlier clients must end all bound sessions too.
create function private.end_native_sessions() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from auth.sessions where user_id = old.owner_id and id = any(old.native_sessions);
  return old;
end $$;
revoke all on function private.end_native_sessions() from public, anon, authenticated, service_role;
create trigger end_native_sessions after delete on public.devices
  for each row execute function private.end_native_sessions();
