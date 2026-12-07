-- Temporary Bluesky feed (issue 303). Saved post URIs and hidden account DIDs are sealed on-device.
-- The keyed digest is scoped to a Totality account and one list. Bluesky credentials stay on-device.

create table public.social_bluesky_saves (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  digest     uuid not null,
  ciphertext bytea not null check (octet_length(ciphertext) = 425),
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (owner_id, digest)
);
alter table public.social_bluesky_saves enable row level security;
create policy social_bluesky_saves_select on public.social_bluesky_saves for select to authenticated using (owner_id = auth.uid());
create policy social_bluesky_saves_insert on public.social_bluesky_saves for insert to authenticated
  with check (owner_id = auth.uid());
create policy social_bluesky_saves_delete on public.social_bluesky_saves for delete to authenticated using (owner_id = auth.uid());
grant select, delete on public.social_bluesky_saves to authenticated;
grant insert (owner_id, digest, ciphertext) on public.social_bluesky_saves to authenticated;

create table public.social_bluesky_hidden (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  digest     uuid not null,
  ciphertext bytea not null check (octet_length(ciphertext) = 425),
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (owner_id, digest)
);
alter table public.social_bluesky_hidden enable row level security;
create policy social_bluesky_hidden_select on public.social_bluesky_hidden for select to authenticated using (owner_id = auth.uid());
create policy social_bluesky_hidden_insert on public.social_bluesky_hidden for insert to authenticated
  with check (owner_id = auth.uid());
create policy social_bluesky_hidden_delete on public.social_bluesky_hidden for delete to authenticated using (owner_id = auth.uid());
grant select, delete on public.social_bluesky_hidden to authenticated;
grant insert (owner_id, digest, ciphertext) on public.social_bluesky_hidden to authenticated;

-- AFTER triggers count only successful row changes, including bulk statements and conflict retries.
-- Each upsert locks the owner's counter row. The checks roll the whole statement back on overflow.
create table private.social_bluesky_counts (
  owner_id uuid primary key references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  saves integer not null default 0 check (saves between 0 and 2000),
  hidden integer not null default 0 check (hidden between 0 and 5000)
);
alter table private.social_bluesky_counts enable row level security;
revoke all on private.social_bluesky_counts from public, anon, authenticated;
create policy social_bluesky_counts_maintain on private.social_bluesky_counts for all to postgres
  using (true) with check (true);

create function private.count_social_bluesky_activity() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  for_saves boolean := tg_table_name = 'social_bluesky_saves';
begin
  if tg_op = 'INSERT' then
    insert into private.social_bluesky_counts as counts (owner_id, saves, hidden)
      values (new.owner_id, for_saves::integer, (not for_saves)::integer)
      on conflict (owner_id) do update
        set saves = counts.saves + excluded.saves, hidden = counts.hidden + excluded.hidden;
  else
    -- The counter may already be gone during a cascading account deletion.
    update private.social_bluesky_counts
      set saves = saves - for_saves::integer, hidden = hidden - (not for_saves)::integer
      where owner_id = old.owner_id;
  end if;
  return null;
end;
$$;
revoke all on function private.count_social_bluesky_activity() from public, anon, authenticated;

create trigger social_bluesky_saves_count
  after insert or delete on public.social_bluesky_saves
  for each row execute function private.count_social_bluesky_activity();
create trigger social_bluesky_hidden_count
  after insert or delete on public.social_bluesky_hidden
  for each row execute function private.count_social_bluesky_activity();
