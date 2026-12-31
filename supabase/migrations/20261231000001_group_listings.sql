-- Public groups (GAP-11, D1). A group's roles are in its encrypted rooms, so this uses the same page as group
-- articles (20261224000001): a server-made ID, a keyed binding, an owner, who may publish, and handover by offer and
-- accept. A listing is a row beside the page. It holds only what anyone signed in may see: a description, a small copy
-- of a picture, the number of members and, if someone chose to, an invite link. The name is the page's. None of it is
-- encrypted, and the screen says so. A page made for articles isn't findable, and a page made to be findable takes
-- no articles.

alter table public.group_pages add column articles boolean not null default true;

create table public.group_listings (
  page_id      uuid primary key,
  owner_id     uuid not null,
  visibility   public.visibility_t not null default 'public' check (visibility = 'public'),
  description  text not null default '' check (char_length(description) <= 500),
  -- A JPEG the phone rebuilt from pixels, so nothing from the original file comes with it.
  picture      bytea check (octet_length(picture) between 4 and 100000 and substring(picture from 1 for 3) = '\xffd8ff'::bytea),
  member_count int check (member_count between 1 and 100000),
  counted_at   timestamptz not null default now(),
  invite_link  text check (char_length(invite_link) <= 300 and invite_link ~
    '^https://invite\.usetotality\.com/g#[A-Za-z0-9_-]{43}\.[A-Za-z0-9_-]{43}\.[A-Za-z0-9_-]{43}$'),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  foreign key (page_id, owner_id) references public.group_pages (id, owner_id) on update cascade on delete cascade
);
create index group_listings_owner on public.group_listings (owner_id);
create trigger touch_group_listings before update on public.group_listings
  for each row execute function public.touch_updated_at();

