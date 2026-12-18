-- Publishing docs and public form links (docs/publishing-spec.md; owner 2026-12-17: "Deploy, allow").
-- The first signed-out access in Totality. It goes only through the three security definer functions
-- below, each returning published fields alone; scripts/check-schema-invariants.sql allows exactly these.
-- Published pages and form questions are public copies the person chose to make, so their text is
-- readable here; answers sent through a public link are readable only by the form's publisher, whose
-- phone moves them into the encrypted database and deletes them.

-- A published copy of a group doc. Keyed by the doc's own random docID, which only its members know.
create table public.published_pages (
  id           uuid primary key default gen_random_uuid(),
  owner_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  visibility   public.visibility_t not null default 'public' check (visibility = 'public'),
  doc_id       uuid not null unique,
  slug         text not null unique
               check (char_length(slug) <= 121 and slug ~ '^[a-z0-9]+(-[a-z0-9]+)*/[a-z0-9]+(-[a-z0-9]+)*$'),
  title        text not null check (char_length(title) between 1 and 300),
  group_name   text not null check (char_length(group_name) between 1 and 80),
  body         text not null check (octet_length(body) between 1 and 200000),
  published_at timestamptz not null default now(),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create trigger touch_published_pages before update on public.published_pages
  for each row execute function public.touch_updated_at();
alter table public.published_pages enable row level security;
create policy published_pages_select on public.published_pages for select to authenticated using (owner_id = auth.uid());
create policy published_pages_insert on public.published_pages for insert to authenticated with check (owner_id = auth.uid());
create policy published_pages_update on public.published_pages for update to authenticated
  using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create policy published_pages_delete on public.published_pages for delete to authenticated using (owner_id = auth.uid());
revoke all on public.published_pages from public, anon, authenticated;
grant select, insert (doc_id, slug, title, group_name, body), update (title, group_name, body), delete
  on public.published_pages to authenticated;

-- Each question: a uuid id, a name of 1–200 characters, a known kind, a boolean required and up to 50 short options.
create function private.valid_public_questions(q jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select jsonb_typeof(q) = 'array' and jsonb_array_length(q) between 1 and 40
    and octet_length(q::text) <= 20000
    and not exists (
      select 1 from jsonb_array_elements(q) x
      where jsonb_typeof(x) <> 'object'
         or jsonb_typeof(x -> 'id') is distinct from 'string'
         or (x ->> 'id') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
         or jsonb_typeof(x -> 'name') is distinct from 'string' or char_length(x ->> 'name') not between 1 and 200
         or (x ->> 'kind') is null or (x ->> 'kind') not in ('text', 'number', 'select', 'date', 'person', 'link', 'checkbox')
         or jsonb_typeof(x -> 'required') is distinct from 'boolean'
         or jsonb_typeof(x -> 'options') is distinct from 'array' or jsonb_array_length(x -> 'options') > 50
         or exists (select 1 from jsonb_array_elements(x -> 'options') o
                    where jsonb_typeof(o) <> 'string' or char_length(o #>> '{}') > 200))
    and (select count(distinct x ->> 'id') from jsonb_array_elements(q) x) = jsonb_array_length(q);
$$;
revoke all on function private.valid_public_questions(jsonb) from public, anon;
-- The CHECK below runs as the signed-in caller; the function only reads its argument.
grant execute on function private.valid_public_questions(jsonb) to authenticated;

-- A form's questions, published for a public link. Holds no database rows.
create table public.public_forms (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'public' check (visibility = 'public'),
  form_id    uuid not null unique,
  slug       text not null unique
             check (char_length(slug) <= 121 and slug ~ '^[a-z0-9]+(-[a-z0-9]+)*/[a-z0-9]+(-[a-z0-9]+)*$'),
  title      text not null check (char_length(title) between 1 and 120),
  group_name text not null check (char_length(group_name) between 1 and 80),
  -- [{ "id": uuid, "name": text, "kind": text, "required": bool, "options": [text] }]
  questions  jsonb not null check (private.valid_public_questions(questions)),
  accepting  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger touch_public_forms before update on public.public_forms
  for each row execute function public.touch_updated_at();
alter table public.public_forms enable row level security;
create policy public_forms_select on public.public_forms for select to authenticated using (owner_id = auth.uid());
create policy public_forms_insert on public.public_forms for insert to authenticated with check (owner_id = auth.uid());
create policy public_forms_update on public.public_forms for update to authenticated
  using (owner_id = auth.uid()) with check (owner_id = auth.uid());
create policy public_forms_delete on public.public_forms for delete to authenticated using (owner_id = auth.uid());
revoke all on public.public_forms from public, anon, authenticated;
grant select, insert (form_id, slug, title, group_name, questions, accepting),
  update (title, group_name, questions, accepting), delete on public.public_forms to authenticated;

-- Answers sent through a public link, waiting for the publisher's phone. Only public_form_submit writes them.
create table public.public_form_responses (
  id         uuid primary key default gen_random_uuid(),
  owner_id   uuid not null references auth.users(id) on delete cascade,
  visibility public.visibility_t not null default 'private' check (visibility = 'private'),
  form_id    uuid not null references public.public_forms(form_id) on delete cascade,
  answers    jsonb not null check (jsonb_typeof(answers) = 'object' and octet_length(answers::text) <= 8192),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index public_form_responses_form_idx on public.public_form_responses (form_id, created_at);
create trigger touch_public_form_responses before update on public.public_form_responses
  for each row execute function public.touch_updated_at();
alter table public.public_form_responses enable row level security;
create policy public_form_responses_select on public.public_form_responses for select to authenticated using (owner_id = auth.uid());
-- No one inserts or edits directly; the publisher deletes each answer once it's in their database.
create policy public_form_responses_insert on public.public_form_responses for insert to authenticated with check (false);
create policy public_form_responses_update on public.public_form_responses for update to authenticated using (false);
create policy public_form_responses_delete on public.public_form_responses for delete to authenticated using (owner_id = auth.uid());
revoke all on public.public_form_responses from public, anon, authenticated;
grant select, delete on public.public_form_responses to authenticated;

-- Who sent answers lately, as a keyed hash of their IP address per form, for the per-sender limit. Rows go
-- after an hour. Never exposed: no role but the submit function can touch it.
create table private.public_form_senders (
  sender  bytea not null,
  form_id uuid not null,
  sent_at timestamptz not null default now()
);
create index public_form_senders_idx on private.public_form_senders (form_id, sender, sent_at);
revoke all on private.public_form_senders from public, anon, authenticated;

-- Signed-out reads and the one signed-out write.
-- Pages and forms show who published them: a group name alone could be anyone's, so readers see the @username.
create function public.public_page(p_slug text)
returns table(title text, group_name text, body text, published_at timestamptz, updated_at timestamptz, handle text)
language sql stable security definer set search_path = '' as $$
  select p.title, p.group_name, p.body, p.published_at, p.updated_at, pr.handle::text
  from public.published_pages p
  join public.profiles pr on pr.id = p.owner_id
  where p.slug = lower(p_slug) and p.visibility = 'public';
$$;

create function public.public_form(p_slug text)
returns table(title text, group_name text, questions jsonb, accepting boolean, handle text)
language sql stable security definer set search_path = '' as $$
  select f.title, f.group_name, f.questions, f.accepting, pr.handle::text
  from public.public_forms f
  join public.profiles pr on pr.id = f.owner_id
  where f.slug = lower(p_slug) and f.visibility = 'public';
$$;

-- At most 100 published pages and 25 public forms per account, so no one fills the site with spam.
create function private.publishing_limit() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'published_pages'
     and (select count(*) from public.published_pages where owner_id = new.owner_id) >= 100 then
    raise exception 'too many published pages' using errcode = '23514';
  elsif tg_table_name = 'public_forms'
     and (select count(*) from public.public_forms where owner_id = new.owner_id) >= 25 then
    raise exception 'too many public forms' using errcode = '23514';
  end if;
  return new;
end
$$;
revoke all on function private.publishing_limit() from public, anon, authenticated;
create trigger published_pages_limit before insert on public.published_pages
  for each row execute function private.publishing_limit();
create trigger public_forms_limit before insert on public.public_forms
  for each row execute function private.publishing_limit();

-- Checks one answer and keeps it for the publisher. Returns 'sent', or why not: 'closed', 'invalid', 'busy'.
-- A filled honeypot is accepted quietly and dropped.
create function public.public_form_submit(p_slug text, p_answers jsonb, p_trap text default '')
returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  f public.public_forms%rowtype;
  q jsonb;
  key text;
  value jsonb;
  ids text[];
  sender_ip text;
  sender_hash bytea;
begin
  select * into f from public.public_forms where slug = lower(p_slug) for share;
  if not found or not f.accepting then return 'closed'; end if;
  if coalesce(p_trap, '') <> '' then return 'sent'; end if;
  if p_answers is null or jsonb_typeof(p_answers) <> 'object' or octet_length(p_answers::text) > 8192 then
    return 'invalid';
  end if;
  select array_agg(x ->> 'id') into ids from jsonb_array_elements(f.questions) x;
  -- Only this form's questions, each a short string.
  for key, value in select * from jsonb_each(p_answers) loop
    if not coalesce(key = any (ids), false) or jsonb_typeof(value) <> 'string' or char_length(value #>> '{}') > 2000 then
      return 'invalid';
    end if;
  end loop;
  for q in select * from jsonb_array_elements(f.questions) loop
    if coalesce((q ->> 'required')::boolean, false)
       and coalesce(btrim(p_answers ->> (q ->> 'id')), '') = '' then
      return 'invalid';
    end if;
  end loop;
  -- At most 5 answers per sender per form in 10 minutes, by the address the API gateway saw.
  sender_ip := split_part(coalesce(current_setting('request.headers', true)::jsonb ->> 'cf-connecting-ip',
                                   current_setting('request.headers', true)::jsonb ->> 'x-forwarded-for', ''), ',', 1);
  if btrim(sender_ip) <> '' then
    sender_hash := sha256(convert_to(f.form_id::text || '|' || btrim(sender_ip), 'UTF8'));
    delete from private.public_form_senders where sent_at < now() - interval '1 hour';
    if (select count(*) from private.public_form_senders s
        where s.form_id = f.form_id and s.sender = sender_hash and s.sent_at > now() - interval '10 minutes') >= 5 then
      return 'busy';
    end if;
  end if;
  if (select count(*) from public.public_form_responses r
      where r.form_id = f.form_id and r.created_at > now() - interval '1 minute') >= 30
     or (select count(*) from public.public_form_responses r where r.form_id = f.form_id) >= 500 then
    return 'busy';
  end if;
  insert into public.public_form_responses (owner_id, form_id, answers) values (f.owner_id, f.form_id, p_answers);
  if sender_hash is not null then
    insert into private.public_form_senders (sender, form_id) values (sender_hash, f.form_id);
  end if;
  return 'sent';
end
$$;

-- Members see whether a doc is published by its docID (only members know it), never a list.
create function public.published_page_for_doc(p_doc uuid)
returns table(slug text, published_at timestamptz, updated_at timestamptz, mine boolean)
language sql stable security definer set search_path = '' as $$
  select p.slug, p.published_at, p.updated_at, p.owner_id = auth.uid()
  from public.published_pages p where p.doc_id = p_doc;
$$;

-- Any member who knows the doc's random ID can take its page down, so a page an admin didn't make can't
-- get stuck; the phone offers this to admins. Publishing again is up to an admin.
create function public.unpublish_page_for_doc(p_doc uuid) returns void
language sql volatile security definer set search_path = '' as $$
  delete from public.published_pages where doc_id = p_doc;
$$;

create function public.public_form_for_form(p_form uuid)
returns table(slug text, accepting boolean, mine boolean, waiting bigint)
language sql stable security definer set search_path = '' as $$
  select f.slug, f.accepting, f.owner_id = auth.uid(),
    case when f.owner_id = auth.uid()
         then (select count(*) from public.public_form_responses r where r.form_id = f.form_id) end
  from public.public_forms f where f.form_id = p_form;
$$;

revoke all on function public.public_page(text) from public;
revoke all on function public.public_form(text) from public;
revoke all on function public.public_form_submit(text, jsonb, text) from public;
revoke all on function public.published_page_for_doc(uuid) from public, anon;
revoke all on function public.public_form_for_form(uuid) from public, anon;
revoke all on function public.unpublish_page_for_doc(uuid) from public, anon;
grant execute on function public.public_page(text) to anon, authenticated;
grant execute on function public.public_form(text) to anon, authenticated;
grant execute on function public.public_form_submit(text, jsonb, text) to anon, authenticated;
grant execute on function public.published_page_for_doc(uuid) to authenticated;
grant execute on function public.public_form_for_form(uuid) to authenticated;
grant execute on function public.unpublish_page_for_doc(uuid) to authenticated;
