-- A forgotten password, replaced with the recovery key (owner, 2026-12-25; docs/simpler-setup.md). The iPhone
-- makes a signing key from the recovery key and puts the public half here. It opens nothing and says nothing
-- about the recovery key. The password-reset edge function checks a signature against it.
create table private.password_resets (
  owner_id   uuid primary key references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  reset_key  bytea not null check (octet_length(reset_key) = 32),
  created_at timestamptz not null default now()
);
alter table private.password_resets enable row level security;
create policy password_resets_no_direct_access on private.password_resets for all to authenticated
  using (false) with check (false);
revoke all on private.password_resets from public, anon, authenticated, service_role;

-- A challenge that was answered. Kept past the time it runs out, so none ever works twice, even once the same key is
-- back on file. `counts` until the account server turns the password down.
create table private.password_reset_uses (
  challenge  bytea primary key check (octet_length(challenge) = 32),
  owner_id   uuid not null references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  counts     boolean not null default true,
  created_at timestamptz not null default now()
);
create index on private.password_reset_uses (owner_id);
alter table private.password_reset_uses enable row level security;
create policy password_reset_uses_no_direct_access on private.password_reset_uses for all to authenticated
  using (false) with check (false);
revoke all on private.password_reset_uses from public, anon, authenticated, service_role;

-- Any change of password takes the key off file, whoever made it and however. So a key put here by someone who
-- had the old password dies with that password. The owner's iPhone puts its own back.
-- When it's a reset, this same change also ends every session, tells paired browsers to wipe themselves, and stops the
-- recovery key standing in for an authenticator until a code confirms it again. So the recovery key alone never gets
-- past two-factor, and a reset that fails changes none of it. Any change within ten minutes of a reset counts as one, so
-- two resets at once, or one that lands late, can't leave a session behind.
create function private.forget_password_reset() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  -- Taken by `set_password_reset_key` too, so a key can't slip in between a new password and the end of its sessions.
  perform pg_advisory_xact_lock(hashtextextended('password_reset:' || new.id::text, 0));
  delete from private.password_resets where owner_id = new.id;
  if exists (select 1 from private.password_reset_uses u
             where u.owner_id = new.id and u.counts and u.created_at > now() - interval '10 minutes') then
    -- In the order `two_factor_reset_finish` takes them, so the two never wait on each other.
    update public.web_browsers set removed_at = now() where owner_id = new.id and removed_at is null;
    delete from auth.sessions where user_id = new.id;
    delete from private.two_factor_resets where owner_id = new.id;
    delete from private.two_factor_challenges where owner_id = new.id;
  end if;
  return null;
end $$;
revoke all on function private.forget_password_reset() from public, anon, authenticated, service_role;
create trigger forget_password_reset after update of encrypted_password on auth.users
  for each row when (old.encrypted_password is distinct from new.encrypted_password)
  execute function private.forget_password_reset();

