-- In-app account deletion with a 7-day grace period (GAP-05 / D5).
-- Undeployed: apply only after PR merge and passing scripts/check-schema-invariants.sql.
-- Covers every server store idempotently so a failed step can be retried safely without partial corruption.
-- Backups let go of deleted data about a week after removal completes.

create table if not exists private.account_deletions (
  owner_id         uuid primary key references auth.users(id) on delete cascade,
  visibility       public.visibility_t not null default 'private' check (visibility = 'private'),
  username         text not null,
  requested_at     timestamptz not null default now(),
  scheduled_for    timestamptz not null default (now() + interval '7 days'),
  cancelled_at          timestamptz,
  mxid                  text,
  ownership_verified_at timestamptz,
  access_revoked_at     timestamptz,
  claim_id              uuid unique,
  expected_step         text,
  attempt_count         int not null default 0,
  next_retry_at         timestamptz not null default now(),
  completed_steps       text[] not null default '{}',
  last_error            text,
  updated_at            timestamptz not null default now()
);

alter table private.account_deletions enable row level security;
drop policy if exists account_deletions_no_direct_access on private.account_deletions;
create policy account_deletions_no_direct_access on private.account_deletions
  for all to authenticated using (false) with check (false);
revoke all on private.account_deletions from public, anon, authenticated, service_role;

-- Returns the caller's pending deletion status, if any.
create or replace function public.account_deletion_status() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  rec private.account_deletions%rowtype;
begin
  if me is null or not gate.session_ok() then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  select * into rec from private.account_deletions
  where owner_id = me and cancelled_at is null;
  if not found then return null; end if;
  return jsonb_build_object(
    'scheduledFor', rec.scheduled_for,
    'completedSteps', rec.completed_steps
  );
end $$;

