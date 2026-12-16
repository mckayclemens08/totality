# Groups invite links

## Decisions (owner delegated, 2026-12-16)

The owner asked Claude to settle these by what is most intuitive and premium, keeping
every security fix from the reviews, and approved building.

1. **Yes, the directory may see who asks to join which group**, limited to the metadata
   below. The preview (group and inviter names) stays encrypted on the phone.
2. **The trust model is approved.** Every in-flow protection below ships: fragment-only
   secrets, creator-signed links, holder proof, manual acceptance, fenced revocation,
   authority checked across history, channels only after membership. See "Operator trust"
   for why links aren't held back on the Matrix login.
3. **Wording.** Short, warm and literally true, replacing both the mockup and the
   first-draft recommendations:

| Where | Wording |
| --- | --- |
| Link settings disclosure | Totality's server sees which group this link is for, who made it, who asks to join, how it's used and its limits. The group name and inviter in the preview are encrypted. |
| Revoke confirmation | **Revoke link?** No one new can ask to join with it. Invites already sent can still be accepted, and people already in the group stay. |
| Preview, inviter line | Link from @handle (the verified handle, shown apart from the creator-supplied names) |
| Primary button | Ask to join |
| After asking | **Request sent.** Once an admin's phone sends your invite, it appears here and in Messages. |
| Invite arrives | **You're invited to Book Club.** Join |
| Copy when this phone lacks the original | Copy is greyed out, with "Only on the phone that made this link". |
| Any unusable code | **This invite link isn't working.** Ask whoever sent it for a new one. |

4. **Closed requests are deleted after 7 days.** Matrix keeps membership history.
5. **One failure for every unusable code** (wording above). Separate Expired and Used
   states would tell a stranger which links once existed.

## Who can authorize a join

Only a current owner or admin phone sends invitations. No room bot or server-held
admin session. An authorized admin can already invite outsiders directly. The applicant
must accept manually in version one. A request never gives the app permission to join.

Supabase authenticates accounts, maps profiles to Matrix IDs, counts uses and records
revocations. We rely on it for accurate identities, availability, limits and timely stops.
A privileged operator can change Edge code, rewrite rows, hide revocations or roll back
counts. Neither row policies nor a keyed hash can prove that someone requested access.

Today `supabase/functions/matrix-login/index.ts` holds a Matrix identity-signing key.
An operator able to impersonate an admin could bypass the entire flow. Before launch,
move that authority outside Supabase and require independent device proof for Matrix
login, key enrollment and recovery. Pin verified device keys independently of the
directory. Reject unknown or replaced keys until independently verified.

Require the Matrix guard to enforce those identities and verify signed evidence on
link sends, with no alternate route for a directory credential to send as an admin.
Keep an independent guard record of spent authorizations and acknowledged revocations
so rollback cannot replay them. Report revocation complete only after both services
acknowledge it. Prove these protections in security review before claiming the guarantee.

## Operator trust (amendment, 2026-12-16)

The requirement under "Who can authorize a join" (no Supabase operator can admit someone)
is a property of all of Groups and Messages, not of invite links. A second Codex review
confirmed it: with today's login, an operator can impersonate an admin and send an ordinary
Matrix invite, impersonate the invitee and accept it, or promote another account. None of
that uses invite links, so holding links back protects nothing.

- Invite links ship with every in-flow protection in this document. They add no path an
  operator lacks today, and an outsider still can't redeem, forge, extend or replay a link.
- No screen, label or doc claims protection from a server operator, here or elsewhere.
- The system-wide fix is the first item of the security sweep. It needs an independent
  trust root: identity enrollment verified outside Supabase, pinned cross-signing
  identities, device-signed authority changes and acceptance, and guard enforcement of
  all of it. It covers ordinary invites, promotions and acceptance as well as links.

## Create and share

- Only owners and admins can create, list or revoke. Member only, Guest disabled.
  Enforce 24 hours (default), 7 or 30 days and 1 (default), 5 or 25 uses on both sides.
  Confirm “Revoke Member link?” with the warning above. Other admins can revoke too.
- The phone generates three independent random 32-byte values. Use a fixed path on
  an isolated origin, e.g. `https://invite.usetotality.com/g#code.previewKey.redemptionSeed`.
  The code finds the link. The preview key decrypts it. The seed signs requests using
  Ed25519. Knowing the code and preview key alone cannot authorize a request.
