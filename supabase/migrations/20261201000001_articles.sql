alter table public.social_posts
  add column article_subtitle text,
  add column article_unpublished_at timestamptz,
  drop constraint social_posts_title_check,
  drop constraint social_posts_body_check,
  add constraint social_posts_text_size check (
    (article_subtitle is null and (title is null or char_length(title) between 1 and 120)
      and char_length(body) <= 5000 and article_unpublished_at is null)
    or
    (article_subtitle is not null and title is not null and char_length(title) between 1 and 150
      and char_length(article_subtitle) <= 280 and octet_length(body) between 1 and 160000)
  );

grant insert (article_subtitle) on public.social_posts to authenticated;
grant update (article_subtitle) on public.social_posts to authenticated;
alter policy social_posts_select on public.social_posts
  using (article_unpublished_at is null and not private.social_hidden(owner_id));

create function public.social_unpublish_article(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  update public.social_posts set article_unpublished_at = now()
  where id = p_id and owner_id = auth.uid() and article_subtitle is not null and article_unpublished_at is null;
$$;
revoke all on function public.social_unpublish_article(uuid) from public, anon;
grant execute on function public.social_unpublish_article(uuid) to authenticated;

create or replace function private.social_post_edited() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  if new.title is distinct from old.title or new.body is distinct from old.body
     or new.tags is distinct from old.tags or new.media is distinct from old.media
     or new.article_subtitle is distinct from old.article_subtitle then
    new.edited_at := now();
  end if;
  return new;
end
$$;

alter type public.social_post_row add attribute article_subtitle text;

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
    s.media, s.article_subtitle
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
         row.created_at, row.edited_at, row.likes, row.comments, row.liked, picked.why, row.saved, row.media, row.article_subtitle
  from picked, lateral private.social_rows(array[picked.id]) row
  order by picked.score desc, picked.created_at desc, picked.id;
$$;

-- Website reads a single published article by its handle and stable ID.
create function public.public_article(p_handle text, p_id uuid)
returns table(title text, subtitle text, body text, handle text, author text, tags text[],
              published_at timestamptz, edited_at timestamptz, cover_path text)
language sql stable security definer set search_path = '' as $$
  select s.title, s.article_subtitle, s.body, p.handle::text, p.display_name, s.tags,
    s.created_at, s.edited_at,
    case when s.media -> 0 ->> 'kind' = 'photo' then s.media -> 0 ->> 'path' end
  from public.social_posts s
  join public.profiles p on p.id = s.owner_id
  where s.id = p_id and lower(p.handle::text) = lower(p_handle)
    and s.visibility = 'public' and s.article_subtitle is not null
    and s.article_unpublished_at is null;
$$;
revoke all on function public.public_article(text, uuid) from public;
grant execute on function public.public_article(text, uuid) to anon, authenticated;

create table public.article_subscriptions (
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  subscribed_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (owner_id, author_id),
  check (owner_id <> author_id)
);
create index article_subscriptions_author on public.article_subscriptions(author_id);
alter table public.article_subscriptions enable row level security;
create policy article_subscriptions_read on public.article_subscriptions for select to authenticated
  using (owner_id = auth.uid());
create policy article_subscriptions_remove on public.article_subscriptions for delete to authenticated
  using (owner_id = auth.uid());
revoke all on public.article_subscriptions from anon, authenticated;
grant select, delete on public.article_subscriptions to authenticated;

create function public.article_subscription(p_handle text, p_subscribe boolean default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  caller uuid := auth.uid();
  author uuid;
begin
  if caller is null then return false; end if;
  select id into author from public.profiles
    where lower(handle::text) = lower(p_handle) and id <> caller;
  if author is null then return false; end if;
  if p_subscribe is false then
    delete from public.article_subscriptions where owner_id = caller and author_id = author;
    return false;
  elsif private.social_hidden(author) then
    return false;
  elsif p_subscribe is true then
    insert into public.article_subscriptions(owner_id, author_id)
      values (caller, author) on conflict do nothing;
  end if;
  return exists (select from public.article_subscriptions where owner_id = caller and author_id = author);
end;
$$;
revoke all on function public.article_subscription(text, boolean) from public, anon;
grant execute on function public.article_subscription(text, boolean) to authenticated;

-- Mail resolves current published content so edits don't send new copies and unpublish removes access.
create function public.article_mail()
returns table(id uuid, handle text, title text, subtitle text, excerpt text, published_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select p.id, author.handle::text, p.title, p.article_subtitle, left(p.body, 240), p.created_at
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