-- Schedules deletion 7 days out for the signed-in user. Safe to repeat (keeps existing scheduled_for).
create or replace function public.request_account_deletion(p_username text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  actual text;
  actual_mxid text;
  rec private.account_deletions%rowtype;
begin
  if me is null or not gate.session_ok() then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  select split_part(email, '@', 1) into actual from auth.users where id = me;
  if actual is null or lower(trim(p_username)) is distinct from lower(actual) then
    raise exception 'username mismatch' using errcode = '22023';
  end if;

  if exists (select 1 from public.group_pages where owner_id = me) then
    raise exception 'hand over group pages first' using errcode = '42501';
  end if;
  select mxid into actual_mxid from public.profiles where id = me;
  insert into private.account_deletions (owner_id, username, mxid, requested_at, scheduled_for, cancelled_at, ownership_verified_at, completed_steps, last_error, updated_at)
  values (me, actual, actual_mxid, now(), now() + interval '7 days', null, null, '{}', null, now())
  on conflict (owner_id) do update
    set cancelled_at = null,
        mxid = coalesce(excluded.mxid, private.account_deletions.mxid),
        requested_at = case when private.account_deletions.cancelled_at is not null
                            then now() else private.account_deletions.requested_at end,
        scheduled_for = case
          when private.account_deletions.cancelled_at is not null then now() + interval '7 days'
          else private.account_deletions.scheduled_for
        end,
        updated_at = now()
  returning * into rec;

  return jsonb_build_object(
    'scheduledFor', rec.scheduled_for,
    'completedSteps', rec.completed_steps
  );
end $$;

-- Cancels a pending deletion during the 7-day grace period.
create or replace function public.cancel_account_deletion() returns boolean
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if me is null or not gate.session_ok() then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  update private.account_deletions
  set cancelled_at = now(), updated_at = now()
  where owner_id = me and cancelled_at is null and scheduled_for > clock_timestamp()
    and cardinality(completed_steps) = 0;
  return found;
end $$;

-- Records one completed deletion step (service_role only, called by delete-account edge function).
create or replace function public.account_deletion_mark_step(p_owner uuid, p_step text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_step is null or p_step not in ('account_database', 'matrix_account', 'sealed_files',
      'social_media', 'mailbox', 'profile_and_photo', 'push_tokens', 'group_invites', 'saved_keys') then
    raise exception 'unknown step' using errcode = '22023';
  end if;
  update private.account_deletions
  set completed_steps = (
        select array_agg(distinct s) from unnest(array_append(completed_steps, p_step)) as s
      ),
      last_error = null,
      updated_at = now()
  where owner_id = p_owner and cancelled_at is null and scheduled_for <= now();
  if not found then raise exception 'deletion not due' using errcode = '42501'; end if;
end $$;

-- Deletes database-side group invites, saved keys, and user-owned records idempotently (service_role only).
create or replace function public.account_deletion_purge_db(p_owner uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from private.account_deletions
    where owner_id = p_owner and cancelled_at is null and scheduled_for <= now() for update;
  if not found or exists (select 1 from public.group_pages where owner_id = p_owner) then
    raise exception 'deletion not due' using errcode = '42501';
  end if;

  delete from private.group_join_requests where owner_id = p_owner;
  delete from private.group_invite_links where owner_id = p_owner;
  delete from public.invites where owner_id = p_owner;
  delete from public.key_backups where owner_id = p_owner;
  delete from public.push_tokens where owner_id = p_owner;
  delete from public.account_home_layouts where owner_id = p_owner;
  delete from public.web_browsers where owner_id = p_owner;
  delete from public.devices where owner_id = p_owner;
  delete from public.identity_keys where user_id = p_owner;
  delete from public.contacts where owner_id = p_owner;
  delete from public.content_shares where owner_id = p_owner;
  delete from public.notifications where owner_id = p_owner;
  delete from public.ai_grants where owner_id = p_owner;
  delete from private.password_resets where owner_id = p_owner;
  delete from private.password_reset_uses where owner_id = p_owner;
  delete from private.two_factor_challenges where owner_id = p_owner;
  delete from private.two_factor_resets where owner_id = p_owner;
end $$;

-- Runs one database-backed deletion step independently so retries never repeat completed work (service_role only).
create or replace function public.account_deletion_purge_step(p_owner uuid, p_step text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from private.account_deletions
    where owner_id = p_owner and cancelled_at is null and scheduled_for <= now() for update;
  if not found or exists (select 1 from public.group_pages where owner_id = p_owner) then
    raise exception 'deletion not due' using errcode = '42501';
  end if;

  case p_step
    when 'account_database' then
      delete from public.account_home_layouts where owner_id = p_owner;
      delete from public.web_browsers where owner_id = p_owner;
      delete from public.devices where owner_id = p_owner;
      delete from public.identity_keys where user_id = p_owner;
      delete from public.contacts where owner_id = p_owner;
      delete from public.content_shares where owner_id = p_owner;
      delete from public.notifications where owner_id = p_owner;
      delete from public.ai_grants where owner_id = p_owner;
      delete from private.password_resets where owner_id = p_owner;
      delete from private.password_reset_uses where owner_id = p_owner;
      delete from private.two_factor_challenges where owner_id = p_owner;
      delete from private.two_factor_resets where owner_id = p_owner;
    when 'push_tokens' then
      delete from public.push_tokens where owner_id = p_owner;
    when 'group_invites' then
      delete from private.group_join_requests where owner_id = p_owner;
      delete from private.group_invite_links where owner_id = p_owner;
      delete from public.invites where owner_id = p_owner;
    when 'saved_keys' then
      delete from public.key_backups where owner_id = p_owner;
    when 'profile_and_photo' then
      delete from public.profiles where id = p_owner;
    else
      raise exception 'unknown db step' using errcode = '22023';
  end case;
end $$;

-- Persists the verified Matrix identity and ownership check before destructive work starts (service_role only).
create or replace function public.account_deletion_checkpoint_ownership(p_owner uuid, p_mxid text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update private.account_deletions
  set mxid = coalesce(p_mxid, mxid),
      ownership_verified_at = now(),
      last_error = null,
      updated_at = now()
  where owner_id = p_owner and cancelled_at is null and scheduled_for <= now()
    and not exists (select 1 from public.group_pages where owner_id = p_owner);
  if not found then raise exception 'deletion not due' using errcode = '42501'; end if;
end $$;

-- Records that Auth access was revoked before destructive cleanup starts (service_role only).
create or replace function public.account_deletion_mark_access_revoked(p_owner uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update private.account_deletions
  set access_revoked_at = coalesce(access_revoked_at, now()),
      last_error = null,
      updated_at = now()
  where owner_id = p_owner and cancelled_at is null and scheduled_for <= now();
  if not found then raise exception 'deletion not due' using errcode = '42501'; end if;
  -- A token handed out before the ban would still work for up to an hour. Without its session it doesn't.
  delete from auth.sessions where user_id = p_owner;
end $$;

-- Claims due jobs for one run (service_role only). Due is decided by this database's clock alone. A claimed job
-- isn't handed out again for 15 minutes, longer than any run can last, so two timers do the work once and a
-- run that stops half way is taken up again. Backed-off jobs never block newer ones.
create or replace function public.account_deletion_due_jobs(p_limit int default 25) returns jsonb
language sql volatile security definer set search_path = '' as $$
  with due as (
    select owner_id, next_retry_at as was
    from private.account_deletions
    where cancelled_at is null
      and scheduled_for <= now()
      and next_retry_at <= now()
    order by next_retry_at asc, scheduled_for asc
    limit greatest(1, least(coalesce(p_limit, 25), 100))
    for update skip locked
  ), claimed as (
    update private.account_deletions d
    set claim_id = gen_random_uuid(), expected_step = 'ownership',
        next_retry_at = now() + interval '15 minutes', updated_at = now()
    from due
    where d.owner_id = due.owner_id
    returning d.*, due.was
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'claim', claim_id, 'step', expected_step, 'ownerId', owner_id,
    'username', username,
    'mxid', mxid,
    'scheduledFor', scheduled_for,
    'ownershipVerifiedAt', ownership_verified_at,
    'accessRevokedAt', access_revoked_at,
    'attemptCount', attempt_count,
    'nextRetryAt', next_retry_at,
    'completedSteps', completed_steps
  ) order by was asc, scheduled_for asc), '[]'::jsonb)
  from claimed;
$$;

-- How many deletions are more than a day past due, for the owner's alert. A number and nothing else.
create or replace function public.account_deletion_overdue() returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from private.account_deletions
  where cancelled_at is null and scheduled_for <= now() - interval '1 day';
$$;

-- Records a recoverable error on a due deletion job with exponential backoff while keeping completed_steps intact (service_role only).
create or replace function public.account_deletion_fail(p_owner uuid, p_error text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update private.account_deletions
  set claim_id = null, expected_step = null, attempt_count = attempt_count + 1,
      next_retry_at = now() + make_interval(secs => least(86400, 300 * power(2, least(attempt_count, 8))::int)),
      last_error = left(coalesce(p_error, 'failed'), 200),
      updated_at = now()
  where owner_id = p_owner and cancelled_at is null and scheduled_for <= now();
end $$;

-- Verifies every deletion step is complete before the worker deletes the Auth user last (service_role only).
create or replace function public.account_deletion_finish(p_owner uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  done text[];
begin
  select completed_steps into done from private.account_deletions
  where owner_id = p_owner and cancelled_at is null and scheduled_for <= now()
  for update;
  -- Removing the account would take any group page with it, so one must have been handed over.
  if done is null or exists (select 1 from public.group_pages where owner_id = p_owner) then
    raise exception 'deletion not due' using errcode = '42501';
  end if;
  if not (done @> array[
    'account_database', 'matrix_account', 'sealed_files', 'social_media',
    'mailbox', 'profile_and_photo', 'push_tokens', 'group_invites', 'saved_keys'
  ]) then
    raise exception 'deletion steps incomplete' using errcode = '22023';
  end if;
  update private.account_deletions
  set last_error = null, updated_at = now()
  where owner_id = p_owner;
end $$;

revoke all on function
  public.account_deletion_status(),
  public.request_account_deletion(text),
  public.cancel_account_deletion(),
  public.account_deletion_mark_step(uuid, text),
  public.account_deletion_purge_db(uuid),
  public.account_deletion_purge_step(uuid, text),
  public.account_deletion_checkpoint_ownership(uuid, text),
  public.account_deletion_mark_access_revoked(uuid),
  public.account_deletion_due_jobs(int),
  public.account_deletion_overdue(),
  public.account_deletion_fail(uuid, text),
  public.account_deletion_finish(uuid)
  from public, anon, authenticated, service_role;

grant execute on function
  public.account_deletion_status(),
  public.request_account_deletion(text),
  public.cancel_account_deletion()
  to authenticated;

grant execute on function
  public.account_deletion_mark_step(uuid, text),
  public.account_deletion_purge_db(uuid),
  public.account_deletion_purge_step(uuid, text),
  public.account_deletion_checkpoint_ownership(uuid, text),
  public.account_deletion_mark_access_revoked(uuid),
  public.account_deletion_due_jobs(int),
  public.account_deletion_overdue(),
  public.account_deletion_fail(uuid, text),
  public.account_deletion_finish(uuid)
  to service_role;

select gate.guard_tables();

-- The timer never supplies an identity. The row lock consumes exactly one
-- expected report. Each new lease starts the entire private checklist again.
create function public.account_deletion_report(p_claim uuid, p_step text, p_ok boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  job private.account_deletions%rowtype;
  steps constant text[] := array['ownership','ban','matrix_account','sealed_files',
    'social_media','mailbox','profile_and_photo','push_tokens','storage'];
  following text;
begin
  select * into job from private.account_deletions
    where claim_id = p_claim and expected_step = p_step and cancelled_at is null
      and scheduled_for <= now() for update;
  if not found or job.next_retry_at <= clock_timestamp() then return null; end if;
  if p_ok is not true or job.mxid is null
     or exists (select 1 from public.group_pages where owner_id=job.owner_id) then
    perform public.account_deletion_fail(job.owner_id, p_step);
    return jsonb_build_object('failed',true);
  end if;

  if p_step = 'ownership' then
    perform public.account_deletion_checkpoint_ownership(job.owner_id, job.mxid);
  elsif p_step = 'ban' then
    perform public.account_deletion_mark_access_revoked(job.owner_id);
  elsif p_step = 'storage' then
    perform public.account_deletion_purge_db(job.owner_id);
    perform public.account_deletion_purge_step(job.owner_id,'profile_and_photo');
    perform public.account_deletion_mark_step(job.owner_id,'account_database');
    perform public.account_deletion_mark_step(job.owner_id,'group_invites');
    perform public.account_deletion_mark_step(job.owner_id,'saved_keys');
    perform public.account_deletion_finish(job.owner_id);
    -- Same transaction as the final due, ownership and completion checks.
    delete from auth.users where id=job.owner_id;
    return jsonb_build_object('deleted',true);
  else
    perform public.account_deletion_mark_step(job.owner_id,p_step);
  end if;
  following := steps[array_position(steps,p_step)+1];
  update private.account_deletions set expected_step=following where owner_id=job.owner_id;
  return jsonb_build_object('claim',p_claim,'step',following,'ownerId',job.owner_id,
    'username',job.username,'mxid',job.mxid);
end $$;
revoke all on function public.account_deletion_report(uuid,text,boolean) from public,anon,authenticated;
grant execute on function public.account_deletion_report(uuid,text,boolean) to service_role;
