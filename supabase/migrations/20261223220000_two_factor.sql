-- Two-factor sign-in (decision B7; docs/two-factor-security.md). Supabase Auth holds the authenticator's
-- secret and checks codes. This makes turning it on mean something: a session made with the password alone
-- is refused by every table, function and file here, whatever screen it came from.

-- Its own schema, which the API doesn't expose. Every role has to be able to run the check, signed out too,
-- and opening `private` to them would open more than this.
create schema gate;
revoke all on schema gate from public;
grant usage on schema gate to anon, authenticated, service_role;

-- False only for a signed-in person whose account has a confirmed authenticator and whose session hasn't
-- passed it. `aal` is Supabase's own claim in the signed token: aal1 is a password, aal2 a password and a code.
create function gate.session_ok() returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is null
    or coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified')
$$;

-- Runs before every request to the Data API, so it covers functions that run with their owner's rights,
-- which row policies don't reach. 401 is what the app and the website already read as "sign in again".
create function gate.check_session() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not gate.session_ok() then
    raise sqlstate 'PT401' using message = 'second step needed';
  end if;
end $$;

revoke all on function gate.session_ok(), gate.check_session() from public;
grant execute on function gate.session_ok(), gate.check_session() to anon, authenticated, service_role;

alter role authenticator set pgrst.db_pre_request = 'gate.check_session';
notify pgrst, 'reload config';

