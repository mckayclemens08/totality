-- Restores the private-account rule that 20261201000001_articles dropped (audit, 2026-12-02).
-- That migration replaced `private.social_can_see(owner_id)` with a blocks-only check, so any
-- signed-in person could read a private account's posts. Unpublished articles stay visible to
-- their author only.
alter policy social_posts_select on public.social_posts
  using (private.social_can_see(owner_id)
         and (article_unpublished_at is null or owner_id = auth.uid()));

-- The website's public article page only serves articles from public accounts.
create or replace function public.public_article(p_handle text, p_id uuid)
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

-- Subscribing to a private account's articles needs the same access as reading its posts.
create or replace function public.article_subscription(p_handle text, p_subscribe boolean default null)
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
  elsif not private.social_can_see(author) then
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
