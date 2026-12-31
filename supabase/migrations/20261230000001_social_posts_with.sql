-- One request to check many posts, such as a saved feed coming back online. Additive: the app falls back to
-- social_post when this is missing. No table, so the existing row policies decide what comes back.
create function public.social_posts_with(p_ids uuid[])
returns setof public.social_post_row
language sql stable security invoker set search_path = '' as $$
  select * from private.social_rows(p_ids[1:200]);
$$;

revoke all on function public.social_posts_with(uuid[]) from public, anon;
grant execute on function public.social_posts_with(uuid[]) to authenticated;