-- The same rule on every table, so it still holds for anything that reaches one without the Data API.
-- Restrictive, so it only ever takes access away from the policies already there. A migration that adds a table runs
-- `select gate.guard_tables();` at its end; scripts/check-schema-invariants.sql fails if one forgets.
create function gate.guard_tables() returns void
language plpgsql set search_path = '' as $$
declare t regclass;
begin
  for t in
    select c.oid::regclass from pg_catalog.pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and not exists (select 1 from pg_catalog.pg_policy p where p.polrelid = c.oid and p.polname = 'second_step')
  loop
    execute format('create policy second_step on %s as restrictive for all to authenticated
      using ((select gate.session_ok())) with check ((select gate.session_ok()))', t);
  end loop;
end $$;
revoke all on function gate.guard_tables() from public, anon, authenticated, service_role;
select gate.guard_tables();

-- Stored files answer to row policies alone.
create policy second_step on storage.objects as restrictive for all to authenticated
  using ((select gate.session_ok())) with check ((select gate.session_ok()));

-- Getting back in without the authenticator. `reset_key` is the public half of a signing key the iPhone makes
-- from the recovery key; it opens nothing and says nothing about the recovery key. `challenge` is what the
-- iPhone has to sign, once, within five minutes, from the session that asked. Nothing here is readable by
-- a signed-in person except through the functions below.
create table private.two_factor_resets (
  owner_id          uuid primary key references auth.users(id) on delete cascade,
  visibility        public.visibility_t not null default 'private' check (visibility = 'private'),
  reset_key         bytea not null check (octet_length(reset_key) = 32),
  challenge         bytea,
  challenge_session uuid,
  challenge_until   timestamptz,
  tries             int not null default 0,
  tries_since       timestamptz not null default now(),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create trigger touch_two_factor_resets before update on private.two_factor_resets
  for each row execute function public.touch_updated_at();
alter table private.two_factor_resets enable row level security;
create policy two_factor_resets_no_direct_access on private.two_factor_resets for all to authenticated
  using (false) with check (false);
revoke all on private.two_factor_resets from public, anon, authenticated, service_role;

-- The key on file, so the iPhone can tell it's the one its own recovery key makes.
create function public.two_factor_reset_key() returns text
language sql stable security definer set search_path = '' as $$
  select encode(reset_key, 'hex') from private.two_factor_resets where owner_id = auth.uid()
$$;

-- Puts the key on file. While two-factor is on, a different key needs a code from the last five minutes, so
-- someone holding an open session can't swap in a key of their own.
create function public.set_two_factor_reset_key(p_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  held bytea;
begin
  if me is null then raise exception 'not signed in' using errcode = '42501'; end if;
  if p_key is null or p_key !~ '^[0-9a-f]{64}$' then raise exception 'bad key' using errcode = '22023'; end if;
  select reset_key into held from private.two_factor_resets where owner_id = me for update;
  if held = decode(p_key, 'hex') then return; end if;
  if exists (select 1 from auth.mfa_factors f where f.user_id = me and f.status = 'verified')
    and not exists (
      select 1 from jsonb_array_elements(case jsonb_typeof(auth.jwt() -> 'amr') when 'array' then auth.jwt() -> 'amr' else '[]' end) a
      where a ->> 'method' = 'totp' and (a ->> 'timestamp')::numeric > extract(epoch from now()) - 300
    )
  then raise exception 'a fresh code is needed' using errcode = '42501'; end if;
  insert into private.two_factor_resets (owner_id, reset_key) values (me, decode(p_key, 'hex'))
    on conflict (owner_id) do update set reset_key = excluded.reset_key, challenge = null;
end $$;

-- The three steps below are for the two-factor-reset edge function alone, which has checked who is asking.

-- 1. Something to sign. Five an hour for an account, counted whether or not they're answered.
create function public.two_factor_reset_begin(p_user uuid, p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r private.two_factor_resets;
  made bytea := extensions.gen_random_bytes(32);
begin
  if not exists (select 1 from auth.mfa_factors f where f.user_id = p_user and f.status = 'verified') then
    return '{"state": "off"}';
  end if;
  select * into r from private.two_factor_resets where owner_id = p_user for update;
  if not found then return '{"state": "no_key"}'; end if;
  if r.tries_since < now() - interval '1 hour' then r.tries := 0; r.tries_since := now(); end if;
  if r.tries >= 5 then return '{"state": "limited"}'; end if;
  update private.two_factor_resets set tries = r.tries + 1, tries_since = r.tries_since,
    challenge = made, challenge_session = p_session, challenge_until = now() + interval '5 minutes'
    where owner_id = p_user;
  return jsonb_build_object('state', 'ready', 'challenge', encode(made, 'hex'));
end $$;

-- 2. Hands the challenge and the key back to check a signature against, and burns the challenge as it does,
-- so a right or a wrong answer both use it up. Null when there isn't one for this session.
create function public.two_factor_reset_take(p_user uuid, p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r private.two_factor_resets;
begin
  select * into r from private.two_factor_resets where owner_id = p_user for update;
  if not found or r.challenge is null then return null; end if;
  if r.challenge_session is distinct from p_session then return null; end if;
  update private.two_factor_resets set challenge = null, challenge_session = null, challenge_until = null where owner_id = p_user;
  if r.challenge_until < now() then return null; end if;
  return jsonb_build_object('challenge', encode(r.challenge, 'hex'), 'key', encode(r.reset_key, 'hex'));
end $$;

-- 3. After the signature checked out: every other session ends, and paired browsers are told to wipe
-- themselves, before the authenticator is removed. It touches no key, backup or content.
create function public.two_factor_reset_end_others(p_user uuid, p_session uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from auth.sessions s where s.id = p_session and s.user_id = p_user) then
    raise exception 'session ended' using errcode = '42501';
  end if;
  update public.web_browsers set removed_at = now()
    where owner_id = p_user and session_id <> p_session and removed_at is null;
  delete from auth.sessions where user_id = p_user and id <> p_session;
end $$;

revoke all on function public.two_factor_reset_key(), public.set_two_factor_reset_key(text),
  public.two_factor_reset_begin(uuid, uuid), public.two_factor_reset_take(uuid, uuid),
  public.two_factor_reset_end_others(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.two_factor_reset_key(), public.set_two_factor_reset_key(text) to authenticated;
grant execute on function public.two_factor_reset_begin(uuid, uuid), public.two_factor_reset_take(uuid, uuid),
  public.two_factor_reset_end_others(uuid, uuid) to service_role;
