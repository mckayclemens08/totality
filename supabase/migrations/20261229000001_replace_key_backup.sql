-- Atomic recovery key replacement (ACC-05, Closing item 25).
-- Rotates public.key_backups, private.password_resets, and (when two-factor is on) private.two_factor_resets
-- in one transaction under the same advisory lock used by password resets. ContentRootKey is never changed.
-- Clients CANNOT call these functions directly: only the replace-key-backup edge function (service_role)
-- calls them after verifying an Ed25519 signature by the OLD recovery key's reset credential over a
-- one-time challenge naming the owner, old key ID, new key ID, backup digest, and new reset keys.
-- Do not apply until the PR is merged and scripts/check-schema-invariants.sql returns zero rows.

create table if not exists private.key_backup_replace_uses (
  challenge  bytea primary key check (octet_length(challenge) = 32),
  owner_id   uuid not null references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now()
);
create index if not exists key_backup_replace_uses_owner on private.key_backup_replace_uses (owner_id);
alter table private.key_backup_replace_uses enable row level security;
drop policy if exists key_backup_replace_uses_no_direct_access on private.key_backup_replace_uses;
create policy key_backup_replace_uses_no_direct_access on private.key_backup_replace_uses for all to authenticated
  using (false) with check (false);
revoke all on private.key_backup_replace_uses from public, anon, authenticated, service_role;

-- Returns the current backup ID and password-reset public key for server-side signature verification.
create or replace function public.key_backup_replace_lookup(p_user uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'key_id', b.key_id,
    'reset_key', encode(r.reset_key, 'hex')
  )
  from public.key_backups b
  join private.password_resets r on r.owner_id = b.owner_id
  where b.owner_id = p_user
$$;

-- Atomically verifies the expected backup ID, expected old reset key, one-time challenge, and (when 2FA
-- is active) fresh TOTP proof before rotating key_backups, password_resets, and two_factor_resets.
create or replace function public.replace_key_backup(
  p_owner uuid,
  p_expected_key_id text,
  p_expected_reset_key text,
  p_challenge_hash text,
  p_key_id text,
  p_backup jsonb,
  p_reset_key text,
  p_two_factor_reset_key text default null,
  p_has_fresh_totp boolean default false
) returns text
language plpgsql security definer set search_path = '' as $$
declare
  using_now uuid[];
  current_key_id text;
  current_reset_key text;
begin
  if p_owner is null then
    raise exception 'missing owner' using errcode = '22023';
  end if;
  -- Same lock order as private.forget_password_reset and public.set_password_reset_key.
  perform pg_advisory_xact_lock(hashtextextended('password_reset:' || p_owner::text, 0));

  if p_expected_key_id is null or p_expected_key_id !~ '^[0-9a-f]{32}$'
     or p_key_id is null or p_key_id !~ '^[0-9a-f]{32}$'
     or p_key_id = p_expected_key_id then
    raise exception 'bad key id' using errcode = '22023';
  end if;
  if p_expected_reset_key is null or p_expected_reset_key !~ '^[0-9a-f]{64}$'
     or p_reset_key is null or p_reset_key !~ '^[0-9a-f]{64}$'
     or p_challenge_hash is null or p_challenge_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'bad key or challenge' using errcode = '22023';
  end if;
  if p_backup is null or jsonb_typeof(p_backup) <> 'object'
     or (p_backup ->> 'keyID') is distinct from p_key_id then
    raise exception 'bad backup' using errcode = '22023';
  end if;

  select b.key_id into current_key_id
  from public.key_backups b
  where b.owner_id = p_owner
  for update;
  if not found then
    return 'refused';
  end if;
  if current_key_id <> p_expected_key_id then
    return 'conflict';
  end if;

  select encode(r.reset_key, 'hex') into current_reset_key
  from private.password_resets r
  where r.owner_id = p_owner
  for update;
  if not found or current_reset_key <> p_expected_reset_key then
    return 'refused';
  end if;

  delete from private.key_backup_replace_uses where created_at < now() - interval '1 day';
  insert into private.key_backup_replace_uses (challenge, owner_id)
  values (decode(p_challenge_hash, 'hex'), p_owner)
  on conflict do nothing;
  if not found then
    return 'replayed';
  end if;

  using_now := private.confirmed_factors(p_owner);
  if using_now <> '{}' then
    if not coalesce(p_has_fresh_totp, false) then
      raise exception 'a fresh code is needed' using errcode = 'PT403';
    end if;
    if p_two_factor_reset_key is null or p_two_factor_reset_key !~ '^[0-9a-f]{64}$' then
      raise exception 'bad two-factor reset key' using errcode = '22023';
    end if;
  end if;

  update public.key_backups
  set key_id = p_key_id,
      backup = p_backup
  where owner_id = p_owner;

  insert into private.password_resets (owner_id, reset_key)
  values (p_owner, decode(p_reset_key, 'hex'))
  on conflict (owner_id) do update
    set reset_key = excluded.reset_key,
        created_at = now();

  if using_now <> '{}' then
    insert into private.two_factor_resets (owner_id, reset_key, factors)
    values (p_owner, decode(p_two_factor_reset_key, 'hex'), using_now)
    on conflict (owner_id) do update
      set reset_key = excluded.reset_key,
          factors = excluded.factors;
  else
    delete from private.two_factor_resets where owner_id = p_owner;
  end if;
  delete from private.two_factor_challenges where owner_id = p_owner;

  return 'replaced';
end $$;

revoke all on function public.key_backup_replace_lookup(uuid),
  public.replace_key_backup(uuid, text, text, text, text, jsonb, text, text, boolean)
  from public, anon, authenticated, service_role;
grant execute on function public.key_backup_replace_lookup(uuid),
  public.replace_key_backup(uuid, text, text, text, text, jsonb, text, text, boolean)
  to service_role;
