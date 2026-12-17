-- Groups invite links (docs/groups-invite-links-design.md).
-- Stores only link metadata, versioned keyed lookup digests, signed fields, and join request state
-- in the private schema. Previews stay client-encrypted; no channel list, roster, room keys, or
-- messages are stored here.
--
-- Direct table access is revoked from PUBLIC, anon, authenticated, and service_role.
-- Edge calls only the granted SECURITY DEFINER RPCs as service_role; the RPCs are owned by a
-- dedicated NOLOGIN NOBYPASSRLS routine role distinct from the table owner so RLS still applies.

create schema if not exists private;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'group_invite_routine') then
    create role group_invite_routine nologin nobypassrls;
  end if;
end
$$;

-- Supabase runs migrations as a non-superuser, which may hand objects only to roles it belongs to.
-- Membership is granted for the ownership changes below and revoked at the end of this migration.
grant group_invite_routine to current_user;

grant usage on schema private to group_invite_routine;
grant usage on schema public to group_invite_routine;

create table private.group_invite_links (
  id                    uuid primary key default gen_random_uuid(),
  owner_id              uuid not null references auth.users(id) on delete cascade,
  visibility            public.visibility_t not null default 'private' check (visibility = 'private'),
  digest_version        smallint not null check (digest_version >= 1),
  code_digest           bytea not null check (octet_length(code_digest) = 32),
  group_room_id         text not null check (group_room_id ~ '^![^:\s]+:[^\s]+$' and char_length(group_room_id) between 4 and 255),
  creator_mxid          text not null check (creator_mxid ~ '^@[a-z0-9_]{3,24}:[^\s]+$' and char_length(creator_mxid) between 6 and 255),
  role                  text not null default 'member' check (role = 'member'),
  max_uses              integer not null default 1 check (max_uses in (1, 5, 25)),
  uses_count            integer not null default 0 check (uses_count >= 0 and uses_count <= max_uses),
  authority_generation  bigint not null check (authority_generation >= 0),
  redemption_pub        bytea not null check (octet_length(redemption_pub) = 32),
  creator_device_pub    bytea not null check (octet_length(creator_device_pub) = 32),
  sealed_preview        bytea not null check (octet_length(sealed_preview) between 16 and 4096),
  preview_nonce         bytea not null check (octet_length(preview_nonce) in (12, 24)),
  creator_signature     bytea not null check (octet_length(creator_signature) = 64),
  signed_fields_version smallint not null default 1 check (signed_fields_version >= 1),
  expires_at            timestamptz not null,
  activated_at          timestamptz,
  revoked_at            timestamptz,
  revoked_by            uuid references auth.users(id) on delete set null,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  unique (digest_version, code_digest),
  check (expires_at > created_at)
);

create index group_invite_links_owner_idx on private.group_invite_links (owner_id, created_at desc);
create index group_invite_links_room_idx on private.group_invite_links (group_room_id, created_at desc);
create index group_invite_links_expiry_idx on private.group_invite_links (expires_at);

create trigger touch_group_invite_links
  before update on private.group_invite_links
  for each row execute function public.touch_updated_at();

create table private.group_join_requests (
  id                     uuid primary key default gen_random_uuid(),
  owner_id               uuid not null references auth.users(id) on delete cascade,
  visibility             public.visibility_t not null default 'private' check (visibility = 'private'),
  link_id                uuid not null references private.group_invite_links(id) on delete cascade,
  applicant_mxid         text not null check (applicant_mxid ~ '^@[a-z0-9_]{3,24}:[^\s]+$' and char_length(applicant_mxid) between 6 and 255),
  applicant_device_pub   bytea not null check (octet_length(applicant_device_pub) = 32),
  auth_hash              bytea not null check (octet_length(auth_hash) = 32),
  challenge              text not null check (char_length(challenge) between 16 and 256),
  proof_deadline         timestamptz not null,
  redemption_proof       bytea not null check (octet_length(redemption_proof) = 64),
  device_proof           bytea not null check (octet_length(device_proof) = 64),
  receipt                text not null check (char_length(receipt) between 16 and 256),
  history_checkpoint     text check (history_checkpoint is null or char_length(history_checkpoint) between 1 and 512),
  status                 text not null default 'pending' check (status in ('pending', 'claimed', 'invited', 'completed', 'cancelled', 'expired')),
  closed_at              timestamptz,
  lease_holder           uuid references auth.users(id) on delete set null,
  lease_deadline         timestamptz,
  lease_generation       bigint not null default 0 check (lease_generation >= 0),
  sender_id              uuid references auth.users(id) on delete set null,
  sender_mxid            text check (sender_mxid is null or (sender_mxid ~ '^@[a-z0-9_]{3,24}:[^\s]+$' and char_length(sender_mxid) between 6 and 255)),
  group_invite_event_id  text check (group_invite_event_id is null or (group_invite_event_id ~ '^\$[^\s]+$' and char_length(group_invite_event_id) between 2 and 255)),
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  unique (link_id, owner_id),
  check ((status in ('completed', 'cancelled', 'expired')) = (closed_at is not null))
);

