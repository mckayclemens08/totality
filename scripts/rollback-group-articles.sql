-- Removes what 20261224000001_group_articles.sql added (docs/group-articles-design.md). Articles published as a group
-- stay up as their writers' own, without the group's name. To take them down instead, turn Articles off in each
-- group first. Put the website back before running this: a website that shows the group's name copes with it missing.
begin;

-- Public groups (20261231000001) sit on these pages, so they go first.
drop trigger if exists social_posts_group_article_on on public.social_posts;
drop function if exists private.group_article_on(), public.group_listing_page(text, text), public.group_page_articles_on(uuid), public.group_page_articles_off(uuid),
  public.group_listing_set(uuid, text, text, int, text, boolean, text, boolean, boolean), public.group_listing_remove(uuid),
  public.group_listing_status(uuid[]), public.group_listing_search(text), public.group_listing_block(uuid),
  public.group_listing_report(uuid, text), private.group_listing_lookup(), private.group_listing_cards(uuid[]);
drop table if exists public.group_listings, public.group_listing_blocks, public.group_listing_reports, public.group_listing_lookups;

drop trigger social_posts_group_article on public.social_posts;
drop function private.group_article_guard();
drop function public.group_page_create(text, text);
drop function public.group_page_rename(uuid, text);
drop function public.group_page_set_publisher(uuid, text, boolean);
drop function public.group_page_people(uuid);
drop function public.group_page_status(uuid[]);
drop function public.group_page_articles(uuid);
drop function public.group_page_take_down(uuid, uuid);
drop function public.group_page_turn_off(uuid);
drop function public.group_page_offer(uuid, text, text);
drop function public.group_page_accept(uuid, text);
drop function public.group_page_close(uuid, text);
drop function private.own_group_page(uuid);
drop function private.group_page_person(text);

-- What 20261201000001_articles.sql and 20261202000001_social_privacy_restore.sql had.
alter type public.social_post_row drop attribute group_name;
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

drop function public.public_article(text, uuid);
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
    and s.article_unpublished_at is null
    and not private.social_is_private(s.owner_id);
$$;
revoke all on function public.public_article(text, uuid) from public;
grant execute on function public.public_article(text, uuid) to anon, authenticated;

drop function public.article_mail();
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

drop function private.group_page_name(uuid);
drop function private.may_publish_as(uuid, uuid);
alter table public.social_posts drop constraint social_posts_group_article, drop column group_page_id;
drop table public.group_page_publishers;
drop table public.group_pages;
commit;

notify pgrst, 'reload schema';

-- One row, saying ok.
select case when to_regclass('public.group_pages') is null and not exists (
  select 1 from pg_attribute where attrelid = 'public.social_posts'::regclass and attname = 'group_page_id' and not attisdropped)
  then 'ok' else 'STOP: something is left' end as result;