-- Groups someone blocked from their own search. It names a page, not a person.
create table public.group_listing_blocks (
  owner_id   uuid not null references auth.users(id) on delete cascade,
  page_id    uuid not null references public.group_pages(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (owner_id, page_id)
);

-- Reports, for the moderator alone. Not even the reporter reads them back: `subject_id` is the page's owner.
create table public.group_listing_reports (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null references auth.users(id) on delete cascade,
  subject_id uuid references auth.users(id) on delete set null,
  page_id    uuid not null,
  listed     text not null,
  reason     text not null check (char_length(reason) between 1 and 100),
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index group_listing_reports_owner on public.group_listing_reports (owner_id, created_at);

-- One row for each search or look, kept a day, to limit how fast anyone can go through listings.
create table public.group_listing_lookups (
  id         bigserial primary key,
  owner_id   uuid not null references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index group_listing_lookups_owner on public.group_listing_lookups (owner_id, created_at);

alter table public.group_listings enable row level security;
alter table public.group_listing_blocks enable row level security;
alter table public.group_listing_reports enable row level security;
alter table public.group_listing_lookups enable row level security;
create policy group_listings_select on public.group_listings for select to authenticated using (owner_id = auth.uid());
create policy group_listing_blocks_select on public.group_listing_blocks for select to authenticated using (owner_id = auth.uid());
create policy group_listing_reports_select on public.group_listing_reports for select to authenticated using (false);
create policy group_listing_lookups_select on public.group_listing_lookups for select to authenticated using (false);
-- Every change goes through the functions below.
create policy group_listings_write on public.group_listings for insert to authenticated with check (false);
create policy group_listings_update on public.group_listings for update to authenticated using (false) with check (false);
create policy group_listings_delete on public.group_listings for delete to authenticated using (false);
create policy group_listing_blocks_write on public.group_listing_blocks for insert to authenticated with check (false);
create policy group_listing_reports_write on public.group_listing_reports for insert to authenticated with check (false);
create policy group_listing_lookups_write on public.group_listing_lookups for insert to authenticated with check (false);
revoke all on public.group_listings, public.group_listing_blocks, public.group_listing_reports, public.group_listing_lookups
  from public, anon, authenticated;
grant select on public.group_listings, public.group_listing_blocks to authenticated;

-- No article goes up, or back up, under a page that doesn't have Articles on.
create function private.group_article_on() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.group_page_id is not null and new.article_unpublished_at is null
     and exists (select 1 from public.group_pages g where g.id = new.group_page_id and not g.articles) then
    raise exception 'group page: not a publisher' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function private.group_article_on() from public, anon, authenticated;
create trigger social_posts_group_article_on before insert or update on public.social_posts
  for each row execute function private.group_article_on();

-- A page for a listing alone. It isn't findable until `group_listing_set`, so a phone can tell the group about it first.
create function public.group_listing_page(p_name text, p_binding text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare made uuid;
begin
  made := public.group_page_create(p_name, p_binding);
  update public.group_pages g set articles = false where g.id = made;
  return made;
end $$;

create function public.group_page_articles_on(p_page uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.own_group_page(p_page);
  update public.group_pages g set articles = true where g.id = p_page;
end $$;

-- Articles off for a group that stays public. `group_page_turn_off` still deletes the page and any listing with it, so
-- an app from before public groups, which then forgets the page, can't leave a listing nobody can reach.
create function public.group_page_articles_off(p_page uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.own_group_page(p_page);
  update public.social_posts s set article_unpublished_at = now()
    where s.group_page_id = p_page and s.article_unpublished_at is null;
  delete from public.group_page_publishers m where m.page_id = p_page;
  update public.group_pages g set articles = false where g.id = p_page;
  delete from public.group_pages g where g.id = p_page
    and not exists (select 1 from public.group_listings l where l.page_id = p_page);
end $$;

-- Deleting the group. As before, and the listing goes even when the page is still the owner before's.
create or replace function public.group_page_close(p_page uuid, p_binding text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare page public.group_pages;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  select * into page from public.group_pages g where g.id = p_page for update;
  if not found then return true; end if;
  if not private.may_publish_as(p_page, auth.uid()) then
    raise exception 'group page: not a publisher' using errcode = '42501';
  end if;
  if page.binding is distinct from p_binding then raise exception 'group page: moved' using errcode = '42501'; end if;
  delete from public.group_listings l where l.page_id = p_page;
  update public.social_posts s set article_unpublished_at = now()
    where s.group_page_id = p_page and s.article_unpublished_at is null;
  if exists (select 1 from public.social_posts s where s.group_page_id = p_page and s.article_unpublished_at is null) then
    return false;
  end if;
  if page.owner_id = auth.uid() then delete from public.group_pages g where g.id = p_page; end if;
  return true;
end $$;

-- Makes a group findable or brings its listing up to date, for the page's owner and the people who may publish.
-- `p_update_only` changes a listing that's there and never brings one back.
create function public.group_listing_set(p_page uuid, p_binding text, p_description text, p_count int,
  p_picture text default null, p_keep_picture boolean default true,
  p_link text default null, p_keep_link boolean default true, p_update_only boolean default false) returns void
language plpgsql security definer set search_path = '' as $$
declare page public.group_pages;
begin
  select * into page from public.group_pages g where g.id = p_page for update;
  if auth.uid() is null or not found or not private.may_publish_as(p_page, auth.uid()) then
    raise exception 'group page: not a publisher' using errcode = '42501';
  end if;
  if page.binding is distinct from p_binding then raise exception 'group page: moved' using errcode = '42501'; end if;
  if not p_update_only then
    insert into public.group_listings (page_id, owner_id) values (p_page, page.owner_id) on conflict do nothing;
  end if;
  update public.group_listings l set description = coalesce(p_description, ''), member_count = p_count, counted_at = now(),
    picture = case when p_keep_picture then l.picture else decode(p_picture, 'base64') end,
    invite_link = case when p_keep_link then l.invite_link else p_link end
  where l.page_id = p_page;
end $$;

-- Off: the listing is deleted, and a page that was only for it goes too. Safe to repeat.
create function public.group_listing_remove(p_page uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  perform 1 from public.group_pages g where g.id = p_page for update;
  if not found then return; end if;
  if not private.may_publish_as(p_page, auth.uid()) then
    raise exception 'group page: not a publisher' using errcode = '42501';
  end if;
  delete from public.group_listings l where l.page_id = p_page;
  delete from public.group_pages g where g.id = p_page and not g.articles;
end $$;

-- What the people who run a page see of it: whether Articles is on, and its listing.
create function public.group_listing_status(p_pages uuid[])
returns table (id uuid, articles boolean, listed boolean, description text, picture text, member_count int, invite_link text)
language sql stable security definer set search_path = '' as $$
  select g.id, g.articles, l.page_id is not null, l.description, encode(l.picture, 'base64'), l.member_count, l.invite_link
  from public.group_pages g left join public.group_listings l on l.page_id = g.id
  where auth.uid() is not null and g.id = any (p_pages[1:200])
    and (private.may_publish_as(g.id, auth.uid()) or g.next_owner_id = auth.uid())
$$;

-- Counts a search or a look: 20 a minute and 300 a day.
create function private.group_listing_lookup() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('group_listing_lookups:' || auth.uid()::text, 0));
  delete from public.group_listing_lookups u where u.owner_id = auth.uid() and u.created_at < now() - interval '1 day';
  if (select count(*) from public.group_listing_lookups u where u.owner_id = auth.uid()) >= 300
     or (select count(*) from public.group_listing_lookups u
         where u.owner_id = auth.uid() and u.created_at > now() - interval '1 minute') >= 20 then
    raise exception 'group page: too many' using errcode = '23514';
  end if;
  insert into public.group_listing_lookups (owner_id) values (auth.uid());
end $$;
revoke all on function private.group_listing_lookup() from public, anon, authenticated;

-- What anyone signed in sees of the listings they may see. A count not renewed for three days is left out.
create function private.group_listing_cards(p_pages uuid[])
returns table (id uuid, name text, description text, picture text, member_count int, invite_link text)
language sql stable security definer set search_path = '' as $$
  select g.id, g.name, l.description, encode(l.picture, 'base64'),
    case when l.counted_at > now() - interval '3 days' then l.member_count end, l.invite_link
  from public.group_listings l join public.group_pages g on g.id = l.page_id
  where l.page_id = any (p_pages) and not private.social_hidden(l.owner_id)
    and not exists (select 1 from public.group_listing_blocks b where b.owner_id = auth.uid() and b.page_id = l.page_id)
$$;
revoke all on function private.group_listing_cards(uuid[]) from public, anon, authenticated;

-- Listings whose name has these words in it: at least 3 letters, 10 at most, no paging.
create function public.group_listing_search(p_query text)
returns table (id uuid, name text, description text, picture text, member_count int, invite_link text)
language plpgsql security definer set search_path = '' as $$
declare wanted text := lower(btrim(coalesce(p_query, '')));
begin
  if char_length(wanted) < 3 or char_length(wanted) > 80 then return; end if;
  perform private.group_listing_lookup();
  return query select * from private.group_listing_cards(array(
    select g.id from public.group_listings l join public.group_pages g on g.id = l.page_id
    where strpos(lower(g.name), wanted) > 0 and not private.social_hidden(l.owner_id)
      and not exists (select 1 from public.group_listing_blocks b where b.owner_id = auth.uid() and b.page_id = g.id)
    order by (strpos(lower(g.name), wanted) = 1) desc, lower(g.name), g.id
    limit 10)) c order by lower(c.name), c.id;
end $$;

create function public.group_listing_block(p_page uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  if (select count(*) from public.group_listing_blocks b where b.owner_id = auth.uid()) >= 500 then
    raise exception 'group page: too many' using errcode = '23514';
  end if;
  insert into public.group_listing_blocks (owner_id, page_id)
    select auth.uid(), l.page_id from public.group_listings l where l.page_id = p_page on conflict do nothing;
end $$;

-- The groups the caller blocked, to undo it. Only ones still listed have a name to show.
create function public.group_listing_blocked() returns table (id uuid, name text)
language sql stable security definer set search_path = '' as $$
  select g.id, g.name from public.group_listing_blocks b
    join public.group_listings l on l.page_id = b.page_id join public.group_pages g on g.id = b.page_id
  where auth.uid() is not null and b.owner_id = auth.uid() and not private.social_hidden(l.owner_id)
  order by lower(g.name), g.id
$$;

create function public.group_listing_unblock(p_page uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  delete from public.group_listing_blocks b where b.owner_id = auth.uid() and b.page_id = p_page;
end $$;

create function public.group_listing_report(p_page uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('group_listing_reports:' || auth.uid()::text, 0));
  if (select count(*) from public.group_listing_reports r
      where r.owner_id = auth.uid() and r.created_at > now() - interval '1 day') >= 20 then
    raise exception 'group page: too many' using errcode = '23514';
  end if;
  insert into public.group_listing_reports (owner_id, subject_id, page_id, listed, reason)
    select auth.uid(), l.owner_id, l.page_id, g.name, p_reason
    from public.group_listings l join public.group_pages g on g.id = l.page_id where l.page_id = p_page;
end $$;

revoke all on function public.group_listing_page(text, text), public.group_page_articles_on(uuid), public.group_page_articles_off(uuid),
  public.group_listing_set(uuid, text, text, int, text, boolean, text, boolean, boolean), public.group_listing_remove(uuid),
  public.group_listing_status(uuid[]), public.group_listing_search(text), public.group_listing_block(uuid),
  public.group_listing_blocked(), public.group_listing_unblock(uuid),
  public.group_listing_report(uuid, text) from public, anon;
grant execute on function public.group_listing_page(text, text), public.group_page_articles_on(uuid), public.group_page_articles_off(uuid),
  public.group_listing_set(uuid, text, text, int, text, boolean, text, boolean, boolean), public.group_listing_remove(uuid),
  public.group_listing_status(uuid[]), public.group_listing_search(text), public.group_listing_block(uuid),
  public.group_listing_blocked(), public.group_listing_unblock(uuid),
  public.group_listing_report(uuid, text) to authenticated;

select gate.guard_tables();
notify pgrst, 'reload schema';
