-- Older clients can continue to insert posts without a submission ID.
-- Renumbered from 20261202000001 (that version is main's social_privacy_restore). Written so it is
-- safe whether or not the Codex branch already applied it live.
alter table public.social_posts add column if not exists submission_id uuid;
do $$ begin
    if not exists (select 1 from pg_constraint where conname = 'social_posts_owner_submission_key') then
        alter table public.social_posts add constraint social_posts_owner_submission_key unique (owner_id, submission_id);
    end if;
end $$;
grant insert (submission_id) on public.social_posts to authenticated;

-- Runs under the caller's existing post policies, grants, validation, and rate limits.
create or replace function public.social_submit_post(
    p_submission_id uuid, p_title text, p_body text, p_tags text[], p_media jsonb
) returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
    caller uuid := auth.uid();
    post_id uuid;
begin
    if caller is null or p_submission_id is null then
        raise exception 'A signed-in author and submission ID are required' using errcode = '22023';
    end if;

    select id into post_id from public.social_posts
        where owner_id = caller and submission_id = p_submission_id;
    if post_id is not null then
        return post_id;
    end if;

    insert into public.social_posts (submission_id, title, body, tags, media)
        values (p_submission_id, p_title, p_body, p_tags, p_media)
        on conflict on constraint social_posts_owner_submission_key do nothing
        returning id into post_id;

    if post_id is null then
        select id into strict post_id from public.social_posts
            where owner_id = caller and submission_id = p_submission_id;
    end if;
    return post_id;
end;
$$;

revoke all on function public.social_submit_post(uuid, text, text, text[], jsonb) from public, anon;
grant execute on function public.social_submit_post(uuid, text, text, text[], jsonb) to authenticated;
