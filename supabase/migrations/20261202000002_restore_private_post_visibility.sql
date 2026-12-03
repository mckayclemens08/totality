-- Public articles retain their explicit audience. Ordinary posts retain their account's follower rules.
alter policy social_posts_select on public.social_posts
  using (
    article_unpublished_at is null
    and case
      when article_subtitle is not null then not private.social_hidden(owner_id)
      else private.social_can_see(owner_id)
    end
  );
