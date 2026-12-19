# Check 3: security

**Goal (owner, 2026-12-06):** "scan thoroughly for vulnerabilities." This includes the agreed list (bots, rate limits, two-factor sign-in, monitoring), the post-quantum move, and the Bluesky sign-in and Health data paths.

## The questions this check answers

For each, the answer has to be "no", backed by a test, a code reference or a configuration check, not by my opinion.

1. **Can someone read what isn't theirs?** Another person's mail, messages, docs, photos, health data, group content, or the names of groups and channels before joining. Includes a malicious server (we treat our own homeserver as able to misbehave, per the Groups designs).
2. **Can someone change or delete what isn't theirs?** Every table's row-level security, every server endpoint, every Matrix power level (admins promoting others to Admin, lowering thresholds, inviting into channels).
3. **Can someone act as someone else?** Sign-in, sessions, device pairing with the website, invite links, push tokens, the Bluesky and Google sign-ins.
4. **Can someone flood or knock things over?** Sign-ups, invites, mail delivery, pushes, search, uploads, invite-link guessing, and per-IP floods.
5. **Is every non-negotiable actually true in code?** Owner ID, visibility and RLS on every table (CI runs the check); private content encrypted before upload; passwords only sign in; no secrets in the repo or its history; encryption labels literally true; the AI starts with access to nothing and stops for send, post, pay and delete; Plaid read-only and Google scopes as agreed.
6. **Will stored data hold up later?** Post-quantum key agreement for mail sealed on the server, website pairing and the device key, and post-quantum TLS.
7. **Can a person look after their own account?** Change password, sign out everywhere, two-factor sign-in, delete the account.
8. **Would we know?** Monitoring tells you when a service is down or under attack.

## In scope

- **Supabase:** every migration, table, policy, definer function and Edge function (including `group-invites`).
- **The Oracle box:** compose file, network isolation, guard, mail, push, blobs, social media, gateway, invite directory, secrets in `.env`, open ports.
- **Cloudflare:** Workers, Pages (app, apex, invite.usetotality.com), CORS, rate limits.
- **The iPhone app:** keys and Keychain classes (including the app-group items shared with the notification extension), vaults, encryption labels, the AI's tool gates, deep links and invite links, logs.
- **The website:** pairing, storage in the browser, the command bar's local search, CSP.
- **Groups:** everything added since 2026-12-13 (roles, channels, docs permissions, restricted links, guest access, invite links, delete group, export).
- **The repo:** secrets in history (gitleaks over all history), dependencies with known vulnerabilities.

## Out of scope

- A paid penetration test (S13): costs money; flagged, not decided.
- Matrix Olm/Megolm post-quantum (S12): nothing upstream to adopt yet; rechecked at the next SDK update.
- Attacks that need your unlocked phone in someone else's hands.

## Already done

S2, S14, S15, S16, S18, S21, S22, S23, S24 (server side), S25, S26, S27 (rule written). PRs 325, 329, 330, 334, 335.

## Still open

- **Needs you in an account:** S1 (Turnstile CAPTCHA on sign-up: you sign in to Cloudflare and paste the secret into Supabase), S17 (Cloudflare's free rate-limit rule).
- **Approved mockups, not built:** S3 two-factor sign-in, S19 delete account, S20 change password and sign out everywhere.
- **Code:** S4 monitoring Worker (free, emails you), S5 and S6 (Mail draft and queued-send fixes), S8–S10 post-quantum, S11 TLS check, A16 key-ring change.
- **From the Groups reviews (`.claude/security-sweep-notes.md`):** devices check each power-level change and channel member; old posts judged by the levels at the time; the shared reader must prove a body was decrypted (plaintext swap through `/event`).
- **Invite links operator trust:** moved into this check by PR 374.
- **Invite links production deploy:** still waiting for your approval (migration, secrets, function, guard, Pages project).
- **"Refuse unstamped pushers"** switch for S24.

## Method, step by step

1. **Automated:** gitleaks over all history; `npm audit` and Swift package advisories; the schema check over every schema; a grep for logging of tokens, passwords or decrypted text.
2. **By hand, against the 8 questions:** one table per area (Supabase, box, Cloudflare, app, website, Groups) with each question answered and its evidence.
3. **Two-user attack tests:** with two accounts, try each "someone else" case for real (read a non-member's group, guess an invite link, raise your own power level with a hand-made Matrix request, push to someone else's token). Each becomes a permanent test in `TwoUserTests` or the server test suites.
4. Codex does an independent blind pass; I merge both lists.
5. Write `.claude/security-check.md`: answers, findings by severity (critical / high / medium / low), each marked Necessary/Unnecessary, and PR batches.
6. **You approve.** Every fix touching auth, keys or user data gets its own security review before merge.

## Severity rules

- **Critical:** someone can read, change or delete another person's data, or act as them. Fixed before anything else; nothing else merges first.
- **High:** a flood or outage anyone can trigger; a non-negotiable that isn't true.
- **Medium:** needs an unusual position (a group admin, the server misbehaving).
- **Low:** defence in depth.

## Done when

- every question has a "no" with evidence, or a listed open finding you've accepted;
- every critical and high finding is merged;
- every attack in step 3 is a permanent automated test;
- the "not checked" list is empty.

## Questions for you

1. Should the monitoring alerts (S4) go to your email, a push to your phone, or both?
2. Do you want two-factor sign-in **offered** or **required** for every account?
3. Is now the time to do S1 and S17 together? About 10 minutes in the Cloudflare and Supabase dashboards, with me guiding.
