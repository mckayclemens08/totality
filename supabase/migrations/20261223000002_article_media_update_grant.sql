-- Saving changes to a published article sends its pictures along, so without this grant every edit is refused.
-- The checks on `media` and the owner's update policy still apply: only your own post, only your own files.
grant update (media) on public.social_posts to authenticated;