-- Puts the key on file, only where there's none. One already there is never replaced: only a new password clears
-- it. True when the key on file is this one, so the iPhone can say when it isn't.
-- `p_owner` is who the iPhone made it for, so one that arrives after someone else signed in does nothing.
create function public.set_password_reset_key(p_owner uuid, p_key text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  -- First, so the session is checked after any new password that was on its way.
  perform pg_advisory_xact_lock(hashtextextended('password_reset:' || coalesce(me::text, ''), 0));
  if me is null or not gate.session_ok() then raise exception 'not signed in' using errcode = '42501'; end if;
  if p_owner is distinct from me then raise exception 'not yours' using errcode = '42501'; end if;
  if p_key is null or p_key !~ '^[0-9a-f]{64}$' then raise exception 'bad key' using errcode = '22023'; end if;
  if not exists (select 1 from public.key_backups b where b.owner_id = me) then
    raise exception 'no recovery key' using errcode = '42501';
  end if;
  -- An existing registration can be checked even after the sign-in has aged.
  if exists (select 1 from private.password_resets where owner_id = me) then
    return exists (select 1 from private.password_resets where owner_id = me and reset_key = decode(p_key, 'hex'));
  end if;
  if not exists (
    select 1 from jsonb_array_elements(auth.jwt()->'amr') a
    where a->>'method' = 'password' and jsonb_typeof(a->'timestamp') = 'number'
      and (a->>'timestamp')::numeric between extract(epoch from now()) - 900 and extract(epoch from now())
  ) or (exists (select 1 from auth.mfa_factors where user_id = me and status = 'verified')
    and not exists (
      select 1 from jsonb_array_elements(auth.jwt()->'amr') a
      where a->>'method' = 'totp' and jsonb_typeof(a->'timestamp') = 'number'
        and (a->>'timestamp')::numeric between extract(epoch from now()) - 300 and extract(epoch from now())
    )) then
    raise exception 'fresh sign-in required' using errcode = 'PT428';
  end if;
  insert into private.password_resets (owner_id, reset_key) values (me, decode(p_key, 'hex')) on conflict (owner_id) do nothing;
  return exists (select 1 from private.password_resets r where r.owner_id = me and r.reset_key = decode(p_key, 'hex'));
end $$;

-- The rest is for the password-reset edge function alone.

-- Whose key to check a signature against. Null when there's no such account or no key, which the function
-- answers exactly as it answers a wrong signature.
create function public.password_reset_lookup(p_username text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('user', u.id, 'key', encode(r.reset_key, 'hex'))
  from auth.users u join private.password_resets r on r.owner_id = u.id
  where u.email = lower(p_username) || '@totality.invalid'
$$;

-- After the signature checked out: takes the challenge, once, while the key it was signed with is still on file. False
-- means it was used before or the key has gone.
create function public.password_reset_claim(p_user uuid, p_key text, p_challenge text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if p_challenge is null or p_challenge !~ '^[0-9a-f]{64}$' then raise exception 'bad challenge' using errcode = '22023'; end if;
  -- One at a time for an account, and never beside a change of password.
  perform 1 from private.password_resets r where r.owner_id = p_user and encode(r.reset_key, 'hex') = p_key for update;
  if not found then return false; end if;
  delete from private.password_reset_uses where created_at < now() - interval '1 day';
  insert into private.password_reset_uses (challenge, owner_id) values (decode(p_challenge, 'hex'), p_user) on conflict do nothing;
  return found;
end $$;

-- The account server wouldn't take the password this challenge was for, so nothing changed.
create function public.password_reset_refused(p_user uuid, p_challenge text) returns void
language sql security definer set search_path = '' as $$
  update private.password_reset_uses set counts = false
  where owner_id = p_user and challenge = decode(p_challenge, 'hex')
$$;

revoke all on function public.set_password_reset_key(uuid, text), public.password_reset_lookup(text),
  public.password_reset_claim(uuid, text, text), public.password_reset_refused(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.set_password_reset_key(uuid, text) to authenticated;
grant execute on function public.password_reset_lookup(text), public.password_reset_claim(uuid, text, text),
  public.password_reset_refused(uuid, text) to service_role;

-- Separate budgets for issuing challenges and attempting proofs. Only domain-separated
-- MACs reach the database. Locks serialize the two rolling windows across workers.
create table private.reset_attempts (
  account_hash text not null,
  address_hash text not null,
  created_at timestamptz not null default now()
);
create index on private.reset_attempts(account_hash, created_at);
create index on private.reset_attempts(address_hash, created_at);
create index on private.reset_attempts(created_at);
alter table private.reset_attempts enable row level security;
create policy attempts_closed on private.reset_attempts for all to authenticated using(false) with check(false);
revoke all on private.reset_attempts from public, anon, authenticated, service_role;

create function public.password_reset_attempt(p_account text, p_address text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if p_account !~ '^[0-9a-f]{64}$' or p_address !~ '^[0-9a-f]{64}$' then return false; end if;
  perform pg_advisory_xact_lock(1, hashtext(p_account));
  perform pg_advisory_xact_lock(2, hashtext(p_address));
  delete from private.reset_attempts where created_at <= now() - interval '1 day';
  if (select count(*) from private.reset_attempts where account_hash=p_account and created_at > now()-interval '1 hour') >= 5
    or (select count(*) from private.reset_attempts where address_hash=p_address and created_at > now()-interval '1 hour') >= 20
    then return false; end if;
  insert into private.reset_attempts(account_hash,address_hash) values(p_account,p_address);
  return true;
end $$;
revoke all on function public.password_reset_attempt(text,text) from public, anon, authenticated;
grant execute on function public.password_reset_attempt(text,text) to service_role;

-- Clear inactive counters even when nobody is trying to reset a password.
-- The inline sweep above also works on installations without a scheduler.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('expire-reset-attempts', '* * * * *',
      $job$delete from private.reset_attempts where created_at <= now() - interval '1 day'$job$);
  end if;
end $$;
