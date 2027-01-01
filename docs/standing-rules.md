# Totality — standing rules, full text (CLAUDE.md is the short form)

Native iPhone + Mac super app. Owner: McKay Clemens. Spec: `docs/founding-brief-v6.pdf`.
Architecture: `docs/phase-0-architecture-proposal.md`. Contracts: `docs/module-contracts.md` (created in Phase 0).

**Read this file every session. Read the architecture proposal before touching anything structural.**

## The gate

The owner waived the independent model review on 2026-10-30 ("Waive it, start building"), so Phase 0
work may proceed against the proposal. The waiver covers that one review, nothing else: the build order,
the two-user test, and security review of anything touching auth, keys, or user data all still apply.

The owner overrode the Phase 1 gate on 2026-10-30 ("Override, start Phase 1"), so Phase 1 is being built
before Phase 0 passes the two-user test. The override covers starting Phase 1 modules, nothing else:
the remaining Phase 0 work still has to land, and no module is done until it meets the definition of
done below, which needs the app target, a real device, and a real backend.

The owner opened Phase 2 on 2026-11-05 ("Agree, open Phase 2"), starting with Messages, before the rest
of Phase 1 (photos, money, player, AI basic) is built. That covers starting Phase 2 modules, nothing
else: each still needs an agreed spec, and the definition of done still applies to every one.
Phase 4 stays closed.

## Non-negotiables

These fail review, full stop. There is no "just for now" version of any of them.

1. **Every user-data table has `owner_id`, `visibility`, RLS enabled, and a mutation policy.**
   `scripts/check-schema-invariants.sql` is written at Phase 0 step 0.3 and then runs in CI. Do not add
   a table without running it. Account and infrastructure tables are on an owner-approved allowlist.
2. **Private content is encrypted client-side before upload.** A plaintext content column on a
   private entity is an automatic rejection. Filenames and captions count as content. There is one
   exception, which the owner agreed on 2026-11-02 (issue 37): outside email can't meet this, because
   it arrives unsealed from the rest of the world and a sent message has to reach the sending service
   readable. The mail server may hold outside mail unsealed for a moment, in memory only and out of
   every log, and seals it to the recipient's public key before anything touches the disk. Nothing
   else gets this exception.