create index group_join_requests_link_status_idx on private.group_join_requests (link_id, status);
create index group_join_requests_owner_idx on private.group_join_requests (owner_id, created_at desc);
create index group_join_requests_closed_idx on private.group_join_requests (closed_at) where closed_at is not null;

create trigger touch_group_join_requests
  before update on private.group_join_requests
  for each row execute function public.touch_updated_at();

-- Immutability guards (defense in depth even for routine updates).
create function private.guard_group_invite_link_update() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.id is distinct from old.id
     or new.owner_id is distinct from old.owner_id
     or new.visibility is distinct from old.visibility
     or new.digest_version is distinct from old.digest_version
     or new.code_digest is distinct from old.code_digest
     or new.group_room_id is distinct from old.group_room_id
     or new.creator_mxid is distinct from old.creator_mxid
     or new.role is distinct from old.role
     or new.max_uses is distinct from old.max_uses
     or new.authority_generation is distinct from old.authority_generation
     or new.redemption_pub is distinct from old.redemption_pub
     or new.creator_device_pub is distinct from old.creator_device_pub
     or new.sealed_preview is distinct from old.sealed_preview
     or new.preview_nonce is distinct from old.preview_nonce
     or new.creator_signature is distinct from old.creator_signature
     or new.signed_fields_version is distinct from old.signed_fields_version
     or new.expires_at is distinct from old.expires_at
     or new.created_at is distinct from old.created_at then
    raise exception 'immutable link fields cannot change' using errcode = '42501';
  end if;
  if new.uses_count < old.uses_count or new.uses_count > old.max_uses then
    raise exception 'invalid uses_count transition' using errcode = '22023';
  end if;
  if old.revoked_at is not null and new.revoked_at is distinct from old.revoked_at then
    raise exception 'revocation is permanent' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger guard_group_invite_links_immutable
  before update on private.group_invite_links
  for each row execute function private.guard_group_invite_link_update();

create function private.guard_group_join_request_update() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.id is distinct from old.id
     or new.owner_id is distinct from old.owner_id
     or new.visibility is distinct from old.visibility
     or new.link_id is distinct from old.link_id
     or new.applicant_mxid is distinct from old.applicant_mxid
     or new.applicant_device_pub is distinct from old.applicant_device_pub
     or new.auth_hash is distinct from old.auth_hash
     or new.challenge is distinct from old.challenge
     or new.proof_deadline is distinct from old.proof_deadline
     or new.redemption_proof is distinct from old.redemption_proof
     or new.device_proof is distinct from old.device_proof
     or new.receipt is distinct from old.receipt
     or new.created_at is distinct from old.created_at then
    raise exception 'immutable request fields cannot change' using errcode = '42501';
  end if;
  if old.status in ('completed', 'cancelled', 'expired') then
    raise exception 'terminal_outcome' using errcode = 'P0001';
  end if;
  return new;
end $$;

create trigger guard_group_join_requests_immutable
  before update on private.group_join_requests
  for each row execute function private.guard_group_join_request_update();

-- RLS and explicit role-scoped mutation policies.
alter table private.group_invite_links enable row level security;
alter table private.group_join_requests enable row level security;

revoke all on private.group_invite_links from public, anon, authenticated, service_role;
revoke all on private.group_join_requests from public, anon, authenticated, service_role;

grant select, insert, update, delete on private.group_invite_links to group_invite_routine;
grant select, insert, update, delete on private.group_join_requests to group_invite_routine;

create policy group_invite_links_deny_clients on private.group_invite_links
  for all to anon, authenticated
  using (false) with check (false);

create policy group_invite_links_routine_select on private.group_invite_links
  for select to group_invite_routine
  using (true);

create policy group_invite_links_routine_insert on private.group_invite_links
  for insert to group_invite_routine
  with check (
    owner_id is not null
    and visibility = 'private'::public.visibility_t
    and uses_count = 0
    and max_uses in (1, 5, 25)
    and role = 'member'
  );

create policy group_invite_links_routine_update on private.group_invite_links
  for update to group_invite_routine
  using (true)
  with check (
    owner_id is not null
    and visibility = 'private'::public.visibility_t
    and uses_count >= 0
    and uses_count <= max_uses
  );

