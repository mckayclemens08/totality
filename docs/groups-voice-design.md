# Groups PR 4 — Voice rooms (screen 10)

Companion to [Groups step 5](groups-step5-design.md#voice-rooms-screen-10) and
[Groups core](groups-core-design.md). Eight people make 28 direct audio pairs, at most
seven per phone. Use WebRTC, Opus and DTLS-SRTP. No TURN, media server or added cost.

## Owner questions

These choices are open. The design below assumes the recommended defaults.

1. **What happens when two people race for the last seat?**
   - **Recommended — keep eight as a hard global cap.** One authority orders all joins.
     If it can't confirm a seat, nobody new gets in.
   - Allow temporary extras until phones agree. This would change Step 5.
2. **May phones use an outside service to find their public address?**
   - **Recommended — use Google's free public STUN.** Google sees the phone's public
     network address, port and request time. It receives no audio or group name.
   - Use only addresses found on the phone. More calls across networks will fail.
3. **What should iOS show?**
   - **Recommended — turn off CallKit Recents and show “Group call” on the lock screen.**
   - Keep Recents off but show the group name to anyone who can see the lock screen.
   - Show “Group call” in both Recents and on the lock screen, leaving a call record.
4. **How long can audio continue without a fresh membership check?**
   - **Recommended — disconnect after 60 seconds.** A short outage can pass, but a
     missed removal can't leave audio open indefinitely.
   - Disconnect on the first failed check. Brief network drops will end more calls.

## Before building

Prove these requirements on the pinned SDKs and the deployed Matrix setup first.
If any proof fails, stop and revise the design before building the mesh.

- Send an Olm message to exactly one verified device. With two devices on that account,
  prove only the target decrypts it. On receipt, recover the authenticated user, device
  and key from crypto metadata and match them to the verified, identity-signed device.
  Reject personally unverified, revoked or replaced keys. The direct-call reader in
  `VoiceCalls.swift` accepts weaker trust and doesn't return an authenticated device ID.
- Prove the single admission service described below can run at $0 behind the existing
  Matrix gateway, with durable ordering and fresh membership evidence for both rooms.
  This is new work. Matrix timeline order alone cannot promise a hard cap.
- Prove the phone can enforce expiry even during background audio and suspension,
  and verify the negotiated certificate and media protection on every connection.

## Before Join and what gets stored

Opening the channel reads the roster only. No microphone prompt, signalling, STUN,
address gathering or peer setup before Join. Show both disclosures before first use.

> People in the room can see your network address, because audio goes straight between phones.
>
> Google helps find your public network address and sees that address, port and request time.

Channel members can see who's in voice. Matrix sees membership, traffic timing and
encrypted event sizes. The admission service also learns which account and device
takes a seat and when. Keep private event bodies encrypted on the phone before upload.
Never put SDP, candidates or addresses in room posts, call history, notifications or logs.

Use encrypted `m.room.message` events with msgtype `app.totality.groups.voice.v1`.
At eight people, a `voice.here` every 15 seconds adds 1,920 stored events an hour.
They remain in encrypted room history under Matrix retention, even after a call ends.
Exclude voice events from chat, search, previews, unread counts and Contacts history.
Suppress push before any generic “New message” alert, including when decryption fails.
Prove the push path can distinguish these events, for example by excluding dedicated
voice rooms from message alerts. Never ring spectators.

## One order for seats

On Join, reserve the call, check access and trust, then request microphone permission.
Generate a new random session UUID. Post `voice.join`, wait for its synced echo and
submit its event ID to the authority. No signalling or audio until admission succeeds.

- One writer per channel commits requests in a single durable sequence. In one
  transaction require unexpired access proof, reject a second device for the same user, count reserved
  seats and grant the first eight distinct users in commit order. Return the same
  result for a retried request. A ninth gets “Room full”. No queue or automatic retry.
  Losers send `voice.leave`, release the call and must tap Join again.
- Bind each request to a short-lived, single-use server challenge signed by the device
  over the channel, event ID, action, session hash and increasing counter. Check the
  authenticated Matrix account and device key. Keep the UUID inside encrypted events.
  Issue signed receipts binding those fields to the user, device key, seat, sequence,
  membership versions and absolute expiry. Phones verify against a pinned service key.
  Trust the service for order and time, never for device identity or audio keys.
- Renew every 15 seconds with a fresh `voice.here` and proof. A grant lasts at most
  30 seconds from issue. Only the owning device can renew or leave. Never renew an
  expired grant. Stop locally on leave. On revocation stop renewals immediately and
  hold the seat until every issued grant for it expires, even after a crash or kick.
  This prevents overlap with phones that missed the change. Never start a second
  writer or issue grants after state loss until durable records are recovered.
- Bound server time using a fresh challenge round trip and a clock that includes sleep.
  Use the earliest possible local expiry, counting network delay. Reject uncertain
  time, stale receipts and sequence rollback. A partition cannot create a second order.

## Verify presence and access

For each event require original Megolm decryption from the same verified user, device
and key as the receipt. Match kind, session hash, counter, channel and event ID.
Limit the JSON body to 512 UTF-8 bytes. Reject edits, forwards, plaintext, unknown
kinds and malformed data. Persist Megolm replay checks by sender key, encryption
session and message index. A repeated event is a no-op, a different event at the
same index is rejected. Event IDs and timestamps alone never prove freshness.

Only a join opens a session. Record closed session hashes as durable tombstones at
the authority and reject reuse, including after reset. Cache closures on phones.
A late heartbeat or leave cannot reopen or close a replacement session.

For preview, after a gap or on reset, request a signed snapshot tied to a fresh random challenge.
Fetch at most eight original joins and eight latest renewals by ID, with their receipts
and proof of uninterrupted grants and access since entry. Verify each as above.
Never scan the timeline or infer admission from current membership. Missing history,
keys or proof means no connection to that session until a provable fresh join.

Check the group's current voice listing, matching channel binding, encryption in both
rooms and explicit guest access. Require membership in both at entry and throughout.
Bind grants to each user's original join event in each room and a version that changes
on any access loss. Check continuous access at every event using a gap-free record
or equivalent proof. A kick followed by readmission invalidates the old session even if sync missed
both changes. Unknown access blocks entry. Known removal, ban, lost trust or broken
binding closes affected pairs immediately, even if the other room still lists the user.

Refresh both rooms' access proofs for self and peers every 15 seconds. Independently
cut off sending and receiving at 60 seconds from the last confirmed check, even with
healthy WebRTC and fresh heartbeats. Neither cached sync nor seat renewal extends it.
A full Matrix outage can end calls sooner when the 30-second seat expires. Enforce
both deadlines in the media path using elapsed time. If suspension prevents enforcement,
stop media before suspension. Recheck before resume. Never silently rejoin.

## One encrypted exchange per pair

Use exact-device Olm only, type `app.totality.groups.voice.signal.v1`. Match room,
both session IDs, sender and target keys to live grants before sending, on receipt
and after every asynchronous step. Never broadcast or fall back to plaintext.
Include generation, kind and send time. Reject messages older than 30 seconds or
over 5 seconds ahead. Limit decrypted JSON to 24,000 bytes and SDP to 20,000 bytes.

- Reject equal session IDs. The smaller lowercase UUID offers first, starting at generation 1. Serialize
  negotiation per pair. Only the offerer advances, by one after applying the answer.
  The other side requests a restart for the current generation. Coalesce races.
- Retry identical offers every 3 seconds within the 30-second negotiation deadline,
  including after delayed roster sync. Cache and resend the same answer for an identical
  offer without applying it twice. Apply an answer once. Acknowledge it and any duplicates.
  The next offer also acknowledges the previous answer. Reject conflicting content,
  wrong roles, stale or skipped generations. Never skip an unanswered offer on timeout.
- Gather ICE until complete or 10 seconds. Send one SDP with available host and
  server-reflexive candidates only. Ignore later candidates. If STUN fails, try host
  addresses. With zero candidates fail the attempt. No relay or separate ICE messages.
- Require one secure Opus audio section and one unambiguous SHA-256 DTLS fingerprint.
  Reject video, data, insecure profiles and downgrade attempts. Pin each authenticated
  remote fingerprint for the session pair across ICE restarts. Pass SDP unchanged to
  WebRTC and require certificate match and negotiated DTLS-SRTP before enabling audio.
  Close on mismatch or changed fingerprint. A fingerprint-looking line is insufficient.
  Only with these checks may we say “Calls go phone to phone, end-to-end encrypted.”
- On network change, ICE failure, 12 seconds disconnected or 30 seconds without audio
  connectivity, try one serialized ICE restart with fresh credentials after negotiation
  completes. If no offer was sent, retry gathering once in the same generation.
  On unanswered timeout or failed retry, close just that pair and show “Can't reach
  Jordan from this network”. Keep other pairs talking. No retry loop.

## CallKit, Home and ownership

App owns one atomic call reservation for incoming and outgoing direct calls and group
joins. Acquire before any asynchronous work, including permission and admission.
Reject competitors as busy. Tie every callback to the reservation and call UUID.
Start one outgoing CXCall on admission, report connected on entry, set
`includesCallsInRecents = false` and use “Group call” for both handle and display name.

One coordinator owns AVAudioSession for both call types. Remove independent direct-call
activation and deactivation. Use playAndRecord, voiceChat, Bluetooth HFP and manual
RTCAudioSession activation through CallKit. Pause on interruption. Resume only after
reactivation and fresh checks. Share one microphone track across peers. Preserve mute,
sync system mute and show the actual route. Leaving the screen keeps background audio
and sync running while allowed. Home offers return, Mute, Speaker and red Leave.

On denial, transaction failure, action timeout, provider reset, system End, Leave,
sign-out or local access loss, invalidate callbacks first. Cancel timers and pending
work, stop capture, close peers, clear Home, end the call and release its reservation
once. Fail pending actions where applicable. Send leave if authorized without waiting.
Ignore stale callbacks so they cannot stop a newer call. Remote expiry ends only its pair.

TotalityCore defines service, roster and control contracts. Resolve the channel
`ContentRef` through `ModuleRegistry` for cross-module discovery. RootView injects
the resolved service into TotalityGroups. Keep Matrix and WebRTC types out of both
Core and Groups. App owns transport, peer connections, CallKit and Home. Keep DM
eligibility, ringing, relay lookup and direct-call history in the direct-call path.

## Checks before release

- Unit-test deadline edges, forged events, reused IDs, missing history, wrong devices,
  changed keys, bad SDP, downgrade, fingerprint changes and late callbacks.
- Add a disabled live case in `TotalityTests/TwoUserTests`. Verify silent preview,
  audio both ways, controls, lock, interruption, network switch, kick and rejoin.
- On three devices, simulate six occupied seats plus one live caller. Race two joins
  with conflicting timelines. Partition the loser and verify no ninth grant or media.
  Keep audio live while blocking membership refresh, kick and readmit during a gap,
  replay after reset, drop offers and answers, and race restarts and direct/group calls.
  Verify deadlines, one audio owner, no leaked seats and no traffic after teardown.
- On eight phones run one hour locked on Wi-Fi and again on cellular. Proposed limits
  per phone are 20 battery percentage points and 300 MB each hour, no serious thermal
  state, no history scan and no idle timers after exit. Measure both directions together.
  Check notification suppression, Recents and logs. Security-review access and signalling.
