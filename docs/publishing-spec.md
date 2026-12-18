# Publishing docs and public form links

Owner decision, 2026-12-17: signed-out visitors may read published docs and send answers through public
form links ("Deploy, allow"). Mockup: `.claude/mockups/step6/all/databases.html`, screens 10 and 22–24.

This is the first part of Totality that signed-out visitors can reach. Everything else still needs an
account. Private docs stay end-to-end encrypted. Publishing is a copy the person chooses to make public.

## What is public, and what the server sees

| | Where it lives | Encrypted? | Who can read it |
|---|---|---|---|
| The private doc | Its Matrix room | End to end | Its members |
| A published page | `public.published_pages` | **No** | Anyone with the link |
| A public form's questions | `public.public_forms` | **No** | Anyone with the link |
| Answers sent through a public link | `public.public_form_responses` | **No**, until imported | The form's publisher only |

Every screen that makes something public says it isn't encrypted, in those words. That covers the publish
step, the form's public link toggle, and the public form page before anyone sends.

## Pages

- **Who publishes:** a doc's admins (power level 75 or more in the doc room). The publisher owns the row, and
  only they can update it.
- **Takedown:** any member who knows the doc's random ID can take its page down
  (`unpublish_page_for_doc`), and the phone offers that to admins. A page published by someone who isn't an
  admin can't get stuck, and an admin can then publish the real one.
- **Limit:** the server can't see group roles; they live in end-to-end encrypted rooms. So the phone checks
  "admins only". A member who isn't an admin could still publish through the API by using the doc's random
  `docID`, with any text. Their @username shows on it, and admins can take it down. Each account can have at
  most 100 pages and 25 public forms.
- **What's copied:**
  - The doc's title and text, on the publisher's phone.
  - Synced blocks, as their text at publish time. The preview says that a synced block's text goes public
    with the page.
  - Not attachments (their files stay sealed), comments or member names.
  - The group's name and the publisher's @username, shown as the byline. A group name alone could be anyone's,
    so readers see who published the page. The publish screen says the page shows your username.
- **Updates:** the public copy changes only when the publisher taps Update public page. Edits to the doc
  don't flow out on their own.
- **Address:** `https://app.usetotality.com/p/<group>/<doc>`. Both parts are slugs from the names, with a
  short suffix if taken. The mockup shows `usetotality.com/…`. The apex Worker also carries Matrix, mail and
  search, so pages stay on the app's Pages site, with no new routing on the apex.
- **Unpublish** deletes the row. The screen says it "can't remove copies that readers have saved".
- **Status for other members:** a page row is keyed by the doc's own random `docID`, which only members
  know, so any member's phone can show "Public on the web".

## Public forms

- Turned on from the form's sharing screen, by an editor who can manage forms. The public row holds the form's title and its questions:
  - each question's name and kind
  - whether it's required
  - select options
  
  It holds no rows of the database.
- The public page shows the questions. Before anyone sends, it says: "Answers you send are stored on
  Totality's server without end-to-end encryption until the form's owner adds them to their database."
- **Answers:** stored in `public_form_responses`, readable only by the publisher. The publisher's phone
  imports each answer as a row in the encrypted database, using the answer's own ID as the row's ID so a
  repeat import makes no second row, then deletes the server copy. An answer that no longer fits the form is
  kept and shown to the publisher, who can delete it. The public questions are updated whenever the form or
  its properties change. So plaintext sits on the server only until the publisher's phone is next online.
- **Limits** (anti-abuse): enforced inside the one function that accepts answers.
  - answers up to 8 KB
  - only the form's own questions
  - required questions present
  - at most 5 answers per sender per form in 10 minutes. The sender is a hash of the form and the sender's IP
    address as the API gateway saw it, kept for an hour in a private table
  - at most 30 answers a minute per form
  - at most 500 waiting answers per form
  
  The page also has a hidden honeypot field, and turning the link off stops answers at once.

## Database shape and the schema check

- All three tables have `owner_id`, `visibility`, RLS and mutation policies.
  - Pages and forms are pinned to `visibility = 'public'`, the existing rule for tables that may hold
    readable text.
  - Responses are pinned to `'private'`. Their content column is `answers jsonb`.
- **Signed-out access** goes only through three `security definer` functions, each returning only published
  fields:
  - `public_page(slug)`
  - `public_form(slug)`
  - `public_form_submit(slug, answers, trap)`
  
  `scripts/check-schema-invariants.sql` lists exactly these three as the only functions anon may execute.
  Any other one still fails review.
- Signed-in members read `published_pages` by `doc_id` for status. They can't list everything: there is no
  broad select for anon, and a select by authenticated users needs the `doc_id`.

## Costs

None. The tables are in the existing Supabase project, and pages are served by the existing free Pages site.
