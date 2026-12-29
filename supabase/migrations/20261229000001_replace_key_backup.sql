-- Atomic recovery key replacement (ACC-05).
-- Rotates public.key_backups, private.password_resets, and (when two-factor is on) private.two_factor_resets
-- in one transaction under the same advisory lock used by password resets. ContentRootKey is never changed.
-- Clients still have no direct UPDATE/DELETE grant on public.key_backups.
-- Do not apply until the PR is merged and scripts/check-schema-invariants.sql returns zero rows.

create or replace function public.replace_key_backup(
  p_owner uuid,
  p_expected_key_id text,
  p_key_id text,
  p_backup jsonb,
  p_reset_key text,
  p_two_factor_reset_key text default null
) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  using_now uuid[];
  current_key_id text;
begin
  -- Same lock order as private.forget_password_reset and public.set_password_reset_key.
  perform pg_advisory_xact_lock(hashtextextended('password_reset:' || coalesce(me::text, ''), 0));
  if me is null or not gate.session_ok() then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  if p_owner is distinct from me then
    raise exception 'not yours' using errcode = '42501';
  end if;
  if p_expected_key_id is null or p_expected_key_id !~ '^[0-9a-f]{32}$'
     or p_key_id is null or p_key_id !~ '^[0-9a-f]{32}$'
     or p_key_id = p_expected_key_id then
    raise exception 'bad key id' using errcode = '22023';
  end if;
  if p_backup is null or jsonb_typeof(p_backup) <> 'object'
     or (p_backup ->> 'keyID') is distinct from p_key_id then
    raise exception 'bad backup' using errcode = '22023';
  end if;
  if p_reset_key is null or p_reset_key !~ '^[0-9a-f]{64}$' then
    raise exception 'bad reset key' using errcode = '22023';
  end if;

  select b.key_id into current_key_id
  from public.key_backups b
  where b.owner_id = me
  for update;
  if not found then
    raise exception 'no recovery key' using errcode = '42501';
  end if;
  -- Another device replaced it first; let the caller re-fetch without clobbering it.
  if current_key_id <> p_expected_key_id then
    return false;
  end if;

  using_now := private.confirmed_factors(me);
  if using_now <> '{}' then
    if p_two_factor_reset_key is null or p_two_factor_reset_key !~ '^[0-9a-f]{64}$' then
      raise exception 'bad two-factor reset key' using errcode = '22023';
    end if;
    if not exists (
      select 1
      from jsonb_array_elements(
        case jsonb_typeof(auth.jwt() -> 'amr') when 'array' then auth.jwt() -> 'amr' else '[]' end
      ) a
      where a ->> 'method' = 'totp' and (a ->> 'timestamp')::numeric > extract(epoch from now()) - 300
    ) then
      raise exception 'a fresh code is needed' using errcode = 'PT403';
    end if;
  end if;

  update public.key_backups
  set key_id = p_key_id,
      backup = p_backup
  where owner_id = me;

  insert into private.password_resets (owner_id, reset_key)
  values (me, decode(p_reset_key, 'hex'))
  on conflict (owner_id) do update
    set reset_key = excluded.reset_key,
        created_at = now();

  if using_now <> '{}' then
    insert into private.two_factor_resets (owner_id, reset_key, factors)
    values (me, decode(p_two_factor_reset_key, 'hex'), using_now)
    on conflict (owner_id) do update
      set reset_key = excluded.reset_key,
          factors = excluded.factors;
  else
    delete from private.two_factor_resets where owner_id = me;
  end if;
  delete from private.two_factor_challenges where owner_id = me;

  return true;
end $$;

revoke all on function public.replace_key_backup(uuid, text, text, jsonb, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.replace_key_backup(uuid, text, text, jsonb, text, text)
  to authenticated;