create policy group_invite_links_routine_delete on private.group_invite_links
  for delete to group_invite_routine
  using (
    (revoked_at is not null and revoked_at <= clock_timestamp() - interval '7 days')
    or expires_at <= clock_timestamp() - interval '7 days'
  );

create policy group_join_requests_deny_clients on private.group_join_requests
  for all to anon, authenticated
  using (false) with check (false);

create policy group_join_requests_routine_select on private.group_join_requests
  for select to group_invite_routine
  using (true);

create policy group_join_requests_routine_insert on private.group_join_requests
  for insert to group_invite_routine
  with check (
    owner_id is not null
    and visibility = 'private'::public.visibility_t
    and status = 'pending'
    and closed_at is null
  );

create policy group_join_requests_routine_update on private.group_join_requests
  for update to group_invite_routine
  using (true)
  with check (
    owner_id is not null
    and visibility = 'private'::public.visibility_t
  );

create policy group_join_requests_routine_delete on private.group_join_requests
  for delete to group_invite_routine
  using (
    status in ('completed', 'cancelled', 'expired')
    and closed_at is not null
    and closed_at <= clock_timestamp() - interval '7 days'
  );

-- Internal directory helpers owned by the table owner (postgres) so the NOBYPASSRLS
-- routine owner can verify account MXID/handle and registered device keys without
-- altering RLS on public.profiles or public.devices.
create function private.lookup_profile_identity(p_user_id uuid)
returns table (handle text, mxid text)
language sql stable security definer set search_path = '' as $$
  select p.handle::text, p.mxid
  from public.profiles p
  where p.id = p_user_id
    and p.mxid is not null;
$$;

create function private.has_registered_device_key(p_user_id uuid, p_device_pub bytea)
returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.devices d
    where d.owner_id = p_user_id
      and d.device_pub = p_device_pub
  );
$$;

revoke all on function private.lookup_profile_identity(uuid) from public, anon, authenticated, service_role;
revoke all on function private.has_registered_device_key(uuid, bytea) from public, anon, authenticated, service_role;
grant execute on function private.lookup_profile_identity(uuid) to group_invite_routine;
grant execute on function private.has_registered_device_key(uuid, bytea) to group_invite_routine;

