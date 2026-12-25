-- Articles from a group (docs/group-articles-design.md). A group's roles are in its encrypted rooms, which the server
-- can't read, so turning Articles on registers a page here: the group's name, its owner and who may publish. None
-- of that is encrypted, and the screen says so. The page's ID is made here and isn't the room's ID.
--
-- Anyone can learn a page's ID, so any group could claim one. `binding` says which group a page belongs to without
-- saying it to the server: it's a keyed hash of the group's room, and the key is only in that room, encrypted. Only
-- the page's owner sets it, and phones do nothing with a page whose binding doesn't fit the group naming it.

create table public.group_pages (
  id            uuid primary key default gen_random_uuid(),
  owner_id      uuid not null default auth.uid() references auth.users(id) on delete cascade,
  visibility    public.visibility_t not null default 'public' check (visibility = 'public'),
  name          text not null check (char_length(name) between 1 and 80 and name = btrim(name) and name !~ '[[:cntrl:]]'),
  binding       text not null check (binding ~ '^[0-9a-f]{64}$'),
  -- After the group was handed over: the only account that may take the page, because its owner said so, and the
  -- binding it then gets, to the new owner's room.
  next_owner_id uuid references auth.users(id) on delete set null,
  next_binding  text check (next_binding ~ '^[0-9a-f]{64}$'),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, owner_id)
);
create index group_pages_owner on public.group_pages (owner_id);
create index group_pages_next_owner on public.group_pages (next_owner_id);
create trigger touch_group_pages before update on public.group_pages
  for each row execute function public.touch_updated_at();

-- Who may publish besides the page's owner. `owner_id` follows the page's.
create table public.group_page_publishers (
  page_id      uuid not null,
  publisher_id uuid not null references auth.users(id) on delete cascade,
  owner_id     uuid not null,
  visibility   public.visibility_t not null default 'private' check (visibility = 'private'),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (page_id, publisher_id),
  foreign key (page_id, owner_id) references public.group_pages (id, owner_id) on update cascade on delete cascade
);
create index group_page_publishers_person on public.group_page_publishers (publisher_id);
create trigger touch_group_page_publishers before update on public.group_page_publishers
  for each row execute function public.touch_updated_at();

alter table public.group_pages enable row level security;
alter table public.group_page_publishers enable row level security;
create policy group_pages_select on public.group_pages for select to authenticated using (owner_id = auth.uid());
create policy group_page_publishers_select on public.group_page_publishers for select to authenticated
  using (owner_id = auth.uid() or publisher_id = auth.uid());
-- Every change goes through the functions below, which check who is asking.
create policy group_pages_insert on public.group_pages for insert to authenticated with check (false);
create policy group_pages_update on public.group_pages for update to authenticated using (false) with check (false);
create policy group_pages_delete on public.group_pages for delete to authenticated using (false);
create policy group_page_publishers_insert on public.group_page_publishers for insert to authenticated with check (false);
create policy group_page_publishers_update on public.group_page_publishers for update to authenticated using (false) with check (false);
create policy group_page_publishers_delete on public.group_page_publishers for delete to authenticated using (false);
revoke all on public.group_pages, public.group_page_publishers from public, anon, authenticated;
grant select on public.group_pages, public.group_page_publishers to authenticated;

-- An article may carry a page. If the page goes with its owner's account, the article stays, as its writer's own.
alter table public.social_posts
  add column group_page_id uuid references public.group_pages(id) on delete set null,
  add constraint social_posts_group_article check (group_page_id is null or article_subtitle is not null);
create index social_posts_group_page on public.social_posts (group_page_id) where group_page_id is not null;
-- Set once, when it's published. Nobody is granted changing it.
grant insert (group_page_id) on public.social_posts to authenticated;

create function private.may_publish_as(p_page uuid, p_person uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.group_pages g where g.id = p_page and g.owner_id = p_person)
      or exists (select 1 from public.group_page_publishers m where m.page_id = p_page and m.publisher_id = p_person)
$$;
revoke all on function private.may_publish_as(uuid, uuid) from public, anon, authenticated;

-- The name in a byline. Anyone who can read the article sees it.
create function private.group_page_name(p_page uuid) returns text
language sql stable security definer set search_path = '' as $$
  select g.name from public.group_pages g where g.id = p_page
$$;
revoke all on function private.group_page_name(uuid) from public, anon;
grant execute on function private.group_page_name(uuid) to authenticated;