3. **Passwords sign you in and do nothing else.** The owner replaced email links with username and
   password on 2026-10-30 ("I don't want to send them an external email ... change the sign up/sign in
   to username/password only"). The password goes only to the account server over HTTPS, which keeps a
   hash. The app never stores or logs it. A password must never unlock or derive a content key,
   because the server receives it. Totality sends no sign-in email. The recovery key can replace a
   forgotten password (owner, 2026-12-25); that goes one way, so a password still opens nothing.
4. **No secrets in the repo.** Not in code, not in tests, not in history, not in a commented-out line.
   Environment and GitHub Secrets only. Assume anything committed is permanent and public.
5. **Encryption labels must be literally true.** "End-to-end encrypted" in the UI only where the
   server genuinely cannot read it. Group calls through an SFU without E2EE enabled are
   "encrypted in transit." PSTN calls and outbound email are neither — label them honestly.
6. **The AI starts with access to nothing.** Access comes from revocable per-module grants.
   Outward-facing actions (send, post, pay, delete) always stop for explicit approval regardless
   of grant scope. There is one exception, which the owner approved on 2026-12-15 (Groups decision D7,
   "Standing grants are OK"): a person may choose "Always share free/busy with this group". Their phone
   then answers that group's free/busy requests without asking each time. A reply holds only busy
   times inside the requested window. The grant is listed in Ask's Access screen, where it can be
   revoked, and "Turn everything off" revokes it too. Anything else still asks.
7. **Modules never import each other.** Cross-module anything goes through `ContentRef` and
   `ModuleRegistry` in `TotalityCore`.
8. **Plaid is read-only. Google scopes are minimal.** Gmail read is not Gmail send. There is one
   exception, which the owner agreed on 2026-11-07 (issue 43, "Allow it, change the rule"). An outside
   Gmail account asks for `gmail.modify`, so read state, stars, archiving and Trash made in Totality
   reach Gmail, and Google lets that grant send. Totality's code still sends from Gmail only after that
   account's Send switch is turned on and its own `gmail.send` request is allowed, and every send stops
   for the person's press. A second exception, which the owner chose on 2026-11-13 ("Broad, change the
   rule"): the Reader may ask for full Google Drive access, so the person can link Drive folders of their
   choice and open, edit and import their files. Totality shows only the folders the person linked, the
   device talks to Google directly, and Totality's server never sees Drive files or the sign-in.
   A third exception, for instant Gmail sync, which the owner agreed on 2026-11-18 ("we can change the
   rule, i just want instant gmail sync") and asked to build on 2026-11-19 ("update gmail to sync
   automatically"), issue 164. The phone asks Gmail to watch the inbox, Google tells Totality's server
   through Cloud Pub/Sub when the inbox changes, and the server wakes that person's phones through
   Apple's push service. The phone then fetches the new mail straight from Gmail with its own sign-in.
   - **The server sees** only that a Gmail address got mail, and when.
   - **The server never sees** mail content, subjects, senders, or any Google access or refresh token.
   - **To link an address** the phone shows a Google ID token for it, which proves the address is that
     person's and opens nothing in Gmail. The server checks Google's signature and drops it. For that,
     Gmail's sign-in also asks for `openid email` (owner, 2026-11-19: "Yes, option A"), and an account
     added before then is asked once, with one tap, from Outside Accounts.
   - **It stores** a keyed hash of the address mapped to that person's push tokens, never the address
     in plain text, and it logs nothing.
   - The notification text is built on the phone, so the server never sees it either.
   A fourth exception, which the owner agreed on 2026-12-12 ("google calendar can have write access"),
   security sweep S27: a connected Google Calendar asks for `calendar.events.owned`, so events made,
   moved or deleted in Totality reach the person's own Google calendars. It can't touch calendars shared
   with them by others. The device talks to Google directly, every delete still stops for the person's
   press, and Totality's server never sees the events or the sign-in.
   A fourth exception, for sign-in-linked Home page layout, which the owner agreed on 2026-11-27
   ("option 1"): `public.account_home_layouts` stores each account's Home tile order, tile sizes,
   and hidden-module names per device kind (`iphone` / `mac`) unencrypted under strict owner-only RLS
   so a new device restores your Home grid right after username/password sign-in without waiting for
   the recovery key. It never holds notes, subjects, messages, or other module content.
   Nothing else gets these exceptions.

## Definition of done (every module)

A module is done when all of these are true — not when it compiles, not when it works for the owner:

- [ ] Spec written in plain English and agreed before building
- [ ] Builds for **both** iPhone and Mac
- [ ] Owner has run it on a real device
- [ ] Unit tests pass
- [ ] **Two-user test passes**: User 2 cannot see User 1's private content, can accept an invite,
      can receive a message, can open something User 1 shared. A module that only works with one
      account in the world is an A-only hack — reject it.
- [ ] The module's own case is added to `TotalityTests/TwoUserTests`
- [ ] Empty, loading, and error states exist and were looked at
- [ ] Anything touching auth, keys, or user data went through security review
- [ ] Committed

Never start the next module on a broken previous one.

## Build order

Phase 0 foundation → Phase 1 solo modules (Reader+Listen, calendar, email, player, photos, money,
AI basic) → Phase 2 network modules (Messages, calls, unified social) → Phase 3 hardening →
Phase 4 commerce. Brief §7. One module at a time.

## Architecture in one paragraph

SwiftUI multiplatform client, three server planes. **Supabase** holds the account, the public handle
directory, solo-module data, and ciphertext blobs. **Matrix** (Tuwunel) carries every private
interpersonal thing — DMs, communities/channels, call signalling, device keys, private posts, shared
docs — all E2E. **Public social posts** are Supabase rows, readable so For You can rank them: Social is native,
not Bluesky or atproto (owner, 2026-11-17: "Native now, maybe later", issue 149). A record's transport is chosen
by its **visibility**, not by its module. Keys live on devices, backed up in Matrix SSSS under one
recovery key, which the iPhone makes and keeps in its Keychain, with iCloud Keychain when that's on
(owner, 2026-12-25; `docs/simpler-setup.md`). Large binaries go to Supabase Storage as ciphertext; Matrix holds the key and the
membership. Mail is the exception, and stands apart from all three (owner, 2026-11-02): mailboxes live
on the Oracle server as sealed files, and mail between accounts doesn't use Matrix.

## Design

- **Mono glass, Light and Dark.** On 2026-12-02 the owner chose the mono glass redesign (canvas
  https://claude.ai/artifact/5J4jfuzhCraxnzM8feQc7E) and asked to "get rid of the themes other than
  light/dark". This replaces the neumorphic look and the 2026-11-17 tinted themes. Settings → Appearance
  offers Light, Dark and Match iPhone; new installs follow the iPhone. A soft mono diagonal backdrop with faint
  bands of light (owner, 2026-12-02, after first asking for solid), glass cards with a hairline light edge (light mode only; dark has no edge, owner 2026-12-03) and one soft shadow, Geist with Geist Serif
  for large headings, thin Geist Light numerals. Placeholders stay bright enough to read.
- **No sunken look anywhere.** No inset, inner-shadowed or pressed-in surface, at rest, selected or
  pressed (owner, 2026-11-15: "I just don't like the sunken-in look", "anywhere"; issue 132). Selected
  gets an accent tint or `selectionWash`, a press gets a little scale or opacity, text boxes use
  `raisedField()`. `NoSunkenLookTests` enforces it.
- **One accent, the text colour itself** (near-black in Light, near-white in Dark).
- Body and muted text meet WCAG AA contrast in both modes (`TokenTests` computes it). The look never wins over legibility.
- Tokens in `Sources/TotalityUI/Tokens.swift` + `docs/design-tokens.md`. Read them before writing UI.
  Never hard-code a colour, radius, spacing value, or duration.
- **Figma is the visual source of truth once it arrives** and overrides these words where they conflict.
  Until then the tokens are provisional placeholders, not brand decisions.
- Real content in every mock and test. Never lorem ipsum — slop hides in fake content.
- Note: brief §16's UI library list (shadcn, Radix, Origin UI, Magic UI, 21st.dev, Framer Motion,
  Playwright screenshots) is from the superseded web-app plan and does not apply to SwiftUI.
  Components are first-party in `TotalityUI`; visual verification is swift-snapshot-testing + XCUITest.

## Cost rule

Stages A and B cost nothing. Free tiers, open source, hardware already owned. If a feature cannot be
done at $0, it waits or gets redesigned — it does not quietly start a subscription. Flag it, don't
decide it. There are two named exceptions. The domain, `usetotality.com`, which the owner bought on
2026-10-30 at roughly $10 a year (proposal §11-L). And Cloudflare Workers Paid at $5 a month plus usage,
which the owner chose on 2026-11-02 to send mail to outside addresses ("just increase my cloudflare the
$5 a month"). And the Apple Developer Program at $99 a year, which the owner joined on
2026-11-18 (approved 2026-11-19) so the app can get push, TestFlight and installs that don't expire
weekly, starting with instant Gmail sync ("we can change the rule, i just want instant gmail sync").

## Running the app

The app target is `App/Totality.xcodeproj`, one target for iPhone and Mac. Set
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if `xcode-select` points at Command Line Tools.
The project signs with the owner's free Personal Team until the owner switches it to the paid Apple
Developer team (enrolled 2026-11-18, approved 2026-11-19). The iPhone build carries the Push
Notifications entitlement (`App/Totality-iOS.entitlements`), which a Personal Team can't sign, so it needs
the paid team. Command-line builds need
`-allowProvisioningUpdates -allowProvisioningDeviceRegistration`. An ad-hoc Mac build gets `-34018` from
the Keychain, so the Reader shows its key error by design: never fall back to a weaker keychain to get
around that. `keychain-access-groups` is pinned in the entitlements so a team change cannot hide the key.
The first app build on a Mac fetches Michael's voice pack from a GitHub release, so `gh` has to be signed in.

## The server

The Oracle Always Free box runs the Matrix server behind a Cloudflare tunnel. Its setup is in `server/`,
copied to `~/totality` and started with `docker compose`. Reach it with
`ssh -i ~/.ssh/totality_server ubuntu@158.101.16.156`. Secrets stay on the server and never enter the repo.
The only public paths are the ones in `server/cloudflared.yml`, and the only open port is SSH.
SearXNG runs there too, reachable only through the gateway in `server/gateway/`, and neither one logs searches.
Mail arrives through `server/mail/`, from the Cloudflare Worker in `server/mail-worker/`, and is sealed before it reaches `~/totality/mailboxes`. Rspamd checks it first, on a network with no way out. Neither one logs anything.
Sealed photos and Reader files go through `server/blobs/` to `~/totality/blobs-data`, one folder per account, and it logs nothing either.
Social's photos and voice clips go through `server/social-media/` to `~/totality/social-media-data`, apart from the blob store so posts never count against anyone's storage. Friends and Close-friends files arrive sealed, with the key only in the Matrix post. Every read needs a sign-in, and it logs nothing.
Push in `server/push/` keeps each account's phone push tokens in `~/totality/push-data` and wakes them with an empty silent push. For new messages, a phone whose build has the notification extension (it registers as `visible`) instead gets an alert saying only "New message" with the Matrix room and event IDs; the extension decrypts that one message on the phone and writes the words (2026-12-15, because iOS holds silent pushes back and delivers them in bunches). For instant Gmail sync it keeps a keyed hash of each linked address (never the address) and checks Google's signature on every Pub/Sub note (`docs/gmail-push-security-review.md`). For a voice call it sends a VoIP push to a separate list of call tokens, with only the room ID, a random call ID, the phone's random registration ID and the time, and only when `matrix-guard` asks with `CALL_PUSH_SECRET` (`docs/ringing-calls-design.md`). Its Apple key file is in `~/totality/secrets/push/` (ignored by git), and it logs nothing.
Matrix client traffic reaches Tuwunel through `server/matrix-guard/`, which checks every invite against the invitee's "Who can message me" by asking the `message-gate` edge function (shared secret `MESSAGE_GATE_SECRET` in `.env` and Supabase's secrets). It fails closed and logs nothing.
At 10:00 UTC the server keeps seven nights of local backups on the same disk, so losing the disk loses the backups too.
Each night also holds a copy of the account database, read with a login that can't write and sealed for a key only the owner's Mac holds (owner, 2026-12-26). Its login is in `/etc/totality-backup` on the server.
Anything deleted in the app stays in these backups until its nights are replaced, up to seven days.
Watch reports failed or late backups. See `server/backup/README.md` for verification and recovery.
Never upgrade the Oracle account to paid: that's the owner's decision under the cost rule.

## Working discipline

- Work lands through pull requests; the PR is the review surface. GitHub may not enforce this on a
  free private repo (proposal §11-J), so treat `main` as protected whether or not it is enforced.
- Small conventional commits, one module-step each.
- GitHub Issues hold the OPEN decisions and each module's spec.
- Tags mark completed phases.
- Red build blocks merge — for you exactly as for a human.

## Decisions that are locked (do not relitigate)

Name: Totality. Company name: **Vielheit**, the company that runs Totality (owner, 2026-12-17). It is Kant's category of plurality (Einheit, Vielheit, Allheit), which Hegel also uses: the many, made into a whole by Totality. In a self-search on 2026-12-17, the USPTO and TMview had no Vielheit marks. vielheit.com and vielheit.de are taken; vielheit.app showed no DNS records. Not yet legally cleared, incorporated or filed; the trademark filing and the domain cost money, so they wait for the owner. Identity: username (the handle) + password, no email or phone (owner, 2026-10-30). v1 is a native iPhone app with a connected
website in place of a Mac app (owner, 2026-11-15: "i think I like that idea better than a mac app"). The website gets
an architecture proposal, agreed before any code, covering keys in the browser, Matrix E2EE on the web, sign-in, and
$0 hosting. Social follows the website and is iPhone-only at first; Articles follow Social. Groups are Discord-shaped; DMs are Snapchat-shaped minus the clutter. Social is ONE module
with a Lemon8-style discovery homepage. Docs are a content type inside the Reader — there is no Docs
module. Listen is a button inside the Reader — there is no Speechify module. Shopping is
Amazon-*like*, never an Amazon wrapper. Home is a two-column grid of tiles the person arranges, each showing live content (owner, 2026-10-31). The flower home page was removed (owner, 2026-11-25); Home is tiles only. Holding a tile enters edit mode. Web search is a module; search inside Totality is a magnifying glass on the home page, not a module.
Mail is Totality's own email: every account gets `username@usetotality.com`, and sign-up still asks for no email (owner, 2026-11-02, issue 37). Outside accounts (iCloud and Gmail first, Outlook later) can sit beside that address. The device connects to them directly, Totality's server never sees their mail or sign-in, and they never replace the Totality address (owner, 2026-11-05, issue 43). For instant Gmail sync the server learns only that a Gmail address got mail, and when (non-negotiable 8, owner 2026-11-18, issue 164).
E2E is a principle, not a feature. Federation was one too, until the owner chose a native Social on 2026-11-17:
"I don't want to use bluesky", "not using bluesky, i want it native", and for federation **"Native now, maybe
later"** (issue 149). Social is Totality's own network with no outside server, and federating public posts stays
possible later but isn't committed to. Pi self-hosting is the hosting direction. The Matrix
server name is `usetotality.com`, and it cannot change.
Signed-out visitors may read published group docs and answer public form links (owner, 2026-12-17: "Deploy, allow").
Publishing is a public, unencrypted copy that an admin chooses to make. The app says "Public content is not encrypted"
before anything goes out. Answers sent through a public link wait unencrypted, readable only by the publisher,
until their phone moves them into the encrypted database. Nothing else is open to anon: the schema check allows
exactly `public_page`, `public_form` and `public_form_submit` (`docs/publishing-spec.md`).

## Decisions that are OPEN — ask, do not guess

Brief §17 plus the items in §11–12 of the architecture proposal. When you hit one: stop and ask.
A guess here costs more than a question.