-- 1. Create invite link (after Edge verifies the creator's device signature and Matrix authority).
create function public.group_invite_create(
  p_link_id               uuid,
  p_owner_id              uuid,
  p_digest_version        smallint,
  p_code_digest           bytea,
  p_group_room_id         text,
  p_creator_mxid          text,
  p_role                  text,
  p_max_uses              integer,
  p_expires_at            timestamptz,
  p_authority_generation  bigint,
  p_redemption_pub        bytea,
  p_creator_device_pub    bytea,
  p_sealed_preview        bytea,
  p_preview_nonce         bytea,
  p_creator_signature     bytea,
  p_signed_fields_version smallint default 1
)
returns table (
  id                    uuid,
  owner_id              uuid,
  group_room_id         text,
  creator_mxid          text,
  role                  text,
  max_uses              integer,
  uses_count            integer,
  authority_generation  bigint,
  expires_at            timestamptz,
  activated_at          timestamptz,
  created_at            timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now         timestamptz := clock_timestamp();
  v_mxid        text;
  v_active_user integer;
  v_active_room integer;
  v_row         private.group_invite_links;
begin
  if p_owner_id is null or p_link_id is null then
    raise exception 'invalid_input' using errcode = '22023';
  end if;
  if p_role is distinct from 'member' then
    raise exception 'invalid_role' using errcode = '22023';
  end if;
  if p_max_uses not in (1, 5, 25) then
    raise exception 'invalid_max_uses' using errcode = '22023';
  end if;
  if p_expires_at is null or p_expires_at <= v_now or p_expires_at > v_now + interval '30 days 5 minutes' then
    raise exception 'invalid_expiry' using errcode = '22023';
  end if;

  select l.mxid into v_mxid from private.lookup_profile_identity(p_owner_id) l;
  if v_mxid is null or v_mxid is distinct from p_creator_mxid then
    raise exception 'invalid_creator_identity' using errcode = '42501';
  end if;

  if not private.has_registered_device_key(p_owner_id, p_creator_device_pub) then
    raise exception 'unregistered_device_key' using errcode = '42501';
  end if;

  select count(*)::integer into v_active_user
  from private.group_invite_links g
  where g.owner_id = p_owner_id
    and g.revoked_at is null
    and g.expires_at > v_now;
  if v_active_user >= 50 then
    raise exception 'too_many_active_links' using errcode = 'P0001';
  end if;

  select count(*)::integer into v_active_room
  from private.group_invite_links g
  where g.group_room_id = p_group_room_id
    and g.revoked_at is null
    and g.expires_at > v_now;
  if v_active_room >= 20 then
    raise exception 'too_many_group_links' using errcode = 'P0001';
  end if;

  insert into private.group_invite_links (
    id, owner_id, visibility, digest_version, code_digest, group_room_id, creator_mxid,
    role, max_uses, uses_count, authority_generation, redemption_pub, creator_device_pub,
    sealed_preview, preview_nonce, creator_signature, signed_fields_version,
    expires_at, activated_at, created_at, updated_at
  ) values (
    p_link_id, p_owner_id, 'private'::public.visibility_t, p_digest_version, p_code_digest,
    p_group_room_id, v_mxid, p_role, p_max_uses, 0, p_authority_generation,
    p_redemption_pub, p_creator_device_pub, p_sealed_preview, p_preview_nonce,
    p_creator_signature, p_signed_fields_version, p_expires_at, v_now, v_now, v_now
  )
  returning * into v_row;

  return query select
    v_row.id, v_row.owner_id, v_row.group_room_id, v_row.creator_mxid, v_row.role,
    v_row.max_uses, v_row.uses_count, v_row.authority_generation, v_row.expires_at,
    v_row.activated_at, v_row.created_at;
end $$;

-- 2. Lookup active link by versioned digest.
create function public.group_invite_lookup(
  p_caller_id      uuid,
  p_digest_version smallint,
  p_code_digest    bytea
)
returns table (
  id                    uuid,
  owner_id              uuid,
  group_room_id         text,
  creator_mxid          text,
  creator_handle        text,
  role                  text,
  max_uses              integer,
  uses_count            integer,
  authority_generation  bigint,
  redemption_pub        bytea,
  creator_device_pub    bytea,
  sealed_preview        bytea,
  preview_nonce         bytea,
  creator_signature     bytea,
  signed_fields_version smallint,
  expires_at            timestamptz,
  activated_at          timestamptz,
  code_digest           bytea,
  my_request_id         uuid,
  my_request_status     text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_now          timestamptz := clock_timestamp();
  v_caller_mxid  text;
  v_link         private.group_invite_links;
  v_handle       text;
  v_req          private.group_join_requests;
begin
  if p_caller_id is null then
    raise exception 'not_authenticated' using errcode = '42501';
  end if;
  select c.mxid into v_caller_mxid from private.lookup_profile_identity(p_caller_id) c;
  if v_caller_mxid is null then
    raise exception 'missing_profile' using errcode = '42501';
  end if;

  select * into v_link
  from private.group_invite_links g
  where g.digest_version = p_digest_version
    and g.code_digest = p_code_digest;

  if not found
     or v_link.activated_at is null
     or v_link.revoked_at is not null
     or v_link.expires_at <= v_now then
    return;
  end if;

  select * into v_req
  from private.group_join_requests r
  where r.link_id = v_link.id
    and r.owner_id = p_caller_id;

  -- Allow lookup when a spare use remains OR this caller already has an active/completed request.
  if v_link.uses_count >= v_link.max_uses and (v_req.id is null or v_req.status in ('cancelled', 'expired')) then
    return;
  end if;

  select p.handle into v_handle from private.lookup_profile_identity(v_link.owner_id) p;

  return query select
    v_link.id, v_link.owner_id, v_link.group_room_id, v_link.creator_mxid, v_handle,
    v_link.role, v_link.max_uses, v_link.uses_count, v_link.authority_generation,
    v_link.redemption_pub, v_link.creator_device_pub, v_link.sealed_preview,
    v_link.preview_nonce, v_link.creator_signature, v_link.signed_fields_version,
    v_link.expires_at, v_link.activated_at, v_link.code_digest,
    v_req.id, v_req.status;
end $$;

-- 3. Redeem link atomically: lock row -> clock_timestamp() -> idempotent retry -> spend 1 use & insert request.
create function public.group_invite_redeem(
  p_applicant_id         uuid,
  p_digest_version       smallint,
  p_code_digest          bytea,
  p_request_id           uuid,
  p_applicant_device_pub bytea,
  p_auth_hash            bytea,
  p_challenge            text,
  p_proof_deadline       timestamptz,
  p_redemption_proof     bytea,
  p_device_proof         bytea,
  p_receipt              text
)
returns table (
  request_id    uuid,
  link_id       uuid,
  group_room_id text,
  status        text,
  receipt       text,
  uses_count    integer,
  max_uses      integer,
  is_retry      boolean,
  created_at    timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now            timestamptz;
  v_applicant_mxid text;
  v_link           private.group_invite_links;
  v_req            private.group_join_requests;
  v_open_count     integer;
begin
  if p_applicant_id is null or p_request_id is null then
    raise exception 'invalid_input' using errcode = '22023';
  end if;

  select c.mxid into v_applicant_mxid from private.lookup_profile_identity(p_applicant_id) c;
  if v_applicant_mxid is null then
    raise exception 'missing_profile' using errcode = '42501';
  end if;

  if not private.has_registered_device_key(p_applicant_id, p_applicant_device_pub) then
    raise exception 'unregistered_device_key' using errcode = '42501';
  end if;

  -- Lock the link row before reading clock_timestamp() or checking counts.
  select * into v_link
  from private.group_invite_links g
  where g.digest_version = p_digest_version
    and g.code_digest = p_code_digest
  for update;

  v_now := clock_timestamp();

  if not found
     or v_link.activated_at is null
     or v_link.revoked_at is not null
     or v_link.expires_at <= v_now then
    raise exception 'link_unusable' using errcode = 'P0002';
  end if;

  if v_link.owner_id = p_applicant_id then
    raise exception 'link_unusable' using errcode = 'P0002';
  end if;

  -- Idempotent retry for this applicant (returns existing request & receipt without spending a second use).
  select * into v_req
  from private.group_join_requests r
  where r.link_id = v_link.id
    and r.owner_id = p_applicant_id;

  if found then
    if v_req.status in ('cancelled', 'expired') then
      raise exception 'link_unusable' using errcode = 'P0002';
    end if;
    return query select
      v_req.id, v_req.link_id, v_link.group_room_id, v_req.status, v_req.receipt,
      v_link.uses_count, v_link.max_uses, true, v_req.created_at;
    return;
  end if;

  if v_link.uses_count >= v_link.max_uses then
    raise exception 'link_unusable' using errcode = 'P0002';
  end if;

  if p_proof_deadline is null or p_proof_deadline <= v_now then
    raise exception 'proof_expired' using errcode = '22023';
  end if;

  select count(*)::integer into v_open_count
  from private.group_join_requests r
  where r.owner_id = p_applicant_id
    and r.status in ('pending', 'claimed', 'invited');
  if v_open_count >= 20 then
    raise exception 'too_many_open_requests' using errcode = 'P0001';
  end if;

  update private.group_invite_links g
  set uses_count = g.uses_count + 1
  where g.id = v_link.id
    and g.uses_count < g.max_uses
  returning * into v_link;

  if not found then
    raise exception 'link_unusable' using errcode = 'P0002';
  end if;

  insert into private.group_join_requests (
    id, owner_id, visibility, link_id, applicant_mxid, applicant_device_pub,
    auth_hash, challenge, proof_deadline, redemption_proof, device_proof,
    receipt, status, created_at, updated_at
  ) values (
    p_request_id, p_applicant_id, 'private'::public.visibility_t, v_link.id,
    v_applicant_mxid, p_applicant_device_pub, p_auth_hash, p_challenge,
    p_proof_deadline, p_redemption_proof, p_device_proof, p_receipt,
    'pending', v_now, v_now
  )
  returning * into v_req;

  return query select
    v_req.id, v_req.link_id, v_link.group_room_id, v_req.status, v_req.receipt,
    v_link.uses_count, v_link.max_uses, false, v_req.created_at;
end $$;

-- 4. Revoke link: locks link row, marks revoked_at, cancels pending/claimed work without refunding uses.
create function public.group_invite_revoke(
  p_caller_id        uuid,
  p_link_id          uuid,
  p_authorized_admin boolean default false
)
returns table (
  link_id            uuid,
  revoked_at         timestamptz,
  cancelled_requests integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now       timestamptz;
  v_link      private.group_invite_links;
  v_cancelled integer := 0;
begin
  if p_caller_id is null or p_link_id is null then
    raise exception 'invalid_input' using errcode = '22023';
  end if;

  select * into v_link
  from private.group_invite_links g
  where g.id = p_link_id
  for update;

  if not found then
    raise exception 'link_not_found' using errcode = 'P0002';
  end if;

  if v_link.owner_id is distinct from p_caller_id and not coalesce(p_authorized_admin, false) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;

  v_now := clock_timestamp();

  if v_link.revoked_at is null then
    update private.group_invite_links g
    set revoked_at = v_now,
        revoked_by = p_caller_id
    where g.id = v_link.id
    returning * into v_link;
  end if;

  update private.group_join_requests r
  set status = 'cancelled',
      closed_at = v_now,
      lease_holder = null,
      lease_deadline = null
  where r.link_id = v_link.id
    and r.status in ('pending', 'claimed');
  get diagnostics v_cancelled = row_count;

  return query select v_link.id, v_link.revoked_at, v_cancelled;
end $$;

-- 5. Admin claim with atomic lease and monotonic generation fencing.
-- Destination, creator, and role are derived strictly from the immutable link row;
-- applicant is derived strictly from the request row.
create function public.group_invite_claim(
  p_admin_id      uuid,
  p_group_room_id text,
  p_lease_seconds integer default 60
)
returns table (
  request_id            uuid,
  link_id               uuid,
  group_room_id         text,
  creator_id            uuid,
  creator_mxid          text,
  role                  text,
  max_uses              integer,
  authority_generation  bigint,
  redemption_pub        bytea,
  creator_device_pub    bytea,
  sealed_preview        bytea,
  preview_nonce         bytea,
  creator_signature     bytea,
  signed_fields_version smallint,
  expires_at            timestamptz,
  applicant_id          uuid,
  applicant_mxid        text,
  applicant_device_pub  bytea,
  auth_hash             bytea,
  challenge             text,
  proof_deadline        timestamptz,
  redemption_proof      bytea,
  device_proof          bytea,
  receipt               text,
  history_checkpoint    text,
  status                text,
  lease_holder          uuid,
  lease_deadline        timestamptz,
  lease_generation      bigint,
  sender_id             uuid,
  sender_mxid           text,
  group_invite_event_id text,
  created_at            timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now        timestamptz := clock_timestamp();
  v_admin_mxid text;
  v_lease      integer := greatest(15, least(coalesce(p_lease_seconds, 60), 300));
begin
  if p_admin_id is null or p_group_room_id is null then
    raise exception 'invalid_input' using errcode = '22023';
  end if;

  select a.mxid into v_admin_mxid from private.lookup_profile_identity(p_admin_id) a;
  if v_admin_mxid is null then
    raise exception 'missing_profile' using errcode = '42501';
  end if;

  return query
  with candidates as (
    select r.id
    from private.group_join_requests r
    join private.group_invite_links l on l.id = r.link_id
    where l.group_room_id = p_group_room_id
      and l.activated_at is not null
      and l.revoked_at is null
      and l.expires_at > v_now
      and (
        r.status = 'pending'
        or (r.status in ('claimed', 'invited') and (r.lease_deadline is null or r.lease_deadline <= v_now))
      )
    order by r.created_at asc
    limit 20
    for update of r skip locked
  ),
  claimed as (
    update private.group_join_requests r
    set status = case when r.status = 'invited' then 'invited' else 'claimed' end,
        lease_holder = p_admin_id,
        lease_deadline = v_now + make_interval(secs => v_lease),
        lease_generation = r.lease_generation + 1
    from candidates c
    where r.id = c.id
    returning r.*
  )
  select
    r.id, l.id, l.group_room_id, l.owner_id, l.creator_mxid, l.role, l.max_uses,
    l.authority_generation, l.redemption_pub, l.creator_device_pub, l.sealed_preview,
    l.preview_nonce, l.creator_signature, l.signed_fields_version, l.expires_at,
    r.owner_id, r.applicant_mxid, r.applicant_device_pub, r.auth_hash, r.challenge,
    r.proof_deadline, r.redemption_proof, r.device_proof, r.receipt, r.history_checkpoint,
    r.status, r.lease_holder, r.lease_deadline, r.lease_generation, r.sender_id,
    r.sender_mxid, r.group_invite_event_id, r.created_at
  from claimed r
  join private.group_invite_links l on l.id = r.link_id
  order by r.created_at asc;
end $$;

-- 6. Admin progress / completion / cancellation, fenced by lease holder, deadline, and generation.
create function public.group_invite_complete(
  p_admin_id              uuid,
  p_request_id            uuid,
  p_lease_generation      bigint,
  p_outcome               text,
  p_group_invite_event_id text default null,
  p_history_checkpoint    text default null
)
returns table (
  request_id            uuid,
  link_id               uuid,
  group_room_id         text,
  status                text,
  lease_generation      bigint,
  sender_id             uuid,
  sender_mxid           text,
  group_invite_event_id text,
  history_checkpoint    text,
  closed_at             timestamptz,
  updated_at            timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now        timestamptz;
  v_admin_mxid text;
  v_link_id    uuid;
  v_link       private.group_invite_links;
  v_req        private.group_join_requests;
begin
  if p_admin_id is null or p_request_id is null or p_outcome not in ('invited', 'completed', 'cancelled') then
    raise exception 'invalid_input' using errcode = '22023';
  end if;

  select a.mxid into v_admin_mxid from private.lookup_profile_identity(p_admin_id) a;
  if v_admin_mxid is null then
    raise exception 'missing_profile' using errcode = '42501';
  end if;

  select r.link_id into v_link_id
  from private.group_join_requests r
  where r.id = p_request_id;
  if not found then
    raise exception 'request_not_found' using errcode = 'P0002';
  end if;

  -- Lock link first, then request, matching redeem/revoke lock order.
  select * into v_link from private.group_invite_links g where g.id = v_link_id for update;
  select * into v_req from private.group_join_requests r where r.id = p_request_id for update;

  v_now := clock_timestamp();

  if v_req.status in ('completed', 'cancelled', 'expired') then
    raise exception 'terminal_outcome' using errcode = 'P0001';
  end if;

  if v_req.status not in ('claimed', 'invited')
     or v_req.lease_holder is distinct from p_admin_id
     or v_req.lease_generation is distinct from p_lease_generation
     or v_req.lease_deadline is null
     or v_req.lease_deadline <= v_now then
    raise exception 'stale_lease' using errcode = '42501';
  end if;

  if p_outcome in ('invited', 'completed') then
    if v_link.revoked_at is not null or v_link.expires_at <= v_now then
      raise exception 'link_unusable' using errcode = 'P0001';
    end if;
    if coalesce(p_group_invite_event_id, v_req.group_invite_event_id) is null then
      raise exception 'missing_invite_event_id' using errcode = '22023';
    end if;
  end if;

  if p_outcome = 'invited' then
    update private.group_join_requests r
    set status = 'invited',
        sender_id = coalesce(r.sender_id, p_admin_id),
        sender_mxid = coalesce(r.sender_mxid, v_admin_mxid),
        group_invite_event_id = coalesce(r.group_invite_event_id, p_group_invite_event_id),
        history_checkpoint = coalesce(p_history_checkpoint, r.history_checkpoint)
    where r.id = v_req.id
    returning * into v_req;
  elsif p_outcome = 'completed' then
    update private.group_join_requests r
    set status = 'completed',
        closed_at = v_now,
        lease_holder = null,
        lease_deadline = null,
        sender_id = coalesce(r.sender_id, p_admin_id),
        sender_mxid = coalesce(r.sender_mxid, v_admin_mxid),
        group_invite_event_id = coalesce(r.group_invite_event_id, p_group_invite_event_id),
        history_checkpoint = coalesce(p_history_checkpoint, r.history_checkpoint)
    where r.id = v_req.id
    returning * into v_req;
  else
    update private.group_join_requests r
    set status = 'cancelled',
        closed_at = v_now,
        lease_holder = null,
        lease_deadline = null,
        history_checkpoint = coalesce(p_history_checkpoint, r.history_checkpoint)
    where r.id = v_req.id
    returning * into v_req;
  end if;

  return query select
    v_req.id, v_req.link_id, v_link.group_room_id, v_req.status, v_req.lease_generation,
    v_req.sender_id, v_req.sender_mxid, v_req.group_invite_event_id, v_req.history_checkpoint,
    v_req.closed_at, v_req.updated_at;
end $$;

-- 7. Applicant status: applicants can inspect only their own requests.
create function public.group_invite_status(
  p_applicant_id uuid,
  p_request_id   uuid default null
)
returns table (
  request_id            uuid,
  link_id               uuid,
  group_room_id         text,
  role                  text,
  status                text,
  receipt               text,
  sender_mxid           text,
  group_invite_event_id text,
  closed_at             timestamptz,
  created_at            timestamptz,
  updated_at            timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    r.id, r.link_id, l.group_room_id, l.role, r.status, r.receipt,
    r.sender_mxid, r.group_invite_event_id, r.closed_at, r.created_at, r.updated_at
  from private.group_join_requests r
  join private.group_invite_links l on l.id = r.link_id
  where p_applicant_id is not null
    and r.owner_id = p_applicant_id
    and (p_request_id is null or r.id = p_request_id)
  order by r.created_at desc;
$$;

-- 8. Internal target lookups (service_role only) so Edge resolves the immutable group_room_id
-- from the database before checking Matrix admin authority on revoke or complete.
create function public.group_invite_link_target(p_link_id uuid)
returns table (
  link_id       uuid,
  owner_id      uuid,
  group_room_id text
)
language sql
stable
security definer
set search_path = ''
as $$
  select l.id, l.owner_id, l.group_room_id
  from private.group_invite_links l
  where l.id = p_link_id;
$$;

create function public.group_invite_request_target(p_request_id uuid)
returns table (
  request_id    uuid,
  link_id       uuid,
  group_room_id text,
  owner_id      uuid
)
language sql
stable
security definer
set search_path = ''
as $$
  select r.id, r.link_id, l.group_room_id, r.owner_id
  from private.group_join_requests r
  join private.group_invite_links l on l.id = r.link_id
  where r.id = p_request_id;
$$;

-- 9. Cleanup: close expired open requests, delete closed requests & proofs after 7 days,
-- and purge inactive links once dependent requests have aged out.
create function public.group_invite_cleanup()
returns table (
  expired_requests integer,
  deleted_requests integer,
  deleted_links    integer
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now     timestamptz := clock_timestamp();
  v_cutoff  timestamptz := v_now - interval '7 days';
  v_expired integer := 0;
  v_del_req integer := 0;
  v_del_lnk integer := 0;
begin
  update private.group_join_requests r
  set status = 'expired',
      closed_at = coalesce(r.closed_at, v_now),
      lease_holder = null,
      lease_deadline = null
  from private.group_invite_links l
  where r.link_id = l.id
    and r.status in ('pending', 'claimed', 'invited')
    and l.expires_at <= v_now;
  get diagnostics v_expired = row_count;

  delete from private.group_join_requests r
  where r.status in ('completed', 'cancelled', 'expired')
    and r.closed_at is not null
    and r.closed_at <= v_cutoff;
  get diagnostics v_del_req = row_count;

  delete from private.group_invite_links l
  where (
    (l.revoked_at is not null and l.revoked_at <= v_cutoff)
    or l.expires_at <= v_cutoff
  )
  and not exists (
    select 1 from private.group_join_requests r where r.link_id = l.id
  );
  get diagnostics v_del_lnk = row_count;

  return query select v_expired, v_del_req, v_del_lnk;
end $$;

-- A new owner needs CREATE on the schema while ownership moves; it's revoked right after.
grant create on schema public to group_invite_routine;

-- Assign routine ownership to the dedicated NOLOGIN NOBYPASSRLS role.
alter function public.group_invite_create(
  uuid, uuid, smallint, bytea, text, text, text, integer, timestamptz, bigint, bytea, bytea, bytea, bytea, bytea, smallint
) owner to group_invite_routine;

alter function public.group_invite_lookup(uuid, smallint, bytea) owner to group_invite_routine;

alter function public.group_invite_redeem(
  uuid, smallint, bytea, uuid, bytea, bytea, text, timestamptz, bytea, bytea, text
) owner to group_invite_routine;

alter function public.group_invite_revoke(uuid, uuid, boolean) owner to group_invite_routine;
alter function public.group_invite_claim(uuid, text, integer) owner to group_invite_routine;
alter function public.group_invite_complete(uuid, uuid, bigint, text, text, text) owner to group_invite_routine;
alter function public.group_invite_status(uuid, uuid) owner to group_invite_routine;
alter function public.group_invite_link_target(uuid) owner to group_invite_routine;
alter function public.group_invite_request_target(uuid) owner to group_invite_routine;
alter function public.group_invite_cleanup() owner to group_invite_routine;

-- Revoke default execution from everyone and grant ONLY the Edge RPCs to service_role.
revoke all on function private.guard_group_invite_link_update() from public, anon, authenticated, service_role;
revoke all on function private.guard_group_join_request_update() from public, anon, authenticated, service_role;

revoke all on function public.group_invite_create(
  uuid, uuid, smallint, bytea, text, text, text, integer, timestamptz, bigint, bytea, bytea, bytea, bytea, bytea, smallint
) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_lookup(uuid, smallint, bytea) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_redeem(
  uuid, smallint, bytea, uuid, bytea, bytea, text, timestamptz, bytea, bytea, text
) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_revoke(uuid, uuid, boolean) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_claim(uuid, text, integer) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_complete(uuid, uuid, bigint, text, text, text) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_status(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_link_target(uuid) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_request_target(uuid) from public, anon, authenticated, service_role;
revoke all on function public.group_invite_cleanup() from public, anon, authenticated, service_role;

grant execute on function public.group_invite_create(
  uuid, uuid, smallint, bytea, text, text, text, integer, timestamptz, bigint, bytea, bytea, bytea, bytea, bytea, smallint
) to service_role;
grant execute on function public.group_invite_lookup(uuid, smallint, bytea) to service_role;
grant execute on function public.group_invite_redeem(
  uuid, smallint, bytea, uuid, bytea, bytea, text, timestamptz, bytea, bytea, text
) to service_role;
grant execute on function public.group_invite_revoke(uuid, uuid, boolean) to service_role;
grant execute on function public.group_invite_claim(uuid, text, integer) to service_role;
grant execute on function public.group_invite_complete(uuid, uuid, bigint, text, text, text) to service_role;
grant execute on function public.group_invite_status(uuid, uuid) to service_role;
grant execute on function public.group_invite_link_target(uuid) to service_role;
grant execute on function public.group_invite_request_target(uuid) to service_role;
grant execute on function public.group_invite_cleanup() to service_role;

-- Only needed while assigning ownership above.
revoke create on schema public from group_invite_routine;
revoke group_invite_routine from current_user;