-- Runs for every article put up or changed, however the request was made. The page's row is locked first, so
-- someone being taken off the list, or the page being turned off, comes wholly before or wholly after.
create function private.group_article_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    if new.group_page_id is distinct from old.group_page_id then
      -- Only the page going away takes it off an article.
      if new.group_page_id is null and not exists (select 1 from public.group_pages g where g.id = old.group_page_id) then
        return new;
      end if;
      raise exception 'group page: fixed once published' using errcode = '42501';
    end if;
    -- Taking an article down changes none of what readers see, and is allowed elsewhere.
    if new.group_page_id is null
       or (new.title, new.body, new.tags, new.media, new.article_subtitle, new.owner_id)
          is not distinct from (old.title, old.body, old.tags, old.media, old.article_subtitle, old.owner_id) then
      return new;
    end if;
  elsif new.group_page_id is null then
    return new;
  end if;
  perform 1 from public.group_pages g where g.id = new.group_page_id for share;
  if auth.uid() is null or new.owner_id is distinct from auth.uid()
     or not private.may_publish_as(new.group_page_id, auth.uid()) then
    raise exception 'group page: not a publisher' using errcode = '42501';
  end if;
  -- "Anyone can read it" has to be true, and a private account's articles reach only its followers.
  if tg_op = 'INSERT' and private.social_is_private(new.owner_id) then
    raise exception 'group page: private account' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function private.group_article_guard() from public, anon, authenticated;
create trigger social_posts_group_article before insert or update on public.social_posts
  for each row execute function private.group_article_guard();

-- The caller's own page, locked, or an error that doesn't say whether there is one.
create function private.own_group_page(p_page uuid) returns public.group_pages
language plpgsql security definer set search_path = '' as $$
declare page public.group_pages;
begin
  select * into page from public.group_pages g where g.id = p_page and g.owner_id = auth.uid() for update;
  if not found then raise exception 'group page: not the owner' using errcode = '42501'; end if;
  return page;
end $$;