- After the server confirms settings, encrypt the group and inviter names locally
  with AES-GCM and a fresh nonce. Bind link ID, exact group room ID, creator account
  and Matrix ID, Member role, expiry, use limit and creator authority generation as
  associated data. Sign these immutable fields, the redemption public key and sealed
  preview including nonce with the creator's verified device key before activation.
  Use versioned, unambiguous encodings and separate signature purposes throughout.
- Keep the original only in account-scoped, device-only Keychain for Copy. Remove
  it on closure or sign-out. Anyone with the full link can read and forward it.
  Sharing apps, clipboard history, browser extensions, scripts, redirects and crash
  reports can expose fragments even though normal HTTP requests and referrers omit them.
- Serve a script-free static fallback with restrictive CSP (`default-src 'none'`),
  no analytics or redirects, `no-store` and `no-referrer`. Never log URLs, bodies,
  proofs or previews. Keep identifiers out of push notifications.

## Review and request

1. Open a Universal Link or use Home → Join with a link → paste → Review invite.
   Require the exact HTTPS origin and /g path, no extras, and three canonical unpadded
   base64url values of the right length. Decode and re-encode to check. Send only the
   decoded lookup code from the fragment in an authenticated HTTPS POST body to Edge.
   Never transmit the preview key, redemption seed or full URL to either service.
2. Verify the session and derive the Matrix ID from the profile. Reject changed
   mappings. Apply shared account and IP limits before lookup, then per-link limits
   before expensive checks. Cap creation and outstanding requests too. No public
   search. Clear stale details on any unusable code and show the single failure above.
   Compare fixed-size digests in constant time. Database and Matrix timing can still vary.
3. For an active link, verify creator authority, signature and derived redemption
   public key, then decrypt locally. Label names as a creator-supplied snapshot.
   A creator can lie. Show the independently verified handle separately. Profiles may
   already disclose names. A passive directory sees ciphertext for the preview.
   Matrix sees membership, power, timing and ordinary room name/topic markers.
   Matching names or markers never authenticate a room. Decline clears the preview.
4. Only Ask to join spends a use. Generate and persist a random request ID before
   sending. Sign the authorization hash, request ID, applicant account and Matrix ID,
   fresh guard challenge and deadline with both the redemption seed and the applicant's
   verified device key. The guard binds the challenge to that account and link, accepts
   it once and returns the same receipt on identical retries. Reject substitutions.
   Reserve one slot per applicant at the guard against the signed limit. Bind it to
   the request ID. Reconcile uncertain commits before releasing any unused reservation.
5. Verify both proofs and current authority. Lock the link row, read `clock_timestamp()`
   after locking and return the same applicant's existing request on retry. Otherwise
   require activation, no revocation, time left and a spare use. Increment and insert
   together or roll both back. Recovery after a lost response must reuse the receipt.
   The last use covers its own pending work. Cancellation never refunds a use.
6. Show "Request sent". People can leave Home and return. If no admin responds
   before expiry, stop processing. Applicants can check only their own requests.

## Directory storage and access

Edge stores only a versioned HMAC-SHA-256 lookup digest of the decoded code. Use a
purpose prefix and a dedicated random 256-bit key in Supabase secrets. Fail closed
on missing or invalid keys. Issue with the newest version, retain old keys only until
their links expire, and invalidate affected links immediately on compromise. Never
accept a digest as a credential. A database dump lacks the key and raw codes. A
compromised Edge can capture live codes and change checks but lacks device keys.

Use two private tables with non-null `owner_id` referencing `auth.users`, private-only
`visibility`, creation and update times, RLS and explicit role-scoped mutation policies
with USING and WITH CHECK. Store no channel list, roster, room keys or messages there.

- `group_invite_links` belongs to the creator. Store random ID, unique versioned digest,
  signed fields and signature, activation and revocation times and count from zero to limit.
- `group_join_requests` belongs to the applicant. Store request ID, immutable link
  reference, verified Matrix ID, proofs, receipt, history checkpoint, status, closure
  time, lease holder, deadline, generation, sender and confirmed group invite event ID.
  Enforce unique (link, owner_id). Derive destination, creator and role only from the
  immutable link and applicant only from the request. Claim, completion, cancellation
  and status RPCs take no independent choices for these fields. Check caller rights.

