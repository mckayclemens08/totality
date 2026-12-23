-- One block covers a person everywhere. Blocking also ends the friendship both ways, in the same step, so a
-- later unblock never brings it back. And someone can be blocked by username even when they blocked you
-- first, which hides their profile from you.

create or replace function public.block_contact(p_peer uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  insert into public.contacts (owner_id, peer_id, state, can_see_private_posts)
  values (v_me, p_peer, 'blocked', false)
  on conflict (owner_id, peer_id) do update
    set state = 'blocked', can_see_private_posts = false;
  -- The other side loses access too, and is not told why.
  update public.contacts set can_see_private_posts = false
  where owner_id = p_peer and peer_id = v_me;
  delete from public.content_shares
  where (owner_id = v_me and grantee_id = p_peer) or (owner_id = p_peer and grantee_id = v_me);
  delete from public.social_follows
  where (owner_id = v_me and followee_id = p_peer) or (owner_id = p_peer and followee_id = v_me);
  perform public.write_audit('contact.block', jsonb_build_object('peer', p_peer));
end $$;

-- Says nothing about whether the username exists or has blocked you.
create function public.social_set_blocked(p_handle text, p_blocked boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_me uuid := auth.uid();
  v_them uuid;
begin
  if v_me is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  select id into v_them from public.profiles where handle = p_handle::extensions.citext;
  if v_them is null or v_them = v_me then return; end if;
  if not p_blocked then
    delete from public.contacts where owner_id = v_me and peer_id = v_them and state = 'blocked';
  elsif not exists (select 1 from public.contacts where owner_id = v_me and peer_id = v_them and state = 'blocked') then
    perform public.block_contact(v_them);
  end if;
end $$;
revoke all on function public.social_set_blocked(text, boolean) from public, anon;
grant execute on function public.social_set_blocked(text, boolean) to authenticated;
