-- Bluesky in For you, temporary (issue 303, owner 2026-12-06). Reading Bluesky never touches Totality's
-- server. Only two things are kept here, both private to you: the Bluesky posts you saved (their at-uri)
-- and the Bluesky accounts you hid in Totality (their DID). Your Bluesky sign-in is never stored here.

create table public.social_bluesky_saves (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  uri        text not null check (uri ~ '^at://did:[a-z0-9]+:[A-Za-z0-9._:%-]{1,200}/app\.bsky\.feed\.post/[A-Za-z0-9]{1,64}$'),
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (owner_id, uri)
);
alter table public.social_bluesky_saves enable row level security;
create policy social_bluesky_saves_select on public.social_bluesky_saves for select to authenticated using (owner_id = auth.uid());
create policy social_bluesky_saves_insert on public.social_bluesky_saves for insert to authenticated
  with check (owner_id = auth.uid() and (select count(*) from public.social_bluesky_saves s where s.owner_id = auth.uid()) < 2000);
create policy social_bluesky_saves_delete on public.social_bluesky_saves for delete to authenticated using (owner_id = auth.uid());
grant select, delete on public.social_bluesky_saves to authenticated;
grant insert (uri) on public.social_bluesky_saves to authenticated;

create table public.social_bluesky_hidden (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  did        text not null check (did ~ '^did:[a-z0-9]+:[A-Za-z0-9._:%-]{1,200}$'),
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (owner_id, did)
);
alter table public.social_bluesky_hidden enable row level security;
create policy social_bluesky_hidden_select on public.social_bluesky_hidden for select to authenticated using (owner_id = auth.uid());
create policy social_bluesky_hidden_insert on public.social_bluesky_hidden for insert to authenticated
  with check (owner_id = auth.uid() and (select count(*) from public.social_bluesky_hidden h where h.owner_id = auth.uid()) < 5000);
create policy social_bluesky_hidden_delete on public.social_bluesky_hidden for delete to authenticated using (owner_id = auth.uid());
grant select, delete on public.social_bluesky_hidden to authenticated;
grant insert (did) on public.social_bluesky_hidden to authenticated;
