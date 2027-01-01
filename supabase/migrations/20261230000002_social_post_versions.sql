-- Editing a post's words (GAP-58). Each edit keeps the words it replaced. Additive: the app offers Edit for a
-- public post only once this table answers. Only public posts live on the server, so only their words are here;
-- Friends and Close-friends edits stay in their encrypted rooms.
create table public.social_post_versions (
  id          uuid primary key default gen_random_uuid(),
  owner_id    uuid not null references auth.users(id) on delete cascade,
  post_id     uuid not null references public.social_posts(id) on delete cascade,
  visibility  public.visibility_t not null default 'public' check (visibility = 'public'),
  title       text,
  body        text not null,
  -- When these words were written.
  created_at  timestamptz not null,
  updated_at  timestamptz not null default now()
);
create index social_post_versions_post on public.social_post_versions (post_id, created_at desc);

alter table public.social_post_versions enable row level security;
-- The subquery runs as the caller, so earlier words reach only the people who can see the post now.
create policy social_post_versions_select on public.social_post_versions for select to authenticated
  using (exists (select 1 from public.social_posts p where p.id = post_id));
-- Only the trigger below writes a version. The author may remove one; nobody may change one.
create policy social_post_versions_delete on public.social_post_versions for delete to authenticated
  using (owner_id = auth.uid());
revoke all on public.social_post_versions from public, anon, authenticated;
grant select, delete on public.social_post_versions to authenticated;

create function private.social_post_keep_version() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.article_subtitle is null and (new.title is distinct from old.title or new.body is distinct from old.body) then
    insert into public.social_post_versions (owner_id, post_id, title, body, created_at)
    values (old.owner_id, old.id, old.title, old.body, coalesce(old.edited_at, old.created_at));
  end if;
  return null;
end $$;
revoke all on function private.social_post_keep_version() from public, anon, authenticated;
create trigger social_post_keep_version after update on public.social_posts
  for each row execute function private.social_post_keep_version();

select gate.guard_tables();
