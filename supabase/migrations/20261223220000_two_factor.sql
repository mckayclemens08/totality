-- Two-factor sign-in (decision B7; docs/two-factor-security.md). Supabase Auth holds the authenticator's
-- secret and checks codes. This makes turning it on mean something: a session made with the password alone
-- is refused by every table, function and file here, whatever screen it came from.

-- Its own schema, which the API doesn't expose. Every role has to be able to run the check, signed out too,
-- and opening `private` to them would open more than this.
create schema gate;
revoke all on schema gate from public;
grant usage on schema gate to anon, authenticated, service_role;

-- True for signed-out readers and the servers' own role. A signed-in person's session has to be one that
-- hasn't ended, and has to have passed the authenticator if the account has a confirmed one. The first part
-- matters because a token outlives its session by up to an hour: without it, tokens refused while two-factor was
-- on would work again once it's off. `aal` is Supabase's own claim in the signed token: aal1 is a password,
-- aal2 a password and a code. It costs two index lookups.
create function gate.session_ok() returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() is null or (
    exists (
      select 1 from auth.sessions s
      where s.id = nullif(auth.jwt() ->> 'session_id', '')::uuid and s.user_id = auth.uid()
    ) and (
      coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
      or not exists (select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified')
    )
  )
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
-- from the recovery key; it opens nothing and says nothing about the recovery key. `factors` are the
-- authenticators it was confirmed for, by a code. It counts for those and no others, so a key can't be put
-- here ahead of time by someone with the password. Nothing here is readable by a signed-in person except
-- through the functions below.
create table private.two_factor_resets (
  owner_id   uuid primary key references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  reset_key  bytea not null check (octet_length(reset_key) = 32),
  factors    uuid[] not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger touch_two_factor_resets before update on private.two_factor_resets
  for each row execute function public.touch_updated_at();

-- What the iPhone has to sign, once, within five minutes. One for each session, so someone else who knows the
-- password can't use up or replace the owner's.
create table private.two_factor_challenges (
  session_id uuid primary key,
  owner_id   uuid not null references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  challenge  bytea,
  good_until timestamptz not null,
  tries      int not null default 1,
  since      timestamptz not null default now()
);
create index two_factor_challenges_owner on private.two_factor_challenges (owner_id);

alter table private.two_factor_resets enable row level security;
alter table private.two_factor_challenges enable row level security;
create policy two_factor_resets_no_direct_access on private.two_factor_resets for all to authenticated
  using (false) with check (false);
create policy two_factor_challenges_no_direct_access on private.two_factor_challenges for all to authenticated
  using (false) with check (false);
revoke all on private.two_factor_resets, private.two_factor_challenges from public, anon, authenticated, service_role;

create function private.confirmed_factors(p_user uuid) returns uuid[]
language sql stable set search_path = '' as $$
  select coalesce(array_agg(f.id), '{}') from auth.mfa_factors f where f.user_id = p_user and f.status = 'verified'
$$;

-- The key that would work now, or null when there isn't one for every authenticator in use.
create function private.working_reset_key(p_user uuid) returns bytea
language sql stable set search_path = '' as $$
  select r.reset_key from private.two_factor_resets r
  where r.owner_id = p_user and private.confirmed_factors(p_user) <> '{}'
    and r.factors @> private.confirmed_factors(p_user)
$$;
revoke all on function private.confirmed_factors(uuid), private.working_reset_key(uuid) from public, anon, authenticated, service_role;

-- So the iPhone can tell whether its recovery key would work.
create function public.two_factor_reset_key() returns text
language sql stable security definer set search_path = '' as $$
  select encode(private.working_reset_key(auth.uid()), 'hex')
$$;

-- Puts the key on file for the authenticators in use now. It always needs a code from the last five minutes, so
-- neither a password nor an open session can put a key here.
create function public.set_two_factor_reset_key(p_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  using_now uuid[] := private.confirmed_factors(auth.uid());
begin
  if me is null then raise exception 'not signed in' using errcode = '42501'; end if;
  if p_key is null or p_key !~ '^[0-9a-f]{64}$' then raise exception 'bad key' using errcode = '22023'; end if;
  if using_now = '{}' then raise exception 'two-factor is off' using errcode = '42501'; end if;
  if not gate.session_ok() or not exists (
    select 1 from jsonb_array_elements(case jsonb_typeof(auth.jwt() -> 'amr') when 'array' then auth.jwt() -> 'amr' else '[]' end) a
    where a ->> 'method' = 'totp' and (a ->> 'timestamp')::numeric > extract(epoch from now()) - 300
  ) then raise exception 'a fresh code is needed' using errcode = '42501'; end if;
  insert into private.two_factor_resets (owner_id, reset_key, factors) values (me, decode(p_key, 'hex'), using_now)
    on conflict (owner_id) do update set reset_key = excluded.reset_key, factors = excluded.factors;
end $$;

-- The rest is for the two-factor-reset edge function alone, which has checked who is asking.

-- Whether this database would really refuse a password alone. The app asks, through that function, before it
-- turns two-factor on.
create function public.two_factor_ready() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from pg_catalog.pg_db_role_setting s join pg_catalog.pg_roles a on a.oid = s.setrole
    where a.rolname = 'authenticator' and 'pgrst.db_pre_request=gate.check_session' = any (s.setconfig)
  ) and not exists (
    select 1 from pg_catalog.pg_class c
    where ((c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')) or c.oid = 'storage.objects'::regclass)
      and not exists (
        select 1 from pg_catalog.pg_policy p where p.polrelid = c.oid and p.polname = 'second_step' and not p.polpermissive
      )
  )
$$;

-- 1. Something to sign. Five an hour for a session. There's no limit across the account, because anyone with the
-- password could use that up and keep the owner out; a signature can't be guessed, and Supabase limits how
-- often a session can be started.
create function public.two_factor_reset_begin(p_user uuid, p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare made bytea := extensions.gen_random_bytes(32);
begin
  if private.confirmed_factors(p_user) = '{}' then return '{"state": "off"}'; end if;
  if private.working_reset_key(p_user) is null then return '{"state": "no_key"}'; end if;
  delete from private.two_factor_challenges where owner_id = p_user and since < now() - interval '1 hour';
  insert into private.two_factor_challenges as c (session_id, owner_id, challenge, good_until)
    values (p_session, p_user, made, now() + interval '5 minutes')
    on conflict (session_id) do update set challenge = excluded.challenge, good_until = excluded.good_until, tries = c.tries + 1
      where c.owner_id = p_user and c.tries < 5;
  if not found then return '{"state": "limited"}'; end if;
  return jsonb_build_object('state', 'ready', 'challenge', encode(made, 'hex'));
end $$;

-- 2. Hands the challenge and the key back to check a signature against, and burns the challenge as it does,
-- so a right or a wrong answer both use it up. Null when there isn't one for this session.
create function public.two_factor_reset_take(p_user uuid, p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  c private.two_factor_challenges;
  k bytea := private.working_reset_key(p_user);
begin
  select * into c from private.two_factor_challenges where session_id = p_session and owner_id = p_user for update;
  if not found or c.challenge is null then return null; end if;
  update private.two_factor_challenges set challenge = null where session_id = p_session;
  if c.good_until < now() or k is null then return null; end if;
  return jsonb_build_object('challenge', encode(c.challenge, 'hex'), 'key', encode(k, 'hex'));
end $$;

-- 3. After the signature checked out: every other session ends, and paired browsers are told to wipe
-- themselves, before any authenticator is removed. Returns the authenticators to remove, as they are now,
-- unfinished ones too. It touches no key, backup or content.
create function public.two_factor_reset_end_others(p_user uuid, p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from auth.sessions s where s.id = p_session and s.user_id = p_user) then
    raise exception 'session ended' using errcode = '42501';
  end if;
  update public.web_browsers set removed_at = now()
    where owner_id = p_user and session_id <> p_session and removed_at is null;
  delete from auth.sessions where user_id = p_user and id <> p_session;
  return (select coalesce(jsonb_agg(f.id), '[]') from auth.mfa_factors f where f.user_id = p_user);
end $$;

-- 4. True only when no confirmed authenticator is left. Then any session started while they were being removed
-- ends too, and the key is taken off file.
create function public.two_factor_reset_finish(p_user uuid, p_session uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if private.confirmed_factors(p_user) <> '{}' then return false; end if;
  perform public.two_factor_reset_end_others(p_user, p_session);
  delete from private.two_factor_resets where owner_id = p_user;
  delete from private.two_factor_challenges where owner_id = p_user;
  return true;
end $$;

revoke all on function public.two_factor_reset_key(), public.set_two_factor_reset_key(text), public.two_factor_ready(),
  public.two_factor_reset_begin(uuid, uuid), public.two_factor_reset_take(uuid, uuid),
  public.two_factor_reset_end_others(uuid, uuid), public.two_factor_reset_finish(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.two_factor_reset_key(), public.set_two_factor_reset_key(text) to authenticated;
grant execute on function public.two_factor_ready(),
  public.two_factor_reset_begin(uuid, uuid), public.two_factor_reset_take(uuid, uuid),
  public.two_factor_reset_end_others(uuid, uuid), public.two_factor_reset_finish(uuid, uuid) to service_role;