-- Someone the caller can name. The same error for nobody and for someone on either side of a block.
create function private.group_page_person(p_handle text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare person uuid;
begin
  select p.id into person from public.profiles p where p.handle = p_handle::extensions.citext;
  if person is null or private.social_hidden(person) then
    raise exception 'group page: no such person' using errcode = 'P0002';
  end if;
  return person;
end $$;
revoke all on function private.own_group_page(uuid), private.group_page_person(text) from public, anon, authenticated;

create function public.group_page_create(p_name text, p_binding text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare made uuid;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  -- One at a time for an account, so two at once can't both pass the count.
  perform pg_advisory_xact_lock(hashtextextended('group_pages:' || auth.uid()::text, 0));
  if (select count(*) from public.group_pages g where g.owner_id = auth.uid()) >= 20 then
    raise exception 'group page: too many' using errcode = '23514';
  end if;
  insert into public.group_pages (owner_id, name, binding) values (auth.uid(), btrim(p_name), p_binding) returning id into made;
  return made;
end $$;

create function public.group_page_rename(p_page uuid, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.own_group_page(p_page);
  update public.group_pages g set name = btrim(p_name) where g.id = p_page and g.name <> btrim(p_name);
end $$;

-- Puts someone on the list or takes them off. Taking off works whoever they are now, so a block can't keep them on.
create function public.group_page_set_publisher(p_page uuid, p_handle text, p_may boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare person uuid;
begin
  perform private.own_group_page(p_page);
  if p_may is not true then
    delete from public.group_page_publishers m using public.profiles p
      where m.page_id = p_page and p.id = m.publisher_id and p.handle = p_handle::extensions.citext;
    return;
  end if;
  person := private.group_page_person(p_handle);
  if person = auth.uid() then return; end if;
  if (select count(*) from public.group_page_publishers m where m.page_id = p_page and m.publisher_id <> person) >= 20 then
    raise exception 'group page: too many' using errcode = '23514';
  end if;
  insert into public.group_page_publishers (page_id, publisher_id, owner_id) values (p_page, person, auth.uid())
    on conflict do nothing;
end $$;

-- Who is on the list, for the page's owner alone.
create function public.group_page_people(p_page uuid) returns table (handle text)
language sql stable security definer set search_path = '' as $$
  select p.handle::text from public.group_page_publishers m join public.profiles p on p.id = m.publisher_id
  where m.page_id = p_page and m.owner_id = auth.uid() order by m.created_at, p.handle
$$;

-- What the caller may do on pages whose IDs their phone knows. Never who else may. The binding tells nothing without
-- the key from the group's room. The next one is for the owner and the person named.
create function public.group_page_status(p_pages uuid[])
returns table (id uuid, name text, is_owner boolean, may_publish boolean, next_owner text, offered_to_me boolean,
  binding text, offered_binding text)
language sql stable security definer set search_path = '' as $$
  select g.id, g.name, g.owner_id = auth.uid(), private.may_publish_as(g.id, auth.uid()),
    case when g.owner_id = auth.uid() then (select p.handle::text from public.profiles p where p.id = g.next_owner_id) end,
    coalesce(g.next_owner_id = auth.uid(), false), g.binding,
    case when g.next_owner_id is not null and auth.uid() in (g.owner_id, g.next_owner_id) then g.next_binding end
  from public.group_pages g
  where auth.uid() is not null and g.id = any (p_pages[1:200])
$$;

-- What's up under a page, as far as the caller could read it anyway. People who may take articles down also get the ID
-- of each one they can't read, such as a private or blocking writer's, and nothing else about it, not even its order.
create function public.group_page_articles(p_page uuid)
returns table (id uuid, title text, handle text, published_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select s.id, case when seen.ok then s.title end, case when seen.ok then p.handle::text end,
    case when seen.ok then s.created_at end
  from public.social_posts s join public.profiles p on p.id = s.owner_id
  cross join lateral (select private.social_can_see(s.owner_id) as ok) seen
  where auth.uid() is not null and s.group_page_id = p_page and s.article_unpublished_at is null
    and (seen.ok or private.may_publish_as(p_page, auth.uid()))
  order by seen.ok desc, case when seen.ok then s.created_at end desc, s.id
  limit 500
$$;

create function public.group_page_take_down(p_page uuid, p_article uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.group_pages g where g.id = p_page for share;
  if auth.uid() is null or not private.may_publish_as(p_page, auth.uid()) then
    raise exception 'group page: not a publisher' using errcode = '42501';
  end if;
  update public.social_posts s set article_unpublished_at = now()
    where s.id = p_article and s.group_page_id = p_page and s.article_unpublished_at is null;
end $$;

-- Turns Articles off: every article under the page comes down, then the page and its list are forgotten.
create function public.group_page_turn_off(p_page uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  -- Already off, so repeating it is fine.
  if auth.uid() is not null and not exists (select 1 from public.group_pages g where g.id = p_page) then return; end if;
  perform private.own_group_page(p_page);
  update public.social_posts s set article_unpublished_at = now()
    where s.group_page_id = p_page and s.article_unpublished_at is null;
  delete from public.group_pages g where g.id = p_page;
end $$;

-- Before a group is deleted: takes down everything under its page, and says true only when nothing is left. The owner's
-- page goes too. Whether the caller may, and which group the page is for (as their phone checked it), are settled
-- under the same lock as the articles, so nothing can change in between. True for a page that's already gone.
create function public.group_page_close(p_page uuid, p_binding text) returns boolean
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
  update public.social_posts s set article_unpublished_at = now()
    where s.group_page_id = p_page and s.article_unpublished_at is null;
  if exists (select 1 from public.social_posts s where s.group_page_id = p_page and s.article_unpublished_at is null) then
    return false;
  end if;
  if page.owner_id = auth.uid() then delete from public.group_pages g where g.id = p_page; end if;
  return true;
end $$;

-- Handing over, in two halves so the page always has an owner: the owner names who may take it and the group's new
-- room as a binding (or nobody, with null), and it stays theirs until that person does. Whoever is named can take it at
-- once, so a phone calls this only when the group's handover is finished and can't be called off any more.
create function public.group_page_offer(p_page uuid, p_handle text, p_binding text) returns void
language plpgsql security definer set search_path = '' as $$
declare person uuid;
begin
  perform private.own_group_page(p_page);
  if p_handle is not null then
    person := private.group_page_person(p_handle);
    if person = auth.uid() then raise exception 'group page: no such person' using errcode = 'P0002'; end if;
    if p_binding is null then raise exception 'group page: no binding' using errcode = '22004'; end if;
  end if;
  update public.group_pages g set next_owner_id = person, next_binding = case when person is not null then p_binding end
    where g.id = p_page;
end $$;

-- The person before keeps publishing until the new owner's list says otherwise. `p_binding` is the offer the phone
-- checked against its own group: one that changed since is refused. Safe to repeat.
create function public.group_page_accept(p_page uuid, p_binding text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  page public.group_pages;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = '42501'; end if;
  -- The same lock and limit as making one.
  perform pg_advisory_xact_lock(hashtextextended('group_pages:' || auth.uid()::text, 0));
  select * into page from public.group_pages g where g.id = p_page for update;
  if page.owner_id = auth.uid() and page.binding = p_binding then return; end if;
  if page.next_owner_id is distinct from auth.uid() or page.next_binding is null or page.next_binding is distinct from p_binding then
    raise exception 'group page: not offered' using errcode = '42501';
  end if;
  if (select count(*) from public.group_pages g where g.owner_id = auth.uid()) >= 20 then
    raise exception 'group page: too many' using errcode = '23514';
  end if;
  delete from public.group_page_publishers m where m.page_id = p_page and m.publisher_id = auth.uid();
  update public.group_pages g set owner_id = auth.uid(), binding = page.next_binding,
    next_owner_id = null, next_binding = null where g.id = p_page;
  if (select count(*) from public.group_page_publishers m where m.page_id = p_page) < 20 then
    insert into public.group_page_publishers (page_id, publisher_id, owner_id) values (p_page, page.owner_id, auth.uid())
      on conflict do nothing;
  end if;
end $$;

revoke all on function public.group_page_create(text, text), public.group_page_rename(uuid, text),
  public.group_page_set_publisher(uuid, text, boolean), public.group_page_people(uuid), public.group_page_status(uuid[]),
  public.group_page_articles(uuid), public.group_page_take_down(uuid, uuid), public.group_page_turn_off(uuid),
  public.group_page_offer(uuid, text, text), public.group_page_accept(uuid, text), public.group_page_close(uuid, text) from public, anon;
grant execute on function public.group_page_create(text, text), public.group_page_rename(uuid, text),
  public.group_page_set_publisher(uuid, text, boolean), public.group_page_people(uuid), public.group_page_status(uuid[]),
  public.group_page_articles(uuid), public.group_page_take_down(uuid, uuid), public.group_page_turn_off(uuid),
  public.group_page_offer(uuid, text, text), public.group_page_accept(uuid, text), public.group_page_close(uuid, text) to authenticated;

-- The byline, wherever an article is read. The name comes from the page, so renaming reaches every article. Added
-- last, so apps that don't know it read what they always did.
alter type public.social_post_row add attribute group_name text;

create or replace function private.social_rows(p_posts uuid[]) returns setof public.social_post_row
language sql stable security invoker set search_path = '' as $$
  select s.id, s.owner_id, p.handle::text, p.display_name, p.avatar_key,
    s.title, s.body, s.tags, s.created_at, s.edited_at,
    case when s.owner_id <> auth.uid()
              and coalesce((select hide_like_counts from public.social_settings x where x.owner_id = s.owner_id), false)
         then null
         else (select count(*) from public.social_likes l where l.post_id = s.id) end,
    (select count(*) from public.social_comments c where c.post_id = s.id),
    exists (select 1 from public.social_likes l where l.post_id = s.id and l.owner_id = auth.uid()),
    ''::text,
    exists (select 1 from public.social_saves v where v.post_id = s.id and v.owner_id = auth.uid()),
    s.media, s.article_subtitle, private.group_page_name(s.group_page_id)
  from public.social_posts s
  join public.profiles p on p.id = s.owner_id
  where s.id = any (p_posts) and s.article_unpublished_at is null;
$$;

create or replace function public.social_for_you(p_limit int default 30, p_tag text default null)
returns setof public.social_post_row
language sql stable security invoker set search_path = '' as $$
  with me as (select auth.uid() as id),
  my_follows as (select f.followee_id as id from public.social_follows f, me where f.owner_id = me.id and f.approved),
  near as (
    select f.followee_id as id, min(p.handle::text) as via
    from public.social_follows f join public.profiles p on p.id = f.owner_id
    where f.owner_id in (select id from my_follows) and f.approved
    group by f.followee_id
  ),
  liked_tags as (
    select t as tag, count(*) as n
    from (select s.tags from public.social_likes l join public.social_posts s on s.id = l.post_id, me
          where l.owner_id = me.id order by l.created_at desc limit 200) recent, unnest(recent.tags) t
    group by t
  ),
  disliked_tags as (
    select distinct t as tag
    from public.social_seen n join public.social_posts s on s.id = n.post_id, me, unnest(s.tags) t
    where n.owner_id = me.id and n.not_interested
  ),
  candidates as (
    select s.id, s.owner_id, s.tags, s.created_at,
      (select count(*) from public.social_likes l where l.post_id = s.id) as likes,
      (select count(*) from public.social_comments c where c.post_id = s.id) as comments
    from public.social_posts s, me
    where s.owner_id <> me.id
      and s.article_unpublished_at is null
      and s.created_at > now() - interval '30 days'
      and (p_tag is null or p_tag = any (s.tags))
      and not exists (select 1 from public.social_seen n where n.owner_id = me.id and n.post_id = s.id)
      and not exists (select 1 from public.social_mutes m where m.owner_id = me.id and m.muted_id = s.owner_id)
  ),
  scored as (
    select c.*,
      (select lt.tag from liked_tags lt where lt.tag = any (c.tags) order by lt.n desc, lt.tag limit 1) as top_tag,
      (select coalesce(sum(lt.n), 0) from liked_tags lt where lt.tag = any (c.tags)) as affinity,
      exists (select 1 from disliked_tags d where d.tag = any (c.tags)) as disliked,
      n.via,
      ln(1 + c.likes + 2 * c.comments) as engagement,
      extract(epoch from now() - c.created_at) / 3600.0 as age_hours
    from candidates c left join near n on n.id = c.owner_id
  ),
  ranked as (
    select s.*,
      (1 + s.engagement)
        * (case when s.via is not null then 1.5 else 1 end)
        * (1 + 0.3 * ln(1 + s.affinity))
        * (case when s.disliked then 0.2 else 1 end)
        / power(s.age_hours + 2, 1.3) as score
    from scored s
  ),
  picked as (
    select r.*,
      case
        when r.top_tag is not null then 'You liked posts tagged #' || r.top_tag || '.'
        when r.via is not null then 'People you follow follow them, like @' || r.via || '.'
        when r.likes + r.comments >= 10 then 'Lots of people liked this.'
        else 'New on Totality.'
      end as why
    from ranked r
    order by r.score desc, r.created_at desc, r.id
    limit least(greatest(p_limit, 1), 60)
  )
  select row.id, row.author_id, row.handle, row.display_name, row.avatar_key, row.title, row.body, row.tags,
         row.created_at, row.edited_at, row.likes, row.comments, row.liked, picked.why, row.saved, row.media, row.article_subtitle,
         row.group_name
  from picked, lateral private.social_rows(array[picked.id]) row
  order by picked.score desc, picked.created_at desc, picked.id;
$$;

drop function public.public_article(text, uuid);
create function public.public_article(p_handle text, p_id uuid)
returns table(title text, subtitle text, body text, handle text, author text, tags text[],
              published_at timestamptz, edited_at timestamptz, cover_path text, group_name text)
language sql stable security definer set search_path = '' as $$
  select s.title, s.article_subtitle, s.body, p.handle::text, p.display_name, s.tags,
    s.created_at, s.edited_at,
    case when s.media -> 0 ->> 'kind' = 'photo' then s.media -> 0 ->> 'path' end,
    private.group_page_name(s.group_page_id)
  from public.social_posts s
  join public.profiles p on p.id = s.owner_id
  where s.id = p_id and lower(p.handle::text) = lower(p_handle)
    and s.visibility = 'public' and s.article_subtitle is not null
    and s.article_unpublished_at is null
    and not private.social_is_private(s.owner_id);
$$;
revoke all on function public.public_article(text, uuid) from public;
grant execute on function public.public_article(text, uuid) to anon, authenticated;

drop function public.article_mail();
create function public.article_mail()
returns table(id uuid, handle text, title text, subtitle text, excerpt text, published_at timestamptz, group_name text)
language sql stable security invoker set search_path = '' as $$
  select p.id, author.handle::text, p.title, p.article_subtitle, left(p.body, 240), p.created_at,
    private.group_page_name(p.group_page_id)
  from public.article_subscriptions s
  join public.social_posts p on p.owner_id = s.author_id and p.created_at >= s.subscribed_at
  join public.profiles author on author.id = p.owner_id
  where s.owner_id = auth.uid() and p.article_subtitle is not null
    and p.article_unpublished_at is null
    and not exists (select from public.social_mutes m where m.owner_id = auth.uid() and m.muted_id = p.owner_id)
  order by p.created_at desc
  limit 100;
$$;
revoke all on function public.article_mail() from public, anon;
grant execute on function public.article_mail() to authenticated;

select gate.guard_tables();
notify pgrst, 'reload schema';
