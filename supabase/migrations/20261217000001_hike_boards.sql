-- Ranked hiking: "Fastest up" trail boards (step 6 mockup, Ranked hiking; owner 2026-12-16: "include fastest up
-- times and public boards"). A board row holds a climb time, its length and gain, an OpenStreetMap trail ID and
-- a season. Routes never leave the phone. Board results are not encrypted, which the app says. The server keeps
-- only the day a time was sent (to the day, not the hour), times show from the next day, and boards never show a date.

-- Who sees my times, and how much of each end of a route is trimmed before it's shared. Off by default.
create table public.hike_ranked_settings (
  owner_id    uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  visibility  public.visibility_t not null default 'private',
  enabled     boolean not null default false,
  trim_meters integer not null default 402 check (trim_meters in (402, 805, 1609)),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create trigger touch_hike_ranked_settings before update on public.hike_ranked_settings
  for each row execute function public.touch_updated_at();
alter table public.hike_ranked_settings enable row level security;
create policy hike_settings_select on public.hike_ranked_settings for select to authenticated using (owner_id = auth.uid());
create policy hike_settings_insert on public.hike_ranked_settings for insert to authenticated with check (owner_id = auth.uid());
create policy hike_settings_update on public.hike_ranked_settings for update to authenticated
  using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create policy hike_settings_delete on public.hike_ranked_settings for delete to authenticated using (owner_id = auth.uid());
grant select, insert (owner_id, visibility, enabled, trim_meters), update (visibility, enabled, trim_meters), delete
  on public.hike_ranked_settings to authenticated;

-- One timed climb. Written only by submit_hike_time, which checks it; the owner can read and delete their own.
-- visibility follows the owner's setting: 'public' is Everyone, 'contacts' is people they follow, 'private' only them.
create table public.hike_board_times (
  id            uuid primary key default gen_random_uuid(),
  owner_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  visibility    public.visibility_t not null default 'private',
  trail_ref     text not null check (trail_ref ~ '^osm:(way|relation)/[0-9]{1,15}$'),
  season        text not null check (season ~ '^[0-9]{4}-Q[1-4]$'),
  climb_seconds integer not null check (climb_seconds between 60 and 86400),
  climb_meters  integer not null check (climb_meters between 100 and 50000),
  gain_meters   integer not null check (gain_meters between 100 and 9000),
  -- Kept to the day: the next midnight UTC at the earliest, and never the hour a hike ended.
  visible_after timestamptz not null default date_trunc('day', now()) + interval '1 day',
  created_at    timestamptz not null default date_trunc('day', now()),
  updated_at    timestamptz not null default date_trunc('day', now())
);
create index hike_board_times_board on public.hike_board_times (trail_ref, season, climb_seconds);
create index hike_board_times_owner on public.hike_board_times (owner_id, created_at desc);
alter table public.hike_board_times enable row level security;
create policy hike_times_select on public.hike_board_times for select to authenticated using (owner_id = auth.uid());
create policy hike_times_delete on public.hike_board_times for delete to authenticated using (owner_id = auth.uid());
grant select (id, trail_ref, season, climb_seconds, climb_meters, gain_meters, visibility), delete
  on public.hike_board_times to authenticated;

-- A change of audience applies to times already sent.
create function private.hike_settings_follow() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.hike_board_times set visibility = new.visibility
  where owner_id = new.owner_id and visibility is distinct from new.visibility;
  return new;
end;
$$;
create trigger hike_settings_follow after insert or update of visibility on public.hike_ranked_settings
  for each row execute function private.hike_settings_follow();

-- Every send, for the daily limit, so deleting a time doesn't give its place back. Private schema: no API access.
create table private.hike_board_sends (
  owner_id uuid not null references auth.users(id) on delete cascade,
  sent_at  timestamptz not null default now()
);
create index hike_board_sends_owner on private.hike_board_sends (owner_id, sent_at desc);
revoke all on private.hike_board_sends from public, anon, authenticated;

-- A report that a time looks wrong. Private to the reporter; three reports from different people hide a time
-- from boards until it's reviewed.
create table public.hike_board_flags (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  time_id    uuid not null references public.hike_board_times(id) on delete cascade,
  reason     text not null check (reason in ('speed', 'wrong_climb', 'other')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (owner_id, time_id)
);
create index hike_board_flags_time on public.hike_board_flags (time_id);
alter table public.hike_board_flags enable row level security;
create policy hike_flags_select on public.hike_board_flags for select to authenticated using (owner_id = auth.uid());
create policy hike_flags_delete on public.hike_board_flags for delete to authenticated using (owner_id = auth.uid());
-- Inserted only through flag_hike_time, which checks the time can be seen and isn't the reporter's own.
grant select, delete on public.hike_board_flags to authenticated;

-- Sends one climb. The phone checks speed first; this checks it again, plus the daily limit, the season (this
-- quarter or the last, as the phone names it from when the hike ended) and that the climb's length and gain
-- match what others sent for the same trail.
create function public.submit_hike_time(p_trail text, p_season text, p_seconds integer, p_meters integer, p_gain integer)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  settings public.hike_ranked_settings;
  this_q text := to_char(now() at time zone 'utc', 'YYYY') || '-Q' || to_char(now() at time zone 'utc', 'Q');
  last_q text := to_char((now() - interval '3 months') at time zone 'utc', 'YYYY') || '-Q'
                 || to_char((now() - interval '3 months') at time zone 'utc', 'Q');
  others integer;
  usual_meters numeric;
  usual_gain numeric;
  made uuid;
begin
  if me is null then raise exception 'not signed in'; end if;
  select * into settings from public.hike_ranked_settings where owner_id = me;
  if settings is null or not settings.enabled then raise exception 'ranked is off'; end if;
  if p_season is null or p_season not in (this_q, last_q) then raise exception 'wrong season'; end if;
  if p_seconds is null or p_meters is null or p_gain is null or p_seconds < 60 then raise exception 'unlikely speed'; end if;
  -- About 9 km/h along the trail, or 1,500 m of climbing an hour, is faster than a hike.
  if p_meters::numeric / p_seconds > 2.5 or p_gain::numeric * 3600 / p_seconds > 1500 then
    raise exception 'unlikely speed';
  end if;
  -- Once three other people have timed a trail, a climb more than a quarter shorter or lower than theirs isn't it.
  select count(distinct owner_id), percentile_cont(0.5) within group (order by climb_meters),
         percentile_cont(0.5) within group (order by gain_meters)
    into others, usual_meters, usual_gain
  from public.hike_board_times where trail_ref = p_trail and owner_id <> me;
  if others >= 3 and (p_meters < usual_meters * 0.75 or p_gain < usual_gain * 0.75) then
    raise exception 'wrong climb';
  end if;
  if (select count(*) from private.hike_board_sends where owner_id = me and sent_at > now() - interval '1 day') >= 20 then
    raise exception 'too many times';
  end if;
  insert into private.hike_board_sends (owner_id) values (me);
  insert into public.hike_board_times (owner_id, visibility, trail_ref, season, climb_seconds, climb_meters, gain_meters)
  values (me, settings.visibility, p_trail, p_season, p_seconds, p_meters, p_gain)
  returning id into made;
  return made;
end;
$$;

-- What a signed-in person may see on a board, best time per person. p_scope 'following' keeps only people
-- they follow (and themselves). p_season null is all-time. Dates are never returned.
create function public.hike_board(p_trail text, p_season text, p_scope text)
returns table(rank integer, time_id uuid, handle text, display_name text, seconds integer, mine boolean)
language sql stable security definer set search_path = '' as $$
  with visible as (
    select t.* from public.hike_board_times t
    where t.trail_ref = p_trail and (p_season is null or t.season = p_season)
      and (t.owner_id = auth.uid() or (
        t.visible_after <= now()
        and (select count(*) from public.hike_board_flags f where f.time_id = t.id) < 3
        and (t.visibility = 'public'
             or (t.visibility = 'contacts' and exists (
               select 1 from public.social_follows s
               where s.owner_id = t.owner_id and s.followee_id = auth.uid() and s.approved)))
        and not private.social_hidden(t.owner_id)))
      and (p_scope is distinct from 'following' or t.owner_id = auth.uid() or exists (
        select 1 from public.social_follows s where s.owner_id = auth.uid() and s.followee_id = t.owner_id and s.approved))
  ),
  best as (
    select distinct on (owner_id) * from visible order by owner_id, climb_seconds, id
  )
  select (row_number() over (order by b.climb_seconds, b.id))::integer, b.id, p.handle::text,
    case when p.visibility = 'public' then p.display_name end, b.climb_seconds, b.owner_id = auth.uid()
  from best b join public.profiles p on p.id = b.owner_id
  order by b.climb_seconds, b.id
  limit 100;
$$;

-- The public website's board: Everyone times only, best per person, no dates.
create function public.public_hike_board(p_trail text, p_season text)
returns table(rank integer, handle text, display_name text, seconds integer)
language sql stable security definer set search_path = '' as $$
  with best as (
    select distinct on (t.owner_id) t.owner_id, t.climb_seconds, t.id from public.hike_board_times t
    where t.trail_ref = p_trail and (p_season is null or t.season = p_season)
      and t.visibility = 'public' and t.visible_after <= now()
      and (select count(*) from public.hike_board_flags f where f.time_id = t.id) < 3
    order by t.owner_id, t.climb_seconds, t.id
  )
  select (row_number() over (order by b.climb_seconds, b.id))::integer, p.handle::text,
    case when p.visibility = 'public' then p.display_name end, b.climb_seconds
  from best b join public.profiles p on p.id = b.owner_id
  order by b.climb_seconds, b.id
  limit 100;
$$;

-- Reports a time someone else sent that the reporter can see.
create function public.flag_hike_time(p_time uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not signed in'; end if;
  if not exists (
    select 1 from public.hike_board_times t
    where t.id = p_time and t.owner_id <> me and t.visible_after <= now()
      and not private.social_hidden(t.owner_id)
      and (t.visibility = 'public' or (t.visibility = 'contacts' and exists (
        select 1 from public.social_follows s where s.owner_id = t.owner_id and s.followee_id = me and s.approved)))
  ) then raise exception 'no such time'; end if;
  if (select count(*) from public.hike_board_flags where owner_id = me and created_at > now() - interval '1 day') >= 30 then
    raise exception 'too many reports';
  end if;
  insert into public.hike_board_flags (owner_id, time_id, reason) values (me, p_time, p_reason)
  on conflict (owner_id, time_id) do update set reason = excluded.reason;
end;
$$;

revoke all on function public.submit_hike_time(text, text, integer, integer, integer) from public;
revoke all on function public.hike_board(text, text, text) from public;
revoke all on function public.public_hike_board(text, text) from public;
revoke all on function public.flag_hike_time(uuid, text) from public;
revoke all on function private.hike_settings_follow() from public;
grant execute on function public.submit_hike_time(text, text, integer, integer, integer) to authenticated;
grant execute on function public.hike_board(text, text, text) to authenticated;
grant execute on function public.public_hike_board(text, text) to anon, authenticated;
grant execute on function public.flag_hike_time(uuid, text) to authenticated;
