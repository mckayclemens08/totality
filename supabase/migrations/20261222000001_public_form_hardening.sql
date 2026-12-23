-- One installation key, generated here and never returned to clients.
create table private.public_form_sender_key (
  singleton boolean primary key default true check (singleton),
  secret bytea not null default extensions.gen_random_bytes(32)
);
revoke all on private.public_form_sender_key from public, anon, authenticated;
insert into private.public_form_sender_key default values;

-- The bot check for public forms (decision B11). The form-check function verifies Cloudflare Turnstile's
-- answer and leaves the hash of a single-use pass here. Passes are needed only once `needed` is turned on,
-- which waits until the check has a site key and the website sends passes.
create table private.public_form_check (
  singleton boolean primary key default true check (singleton),
  needed boolean not null default false
);
revoke all on private.public_form_check from public, anon, authenticated;
insert into private.public_form_check default values;

create table private.public_form_passes (
  pass bytea primary key,
  made_at timestamptz not null default now()
);
revoke all on private.public_form_passes from public, anon, authenticated;

create function public.public_form_pass_add(p_pass text)
returns void language plpgsql volatile security definer set search_path = '' as $$
begin
  if p_pass is null or p_pass !~ '^[0-9a-f]{64}$' then raise exception 'invalid pass'; end if;
  delete from private.public_form_passes where made_at < now() - interval '10 minutes';
  insert into private.public_form_passes (pass) values (extensions.digest(p_pass, 'sha256'));
end
$$;
revoke all on function public.public_form_pass_add(text) from public, anon, authenticated;
grant execute on function public.public_form_pass_add(text) to service_role;

-- Dropped first, because a new argument would otherwise make a second function beside the old one.
drop function public.public_form_submit(text, jsonb, text);
create function public.public_form_submit(p_slug text, p_answers jsonb, p_trap text default '', p_pass text default '')
returns text
language plpgsql volatile security definer set search_path = '' as $$
declare
  f public.public_forms%rowtype;
  q jsonb;
  key text;
  value jsonb;
  ids text[];
  answer text;
  headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  sender_ip text;
  sender_hash bytea;
  checked boolean := false;
begin
  -- Hold this form exclusively through both counts and inserts.
  select * into f from public.public_forms where slug = lower(p_slug) for update;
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
    answer := p_answers ->> (q ->> 'id');
    if (q ->> 'required')::boolean and coalesce(answer, '') !~ '[^[:space:]]' then return 'invalid'; end if;
    if answer is null then continue; end if;
    -- The website trims choices, renders an empty select as text and omits unchecked boxes.
    case q ->> 'kind'
      when 'select' then
        if jsonb_array_length(q -> 'options') > 0 and not exists (
          select 1 from jsonb_array_elements_text(q -> 'options') o(choice)
          where btrim(choice, E' \t\n\r\f\013' || U&'\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000\FEFF') = answer
        ) then return 'invalid'; end if;
      when 'number' then
        if answer !~ '^-?([0-9]+([.][0-9]+)?|[.][0-9]+)([eE][+-]?[0-9]+)?$' then return 'invalid'; end if;
        begin
          perform answer::double precision;
        exception when data_exception then return 'invalid';
        end;
      when 'date' then
        if answer !~ '^[0-9]{4,}-[0-9]{2}-[0-9]{2}$' then return 'invalid'; end if;
        begin
          perform answer::date;
        exception when data_exception then return 'invalid';
        end;
      when 'checkbox' then
        if answer <> 'true' then return 'invalid'; end if;
      else null;
    end case;
  end loop;
  -- A pass is spent only by answers that fit, so fixing a mistake doesn't need another check.
  if coalesce(p_pass, '') ~ '^[0-9a-f]{64}$' then
    delete from private.public_form_passes
     where pass = extensions.digest(p_pass, 'sha256') and made_at > now() - interval '10 minutes';
    checked := found;
  end if;
  if not checked and (select needed from private.public_form_check) then return 'unchecked'; end if;
  -- Use the gateway's address. Missing addresses share one bucket per form.
  sender_ip := coalesce(nullif(btrim(headers ->> 'cf-connecting-ip'), ''),
                        nullif(btrim(split_part(headers ->> 'x-forwarded-for', ',', 1)), ''), 'unknown');
  select extensions.hmac(convert_to(f.form_id::text || '|' || sender_ip, 'UTF8'), secret, 'sha256')
    into strict sender_hash from private.public_form_sender_key;
  delete from private.public_form_senders where sent_at < now() - interval '1 hour';
  if (select count(*) from private.public_form_senders s
      where s.form_id = f.form_id and s.sender = sender_hash and s.sent_at > now() - interval '10 minutes') >= 5 then
    return 'busy';
  end if;
  if (select count(*) from public.public_form_responses r
      where r.form_id = f.form_id and r.created_at > now() - interval '1 minute') >= 30
     or (select count(*) from public.public_form_responses r where r.form_id = f.form_id) >= 500 then
    return 'busy';
  end if;
  insert into public.public_form_responses (owner_id, form_id, answers) values (f.owner_id, f.form_id, p_answers);
  insert into private.public_form_senders (sender, form_id) values (sender_hash, f.form_id);
  return 'sent';
end
$$;

revoke all on function public.public_form_submit(text, jsonb, text, text) from public;
grant execute on function public.public_form_submit(text, jsonb, text, text) to anon, authenticated;

do $$ begin
  assert (select count(*) = 1 from pg_proc where proname = 'public_form_submit'), 'one public_form_submit';
  assert has_function_privilege('anon', 'public.public_form_submit(text, jsonb, text, text)', 'execute');
  assert not has_function_privilege('anon', 'public.public_form_pass_add(text)', 'execute');
  assert not has_function_privilege('authenticated', 'public.public_form_pass_add(text)', 'execute');
end $$;