Use a dedicated `NOLOGIN NOBYPASSRLS` routine owner distinct from the table owner.
Limit policies and necessary table grants to that role. Fully qualify names and use
`SECURITY DEFINER SET search_path = ''`. In one migration revoke direct table access
from PUBLIC, anon, authenticated and service_role. Revoke default function execution
and grant only required Edge RPCs to service_role. Keep service secrets off phones.

## Send, accept and recover

The authenticated Matrix guard must check joined membership, group type and required
power against authoritative state for every management action and work fetch. Record
a verified authority generation at creation and compare it at redemption and every
send. Track departures and demotions even between syncs. Either event permanently ends that
creator's links, even after promotion. Group deletion ends all links. Stop on missing
history or unavailable checks, including after offline periods.

On Groups load or silent wake, an admin phone claims work atomically for a short lease.
Increase its generation on every claim. Require the same holder, unexpired lease and
generation for writes and completion. Terminal outcomes never change. Before retrying,
read Matrix history and reconcile uncertain sends. Independently verify the creator
signature, both applicant proofs, receipt and all bindings before sending anything.

- Immediately before **each** Matrix change, check the current lease and generation,
  cancellation, expiry and revocation under the link lock, then recheck live Matrix
  authority for sender and creator, applicant mapping, bans and removals since redemption.
  Respect the message gate. Stop on unrelated invites. Never change an existing member's role.
- The last successful checks authorize that one action. Matrix and Postgres cannot
  commit together. Revocation, expiry or demotion can still race a send. Record each
  intended change durably at the guard first, separately for group and each channel.
  Verify authoritative event ID, room, sender, target and membership transition before
  recording success. A stale worker cannot complete a later claim.
- Invite to the exact group first. Show the actual room ID and sender for manual
  acceptance. Check encryption before joining and stop if unverifiable. Show “Joining…”
  only after the person taps Accept. Confirm joined membership before granting Member
  (50) or inviting to channels. Avoid the existing power-before-invite sequence.
- Check group membership, channel permission, encryption and both directions of the
  group/channel binding for each channel. Skip admin-only channels. Repost encrypted
  snapshots and bindings only after checks. Retry only missing work. Undo failed power
  changes only if the exact change is still current. Leave later edits intact.
- Revocation locks the same row and cancels pending work. Expiry blocks claims immediately.
  Cancel on removal or invalidation. Retry cleanup on admin sync using fresh fenced
  cleanup leases and current admin rights, even after cancellation. Withdraw only matching
  outstanding invites, including channel invites. Withdrawal is best effort. Someone
  may accept first. Revoking a link does not remove members.

Delete closed directory requests and proofs after seven days. Keep cleanup records separately
at the guard until resolved. For replay prevention, keep keyed markers and
counts at the guard until expiry. Reject repeat applicants even after request deletion.
Purge inactive links after dependent requests age out. Matrix keeps membership history.

No auto-accept. `SharedRoomInvite` lacks an event ID and stripped state may omit it.
Any future proposal must authenticate the exact event before joining and bind expiring,
single-use local consent to account, exact room, link, request, sender and event.
Without that evidence, keep acceptance manual.

## Checks before release

- Run `scripts/check-schema-invariants.sql` before adding tables and require zero findings
  afterward. It checks public tables and policy presence. Add private-schema, effective
  grant and policy tests in `backend-tests/harness.js` against real migrations.
- Test anonymous and cross-account denial, forged rows, operator impersonation, key
  rotation, tampering, replay after purge, limits, rollback and lost responses. Race
  last use, redemption, claim, revoke and completion in separate Postgres sessions.
- Test real Universal Links and fallback leakage, wrong keys, misleading previews,
  history gaps, re-promotion, bans, deletion, expired leases, crashes, mismatched
  events, cancellation mid-send, partial channels and intervening power changes.
- Add a disabled live `TotalityTests/TwoUserTests` case covering offline admin recovery,
  manual acceptance only, unrelated invites, encrypted channel delivery and revocation.
  Target $0 additional cost. Get approval before any paid service or hosting change.
