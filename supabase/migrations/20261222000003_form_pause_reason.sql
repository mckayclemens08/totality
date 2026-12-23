alter table public.public_forms
  add column paused_for_questions boolean not null default false;
grant insert (paused_for_questions), update (paused_for_questions) on public.public_forms to authenticated;

drop function public.public_form_for_form(uuid);
create function public.public_form_for_form(p_form uuid)
returns table(slug text, accepting boolean, mine boolean, waiting bigint, paused_for_questions boolean)
language sql stable security definer set search_path = '' as $$
  select f.slug, f.accepting, f.owner_id = auth.uid(),
    case when f.owner_id = auth.uid()
         then (select count(*) from public.public_form_responses r where r.form_id = f.form_id) end, f.paused_for_questions
  from public.public_forms f where f.form_id = p_form;
$$;

revoke all on function public.public_form_for_form(uuid) from public, anon;
grant execute on function public.public_form_for_form(uuid) to authenticated;
