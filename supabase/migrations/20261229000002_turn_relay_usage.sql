-- Voice calls between networks go through a relay that is free up to 1,000 GB a month (D4). Nothing here can read
-- what the relay has really carried, so this counts what we hand out instead: every pass sets aside more than a voice
-- call uses in the time the pass lasts, and once 900 GB is set aside no more are given. It's an estimate, not a
-- meter: someone who changed the app could push more than their share through a pass, which is what the limit for
-- each person and the billing alerts are for.

-- How much was set aside each day, for everyone together. Nothing about who, or which call.
create table private.turn_relay_days (
  day            date primary key,
  reserved_bytes bigint not null check (reserved_bytes >= 0)
);
alter table private.turn_relay_days enable row level security;
create policy turn_relay_days_no_direct_access on private.turn_relay_days for all to authenticated
  using (false) with check (false);
revoke all on private.turn_relay_days from public, anon, authenticated, service_role;

-- How many passes each person had this hour and this day. It's here, not in the function's memory, so it holds
-- when the function restarts or runs in two places. Gone a day after their last pass.
create table private.turn_relay_people (
  owner_id    uuid primary key references auth.users(id) on delete cascade,
  visibility  public.visibility_t not null default 'private' check (visibility = 'private'),
  hour_start  timestamptz not null,
  hour_passes integer not null check (hour_passes >= 0),
  day_start   timestamptz not null,
  day_passes  integer not null check (day_passes >= 0)
);
alter table private.turn_relay_people enable row level security;
create policy turn_relay_people_no_direct_access on private.turn_relay_people for all to authenticated
  using (false) with check (false);
revoke all on private.turn_relay_people from public, anon, authenticated, service_role;

-- Sets one pass aside. 'allowed', 'limited' for this person, or 'capped' for everyone. Only 'allowed' counts.
create function public.turn_pass_reserve(p_owner uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  -- A pass lasts two hours. A voice call sends each phone about 65 kbit/s, which is about 60 MB in that time.
  per_pass constant bigint := 100000000;
  cap      constant bigint := 900000000000;
  today    constant date := (now() at time zone 'UTC')::date;
  p private.turn_relay_people;
begin
  if p_owner is null then raise exception 'no owner'; end if;
  -- One at a time, so two calls at once can't both take the last of it.
  perform pg_advisory_xact_lock(hashtextextended('turn_relay', 0));
  delete from private.turn_relay_people where day_start <= now() - interval '1 day' and hour_start <= now() - interval '1 hour';
  insert into private.turn_relay_people values (p_owner, 'private', now(), 0, now(), 0) on conflict (owner_id) do nothing;
  select * into strict p from private.turn_relay_people where owner_id = p_owner;
  if p.hour_start <= now() - interval '1 hour' then p.hour_start := now(); p.hour_passes := 0; end if;
  if p.day_start <= now() - interval '1 day' then p.day_start := now(); p.day_passes := 0; end if;
  if p.hour_passes >= 20 or p.day_passes >= 60 then return 'limited'; end if;
  -- Any 31 days in a row, so it holds whichever day of the month the bill starts on.
  if (select coalesce(sum(d.reserved_bytes), 0) from private.turn_relay_days d where d.day > today - 31) + per_pass > cap then
    return 'capped';
  end if;
  insert into private.turn_relay_days as d values (today, per_pass)
    on conflict (day) do update set reserved_bytes = d.reserved_bytes + per_pass;
  delete from private.turn_relay_days where day <= today - 62;
  update private.turn_relay_people set hour_start = p.hour_start, hour_passes = p.hour_passes + 1,
    day_start = p.day_start, day_passes = p.day_passes + 1 where owner_id = p_owner;
  return 'allowed';
end $$;
revoke all on function public.turn_pass_reserve(uuid) from public, anon, authenticated;
grant execute on function public.turn_pass_reserve(uuid) to service_role;
