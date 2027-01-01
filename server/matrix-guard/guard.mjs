// The Matrix guard: Messages' "Who can message me" (issue 149 §4, step 8), enforced where a modified app
// can't skip it. Every Matrix client request from the tunnel passes through here on its way to Tuwunel.
// Almost all of it is passed on untouched. Anything that could invite someone is held first:
//
//   POST .../rooms/{room}/invite                  the invite itself
//   POST .../createRoom                           with people in `invite`
//   PUT  .../rooms/{room}/state/m.room.member/{u} with membership "invite"
//
// For those the guard asks Tuwunel who is signed in (whoami), then asks Supabase's message-gate function
// whether that person may invite each one. Only if every answer is yes does the request reach Tuwunel, as
// the exact JSON that was checked. Invites by email (3pid), member events in a new room's initial state, and
// anyone outside this server are refused outright. If the gate can't be reached, nothing is invited.
// Federation is off, so the Matrix client API is the only way an invite can be made.
//
// A broadcast channel is recognised by its power levels, which the app can't change without the channel
// stopping being one: posting needs level 50 or more (events_default). Everyone invited to a channel must
// follow the person inviting them, as well as pass "who can message me", so a channel can't be used to reach
// people who never chose to hear from the inviter. The gate is asked with channel: true.
//
// A voice call's ring comes through here too (RING below): the phone asks for it once its encrypted invitation
// is in the chat, and the push server rings the other person only when the guard says so.
//
// Message content never passes the guard's checks: an invite carries none, and messages themselves are
// end-to-end encrypted and streamed straight through. Nothing here logs a request, a token or a name.
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto'
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises'
import { createServer, request as httpRequest } from 'node:http'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

export const MAX_BODY = 256 * 1024
/// How many people one account can invite in an hour, counting each person in a new room. Far past a
/// person's use; it stops one account from flooding everyone with invites. Counted in memory.
export const INVITES_PER_HOUR = 30
const HOUR = 60 * 60 * 1000
/// Where a phone asks for the other person's phones to ring: `{ room_id, call_id }`. It's under the client API
/// so the caller proves who they are with their Matrix sign-in, but Tuwunel never sees it.
export const RING = '/_matrix/client/unstable/app.totality.ring'
/// Rings one account may ask for in one chat in ten minutes, and in every chat together in an hour, so a call
/// can't be used to pester. Counted in memory. The phone keeps the same count per chat (CallRules).
export const RINGS_PER_CHAT = 5
export const RINGS_PER_HOUR = 30
const RING_WINDOW = 10 * 60 * 1000
const DAY = 24 * HOUR
/// Handing a group over: the invitations into its new rooms that one person can send in a day without them counting
/// against the hour, and how many the guard remembers in all. A group has at most 200 people.
export const MOVES_PER_DAY = 5000
export const MOVES_REMEMBERED = 50_000
const HANDOVER = 'app.totality.handover'
/// To-device types that carry encryption keys and may go to anyone the sender shares a room with.
/// Tuwunel itself only delivers them; they are encrypted or carry nothing a person sees.
export const TO_ANYONE = new Set([
  'm.room.encrypted', 'm.room_key', 'm.room_key_request', 'm.room_key.withheld', 'm.forwarded_room_key',
  'm.secret.request', 'm.secret.send', 'm.dummy',
])
const HANDLE = /^[a-z0-9_]{3,24}$/
const HOP = new Set(['connection', 'keep-alive', 'proxy-connection', 'transfer-encoding', 'upgrade', 'te', 'trailer', 'host', 'content-length'])
/// What a room's events_default must reach for it to be a broadcast channel. Matches ChannelPower.post in the app.
export const CHANNEL_POST_LEVEL = 50
const MEMBERSHIPS_WITHOUT_INVITE = new Set(['join', 'leave', 'ban', 'knock'])

export const DEFAULT_RECEIPT_TTL_MS = 15 * 60 * 1000
export const DEFAULT_MARKER_TTL_MS = 31 * 24 * 60 * 60 * 1000
export const MEMBER_POWER_LEVEL = 50
export const ADMIN_POWER_LEVEL = 75
export const OWNER_POWER_LEVEL = 100
const MAX_PROOF_DEADLINE_SKEW_SECONDS = 300
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
// Rooms made since room version 12 are a 43-character hash with no ":server" part.
const ROOM_ID = /^!(?:[^:\s]+:[^\s]+|[A-Za-z0-9_-]{43})$/
const B64URL = /^[A-Za-z0-9_-]+$/
const GROUP_ROOM_NAME = 'Totality group'
const GROUP_ROOM_TOPIC = 'app.totality.groups.v1'
const OTHER_SHARED_MARKERS = new Set([
  'Totality shared list', 'app.totality.tasks.v1',
  'Totality posts', 'app.totality.social.v1',
  'Totality shared doc', 'app.totality.reader.v1',
  'Totality group channel', 'app.totality.groups.channel.v1',
])

export class Refusal extends Error {
  constructor(status, errcode, message) {
    super(message)
    this.status = status
    this.errcode = errcode
  }
}

/// What a request could do, from its path alone. The path is decoded one segment at a time, as Tuwunel
/// reads it, and a path that would decode differently there is refused.
export function classify(method, url) {
  const raw = url.split('?')[0]
  if (!raw.startsWith('/_matrix/client/')) return { gated: false }
  const segments = raw.split('/').map((s) => {
    let decoded
    try { decoded = decodeURIComponent(s) } catch { throw new Refusal(400, 'M_UNRECOGNIZED', 'Unreadable path.') }
    if (decoded.includes('/') || decoded === '.' || decoded === '..') throw new Refusal(400, 'M_UNRECOGNIZED', 'Unreadable path.')
    return decoded
  })
  const lower = segments.map((s) => s.toLowerCase())
  // Messages straight to someone's devices. Encryption's own types pass; anything else may only go to
  // the sender's own devices, so no one can put prompts in front of a person who hasn't let them in.
  const toDeviceAt = lower.indexOf('sendtodevice')
  if (toDeviceAt >= 0 && method === 'PUT') {
    const type = segments[toDeviceAt + 1] ?? ''
    return TO_ANYONE.has(type) ? { gated: false } : { gated: true, toDevice: type }
  }
  // Power levels that would turn an ordinary room into a channel, after its members were let in.
  const levelsAt = lower.findIndex((s, i) => s === 'state' && lower[i + 1] === 'm.room.power_levels')
  if (levelsAt >= 0 && method === 'PUT') {
    const roomAt = lower.indexOf('rooms')
    return { gated: true, powerLevels: true, room: roomAt >= 0 ? (segments[roomAt + 1] ?? null) : null }
  }
  const createRoom = lower.includes('createroom')
  const invite = lower.includes('invite')
  const stateAt = lower.findIndex((s, i) => s === 'state' && lower[i + 1] === 'm.room.member')
  const member = stateAt >= 0
  if (!createRoom && !invite && !member) return { gated: false }
  if (['GET', 'HEAD', 'OPTIONS'].includes(method)) return { gated: false }
  if (method !== 'POST' && method !== 'PUT') throw new Refusal(405, 'M_UNRECOGNIZED', 'Method not allowed.')
  const roomAt = lower.indexOf('rooms')
  const room = roomAt >= 0 ? (segments[roomAt + 1] ?? null) : null
  return { gated: true, createRoom, invite, member, room, stateKey: member ? (segments[stateAt + 2] ?? '') : null }
}

const postsNeedLevel = (levels) =>
  levels !== null && typeof levels === 'object' && Number(levels.events_default) >= CHANNEL_POST_LEVEL

/// Whether a new room's own settings make it a channel: the power levels it asks for, either way they can be given.
export function createsChannel(body) {
  if (postsNeedLevel(body.power_level_content_override)) return true
  return Array.isArray(body.initial_state) && body.initial_state.some((e) => e.type === 'm.room.power_levels' && postsNeedLevel(e.content))
}

/// The usernames this body would invite. Throws a Refusal for anything that may never be sent.
export function invitees(kind, body, serverName) {
  if (body === null || typeof body !== 'object' || Array.isArray(body)) throw new Refusal(400, 'M_NOT_JSON', 'Expected a JSON object.')
  const ids = []
  if (kind.invite) {
    if ('id_server' in body || 'medium' in body || 'address' in body) throw new Refusal(403, 'M_FORBIDDEN', 'Invites by email are off.')
    ids.push(body.user_id)
  }
  if (kind.createRoom) {
    if (Array.isArray(body.invite_3pid) ? body.invite_3pid.length > 0 : body.invite_3pid !== undefined) {
      throw new Refusal(403, 'M_FORBIDDEN', 'Invites by email are off.')
    }
    if (body.initial_state !== undefined) {
      if (!Array.isArray(body.initial_state)) throw new Refusal(400, 'M_BAD_JSON', 'initial_state must be a list.')
      if (body.initial_state.some((e) => !e || typeof e !== 'object' || e.type === 'm.room.member')) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Members join by invite.')
      }
    }
    if (body.invite !== undefined) {
      if (!Array.isArray(body.invite)) throw new Refusal(400, 'M_BAD_JSON', 'invite must be a list.')
      ids.push(...body.invite)
    }
  }
  if (kind.member) {
    if (body.membership === 'invite') ids.push(kind.stateKey)
    else if (!MEMBERSHIPS_WITHOUT_INVITE.has(body.membership)) throw new Refusal(403, 'M_FORBIDDEN', 'Unknown membership.')
  }
  const names = new Set()
  for (const id of ids) {
    const name = localpart(id, serverName)
    if (!name) throw new Refusal(403, 'M_FORBIDDEN', 'Only Totality usernames can be invited.')
    names.add(name)
  }
  return [...names]
}

export function localpart(id, serverName) {
  if (typeof id !== 'string' || !id.startsWith('@')) return null
  const at = id.indexOf(':')
  if (at < 0 || id.slice(at + 1) !== serverName) return null
  const name = id.slice(1, at)
  return HANDLE.test(name) ? name : null
}

function matrixError(res, status, errcode, error) {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
  res.end(JSON.stringify({ errcode, error }))
}

function forwardHeaders(headers, strip = null) {
  const out = {}
  for (const [k, v] of Object.entries(headers)) if (!HOP.has(k) && (!strip || !strip.has(k))) out[k] = v
  return out
}

function jsonReply(res, status, body) {
  res.writeHead(status, {
    'Content-Type': 'application/json',
    'Cache-Control': 'no-store',
    'Referrer-Policy': 'no-referrer',
    'X-Content-Type-Options': 'nosniff',
  })
  res.end(JSON.stringify(body))
}

function sameSecret(given, expected) {
  if (typeof given !== 'string' || typeof expected !== 'string' || expected.length < 32) return false
  const a = createHash('sha256').update(given).digest()
  const b = createHash('sha256').update(expected).digest()
  return timingSafeEqual(a, b)
}

function sha256Hex(value) {
  return createHash('sha256').update(value).digest('hex')
}

function decodeCanonicalBase64Url(value, expectedBytes) {
  if (typeof value !== 'string' || value.length === 0 || !B64URL.test(value)) return null
  if (value.length % 4 === 1) return null
  let buf
  try {
    buf = Buffer.from(value, 'base64url')
  } catch {
    return null
  }
  if (buf.toString('base64url') !== value) return null
  if (expectedBytes !== undefined && buf.length !== expectedBytes) return null
  return buf
}

function isServerRoomId(roomId, serverName) {
  if (typeof roomId !== 'string' || !ROOM_ID.test(roomId)) return false
  const colon = roomId.indexOf(':')
  // Names no server. Federation is off, so every room Tuwunel knows is its own, and an unknown one isn't found.
  if (colon < 0) return true
  return colon > 1 && roomId.slice(colon + 1) === serverName
}

function findState(events, type, stateKey = '') {
  for (const ev of events) {
    if (ev && typeof ev === 'object' && ev.type === type && (ev.state_key ?? '') === stateKey) return ev
  }
  return null
}

function roomCreators(createEv) {
  const creators = new Set()
  if (typeof createEv?.sender === 'string') creators.add(createEv.sender)
  if (typeof createEv?.content?.creator === 'string') creators.add(createEv.content.creator)
  if (Array.isArray(createEv?.content?.additional_creators)) {
    for (const c of createEv.content.additional_creators) if (typeof c === 'string') creators.add(c)
  }
  return creators
}

function effectivePower(createEv, powerEv, mxid) {
  const versionRaw = String(createEv?.content?.room_version ?? '1')
  const isV12Plus = /^\d+$/.test(versionRaw) && Number(versionRaw) >= 12
  const creators = roomCreators(createEv)
  // Room v12 creators always hold owner power and are omitted from m.room.power_levels.users.
  if (isV12Plus && creators.has(mxid)) return OWNER_POWER_LEVEL
  const users = powerEv?.content?.users
  if (users && typeof users === 'object' && typeof users[mxid] === 'number' && Number.isFinite(users[mxid])) {
    return users[mxid]
  }
  if (!powerEv && creators.has(mxid)) return OWNER_POWER_LEVEL
  const def = powerEv?.content?.users_default
  return typeof def === 'number' && Number.isFinite(def) ? def : 0
}

function inspectGroupRoom(events) {
  const createEv = findState(events, 'm.room.create', '')
  if (!createEv) return { exists: false, isGroup: false, tombstoned: false }
  const tombstoneEv = findState(events, 'm.room.tombstone', '')
  if (tombstoneEv) return { exists: true, isGroup: false, tombstoned: true }
  const name = findState(events, 'm.room.name', '')?.content?.name
  const topic = findState(events, 'm.room.topic', '')?.content?.topic
  const createType = createEv.content?.type
  if (OTHER_SHARED_MARKERS.has(name) || OTHER_SHARED_MARKERS.has(topic)) {
    return { exists: true, isGroup: false, tombstoned: false }
  }
  const isGroup = topic === GROUP_ROOM_TOPIC || name === GROUP_ROOM_NAME ||
    createType === 'app.totality.group' || createType === 'm.space'
  return {
    exists: true,
    isGroup,
    tombstoned: false,
    createEv,
    powerEv: findState(events, 'm.room.power_levels', ''),
    events,
  }
}

/// Extracts whether a Matrix invite claims to come from a group invite link, and its receipt metadata.
function extractLinkInviteClaim(req, body) {
  const headerReceipt = req.headers['x-group-invite-receipt']
  const nested = body?.['app.totality.group_invite'] ?? body?.totality_group_invite
  const hasNested = body !== null && typeof body === 'object' && (
    'app.totality.group_invite' in body || 'totality_group_invite' in body
  )
  const topReceipt = body?.totality_invite_receipt ?? body?.invite_receipt ?? body?.group_invite_receipt ?? body?.receipt
  const hasTopReceipt = body !== null && typeof body === 'object' && (
    'totality_invite_receipt' in body || 'invite_receipt' in body || 'group_invite_receipt' in body || 'receipt' in body
  )
  const rawLinkId = (nested && typeof nested === 'object' ? nested.link_id : undefined) ??
    body?.link_id ?? body?.invite_link_id ?? body?.group_invite_link_id
  const rawRequestId = (nested && typeof nested === 'object' ? nested.request_id : undefined) ?? body?.request_id
  const hasLinkMarker = body !== null && typeof body === 'object' && (
    hasNested || hasTopReceipt || 'link_id' in body || 'invite_link_id' in body ||
    'group_invite_link_id' in body || body.from_link === true || body.via_link === true ||
    headerReceipt !== undefined
  )
  if (!hasLinkMarker) return { claimed: false }
  if (rawLinkId !== undefined && (typeof rawLinkId !== 'string' || !UUID.test(rawLinkId))) {
    return { claimed: true, receipt: null }
  }
  if (rawRequestId !== undefined && (typeof rawRequestId !== 'string' || !UUID.test(rawRequestId))) {
    return { claimed: true, receipt: null }
  }
  const nestedReceipt = nested && typeof nested === 'object' && !Array.isArray(nested) ? nested.receipt : undefined
  if (typeof headerReceipt === 'string' && typeof nestedReceipt === 'string' && headerReceipt !== nestedReceipt) {
    return { claimed: true, receipt: null }
  }
  if (typeof headerReceipt === 'string' && typeof topReceipt === 'string' && headerReceipt !== topReceipt) {
    return { claimed: true, receipt: null }
  }
  const rawReceipt = typeof nestedReceipt === 'string' ? nestedReceipt
    : typeof topReceipt === 'string' ? topReceipt
      : typeof headerReceipt === 'string' ? headerReceipt : null
  return {
    claimed: true,
    receipt: rawReceipt && rawReceipt.length >= 16 ? rawReceipt : null,
    linkId: typeof rawLinkId === 'string' ? rawLinkId : null,
    requestId: typeof rawRequestId === 'string' ? rawRequestId : null,
  }
}

/// Durable JSON store for group invite authority generations, revocations, single-use receipts, and
/// post-purge replay markers. Uses atomic write-then-rename under `dataDir`, matching PushStore.
export class GroupInviteStore {
  constructor(dataDir = null, { clock = Date.now, receiptTtlMs = DEFAULT_RECEIPT_TTL_MS, markerTtlMs = DEFAULT_MARKER_TTL_MS } = {}) {
    this.dir = dataDir || null
    this.file = dataDir ? join(dataDir, 'group-invites.json') : null
    this.clock = clock
    this.receiptTtlMs = receiptTtlMs
    this.markerTtlMs = markerTtlMs
    this.state = {
      version: 1,
      authorities: {},
      revocations: {},
      redemptions: {},
      receiptIndex: {},
      markers: {},
      spentReceipts: {},
      usedChallenges: {},
      linkCounts: {},
    }
    this.loaded = false
    this.dirReady = false
    this.queue = Promise.resolve()
  }

  exclusive(fn) {
    const run = this.queue.then(async () => {
      await this.load()
      return await fn()
    })
    this.queue = run.catch(() => {})
    return run
  }

  async load() {
    if (this.loaded) return
    this.loaded = true
    if (!this.file) return
    try {
      const saved = JSON.parse(await readFile(this.file, 'utf8'))
      if (saved && typeof saved === 'object' && !Array.isArray(saved)) {
        for (const key of ['authorities', 'revocations', 'redemptions', 'receiptIndex', 'markers', 'spentReceipts', 'usedChallenges', 'linkCounts']) {
          if (saved[key] && typeof saved[key] === 'object' && !Array.isArray(saved[key])) {
            this.state[key] = saved[key]
          }
        }
      }
      if (this.#prune(this.clock())) await this.#writeAtomic()
    } catch (error) {
      if (error.code !== 'ENOENT') throw error
    }
  }

  async #writeAtomic() {
    if (!this.file) return
    if (!this.dirReady) {
      await mkdir(this.dir, { recursive: true })
      this.dirReady = true
    }
    const next = `${this.file}.next`
    await writeFile(next, JSON.stringify(this.state), { mode: 0o600 })
    await rename(next, this.file)
  }

  #prune(now) {
    let dirty = false
    for (const [redeemKey, entry] of Object.entries(this.state.redemptions)) {
      const revoked = Boolean(this.state.revocations[entry.linkId])
      if (entry.spentAtMs !== null || entry.expiresAtMs <= now || revoked) {
        const receiptDigest = sha256Hex(entry.receipt)
        if (entry.retainUntilMs > now) {
          this.state.markers[sha256Hex(redeemKey)] = { linkId: entry.linkId, retainUntilMs: entry.retainUntilMs }
          this.state.spentReceipts[receiptDigest] = { linkId: entry.linkId, retainUntilMs: entry.retainUntilMs }
        }
        delete this.state.redemptions[redeemKey]
        delete this.state.receiptIndex[receiptDigest]
        dirty = true
      }
    }
    for (const table of ['markers', 'spentReceipts', 'usedChallenges', 'revocations', 'linkCounts']) {
      for (const [k, entry] of Object.entries(this.state[table])) {
        if (!entry || entry.retainUntilMs <= now) {
          delete this.state[table][k]
          dirty = true
        }
      }
    }
    return dirty
  }

  async purgeExpired(now = this.clock()) {
    return this.exclusive(async () => {
      const dirty = this.#prune(now)
      if (dirty) await this.#writeAtomic()
      return dirty
    })
  }

  async getAuthorityRecord(roomId, mxid) {
    return this.exclusive(async () => {
      const rec = this.state.authorities[`${roomId}\0${mxid}`]
      return rec ? { ...rec } : null
    })
  }

  async isLinkUsable({ linkId, groupRoomId = null, creatorMxid = null, authorityGeneration = null }) {
    return this.exclusive(async () => {
      const now = this.clock()
      const dirty = this.#prune(now)
      if (dirty) await this.#writeAtomic()
      if (this.state.revocations[linkId]) return false
      if (groupRoomId && creatorMxid) {
        const rec = this.state.authorities[`${groupRoomId}\0${creatorMxid}`]
        if (rec && (!rec.active || (authorityGeneration !== null && rec.generation !== authorityGeneration))) {
          return false
        }
      }
      return true
    })
  }

  async syncAuthority({ roomId, mxid, authorized, createEv = null, memberEventId = null, powerEventId = null, historyEvents = null }) {
    return this.exclusive(async () => {
      const now = this.clock()
      const key = `${roomId}\0${mxid}`
      let rec = this.state.authorities[key]
      let dirty = false
      // Check intervening room history when available so departures/demotions between checks permanently
      // advance the authority generation even after re-promotion.
      if (authorized && rec && rec.active && Array.isArray(historyEvents) &&
          (memberEventId !== rec.lastMemberEventId || powerEventId !== rec.lastPowerEventId)) {
        let sawDemotionOrLeave = false
        for (const ev of historyEvents) {
          if (!ev || typeof ev !== 'object') continue
          if (ev.event_id && (ev.event_id === rec.lastMemberEventId || ev.event_id === rec.lastPowerEventId)) break
          if (typeof ev.origin_server_ts === 'number' && ev.origin_server_ts < rec.establishedTs) break
          if (ev.type === 'm.room.tombstone' && (ev.state_key ?? '') === '') { sawDemotionOrLeave = true; break }
          if (ev.type === 'm.room.member' && ev.state_key === mxid && ev.content?.membership !== 'join') {
            sawDemotionOrLeave = true; break
          }
          if (ev.type === 'm.room.power_levels' && (ev.state_key ?? '') === '' &&
              effectivePower(createEv, ev, mxid) < ADMIN_POWER_LEVEL) {
            sawDemotionOrLeave = true; break
          }
        }
        if (sawDemotionOrLeave) {
          rec.generation += 1
          rec.establishedTs = now
          dirty = true
        }
      }
      if (!authorized) {
        if (rec && rec.active) {
          rec.active = false
          rec.generation += 1
          dirty = true
        }
        if (dirty) await this.#writeAtomic()
        return { authorized: false, generation: rec?.generation ?? 1 }
      }
      if (!rec) {
        rec = { generation: 1, active: true, establishedTs: now, lastMemberEventId: memberEventId, lastPowerEventId: powerEventId }
        this.state.authorities[key] = rec
        dirty = true
      } else if (!rec.active) {
        rec.active = true
        rec.establishedTs = now
        rec.lastMemberEventId = memberEventId
        rec.lastPowerEventId = powerEventId
        dirty = true
      } else if (memberEventId !== rec.lastMemberEventId || powerEventId !== rec.lastPowerEventId) {
        rec.lastMemberEventId = memberEventId
        rec.lastPowerEventId = powerEventId
        dirty = true
      }
      if (dirty) await this.#writeAtomic()
      return { authorized: true, generation: rec.generation }
    })
  }

  async invalidateRoom(roomId) {
    return this.exclusive(async () => {
      const prefix = `${roomId}\0`
      let dirty = false
      for (const [key, rec] of Object.entries(this.state.authorities)) {
        if (key.startsWith(prefix) && rec.active) {
          rec.active = false
          rec.generation += 1
          dirty = true
        }
      }
      if (dirty) await this.#writeAtomic()
    })
  }

  async redeem({
    applicantId, applicantMxid, linkId, requestId, challenge, authHash,
    groupRoomId = null, creatorId = null, creatorMxid = null, authorityGeneration = null,
    maxUses = null, expiresAtSec = null,
  }) {
    return this.exclusive(async () => {
      const now = this.clock()
      let dirty = this.#prune(now)
      if (this.state.revocations[linkId]) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      if (groupRoomId && creatorMxid) {
        const authRec = this.state.authorities[`${groupRoomId}\0${creatorMxid}`]
        if (authRec && (!authRec.active || (authorityGeneration !== null && authRec.generation !== authorityGeneration))) {
          if (dirty) await this.#writeAtomic()
          return { ok: false }
        }
      }
      const redeemKey = `${linkId}\0${applicantId}`
      const markerKey = sha256Hex(redeemKey)
      const challengeDigest = sha256Hex(challenge)
      const existing = this.state.redemptions[redeemKey]
      if (existing) {
        const samePayload = existing.spentAtMs === null && existing.expiresAtMs > now &&
          existing.requestId === requestId && existing.challengeDigest === challengeDigest &&
          existing.authHash === authHash && existing.applicantMxid === applicantMxid &&
          (groupRoomId === null || existing.groupRoomId === null || existing.groupRoomId === groupRoomId) &&
          (authorityGeneration === null || existing.authorityGeneration === null || existing.authorityGeneration === authorityGeneration)
        if (dirty) await this.#writeAtomic()
        return samePayload ? { ok: true, receipt: existing.receipt } : { ok: false }
      }
      if (this.state.markers[markerKey] || this.state.usedChallenges[challengeDigest]) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      const countEntry = this.state.linkCounts[linkId]
      if (maxUses !== null && (countEntry?.count ?? 0) >= maxUses) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      const retainUntilMs = expiresAtSec !== null ? Math.max(now + 1000, expiresAtSec * 1000) : now + this.markerTtlMs
      let receiptExpiresAtMs = now + this.receiptTtlMs
      if (expiresAtSec !== null) receiptExpiresAtMs = Math.min(receiptExpiresAtMs, expiresAtSec * 1000)
      if (receiptExpiresAtMs <= now) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      const receipt = randomBytes(24).toString('base64url')
      const receiptDigest = sha256Hex(receipt)
      this.state.redemptions[redeemKey] = {
        linkId,
        applicantId,
        applicantMxid,
        requestId,
        challengeDigest,
        authHash,
        groupRoomId,
        creatorId,
        creatorMxid,
        authorityGeneration,
        receipt,
        createdAtMs: now,
        expiresAtMs: receiptExpiresAtMs,
        retainUntilMs,
        spentAtMs: null,
      }
      this.state.receiptIndex[receiptDigest] = redeemKey
      this.state.usedChallenges[challengeDigest] = { linkId, applicantId, requestId, authHash, retainUntilMs }
      this.state.linkCounts[linkId] = {
        count: (countEntry?.count ?? 0) + 1,
        retainUntilMs: Math.max(countEntry?.retainUntilMs ?? 0, retainUntilMs),
      }
      await this.#writeAtomic()
      return { ok: true, receipt }
    })
  }

  async revoke({ linkId, groupRoomId, actorId, retainUntilMs = null }) {
    return this.exclusive(async () => {
      const now = this.clock()
      this.#prune(now)
      this.state.revocations[linkId] = {
        linkId,
        groupRoomId,
        actorId,
        revokedAtMs: now,
        retainUntilMs: retainUntilMs ?? (now + this.markerTtlMs),
      }
      this.#prune(now)
      await this.#writeAtomic()
      return true
    })
  }

  async inspectReceipt(receipt) {
    return this.exclusive(async () => {
      const now = this.clock()
      const dirty = this.#prune(now)
      if (dirty) await this.#writeAtomic()
      const digest = sha256Hex(receipt)
      if (this.state.spentReceipts[digest]) return { valid: false }
      const redeemKey = this.state.receiptIndex[digest]
      if (!redeemKey) return { valid: false }
      const entry = this.state.redemptions[redeemKey]
      if (!entry || entry.spentAtMs !== null || entry.expiresAtMs <= now || this.state.revocations[entry.linkId]) {
        return { valid: false }
      }
      return { valid: true, entry: { ...entry } }
    })
  }

  async consumeReceipt({ receipt, targetMxid, roomId, linkId = null, requestId = null }) {
    return this.exclusive(async () => {
      const now = this.clock()
      let dirty = this.#prune(now)
      const digest = sha256Hex(receipt)
      if (this.state.spentReceipts[digest]) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      const redeemKey = this.state.receiptIndex[digest]
      if (!redeemKey) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      const entry = this.state.redemptions[redeemKey]
      if (!entry || entry.spentAtMs !== null || entry.expiresAtMs <= now || this.state.revocations[entry.linkId]) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      if (entry.applicantMxid !== targetMxid ||
          (entry.groupRoomId !== null && entry.groupRoomId !== roomId) ||
          (linkId !== null && entry.linkId !== linkId) ||
          (requestId !== null && entry.requestId !== requestId)) {
        if (dirty) await this.#writeAtomic()
        return { ok: false }
      }
      entry.spentAtMs = now
      this.state.markers[sha256Hex(redeemKey)] = { linkId: entry.linkId, retainUntilMs: entry.retainUntilMs }
      this.state.spentReceipts[digest] = { linkId: entry.linkId, retainUntilMs: entry.retainUntilMs }
      delete this.state.redemptions[redeemKey]
      delete this.state.receiptIndex[digest]
      await this.#writeAtomic()
      return { ok: true }
    })
  }
}

/// Resolves a Supabase user UUID to their verified Totality MXID from profiles.
export function liveResolveMxid({ supabaseUrl, serviceKey, serverName, fetcher = fetch, timeoutMs = 8_000 }) {
  const base = supabaseUrl.replace(/\/+$/, '')
  return async (userId) => {
    if (typeof userId !== 'string' || !UUID.test(userId)) return null
    const answer = await fetcher(`${base}/rest/v1/profiles?id=eq.${encodeURIComponent(userId)}&select=handle,mxid`, {
      headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}` },
      signal: AbortSignal.timeout(timeoutMs),
    })
    if (!answer.ok) throw new Error('profile lookup failed')
    const rows = await answer.json()
    if (!Array.isArray(rows) || rows.length === 0) return null
    const row = rows[0]
    const mxid = typeof row?.mxid === 'string' ? row.mxid : null
    const name = localpart(mxid, serverName)
    if (!name) return null
    if (typeof row?.handle === 'string' && row.handle.toLowerCase() !== name) return null
    return mxid
  }
}

/// Asks Supabase's message-gate function. Answers { name: true|false } or throws.
export function liveGate({ url, secret, fetcher = fetch, timeoutMs = 8_000 }) {
  return async (sender, recipients, channel = false) => {
    const answer = await fetcher(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Gate-Secret': secret },
      body: JSON.stringify(channel ? { sender, recipients, channel: true } : { sender, recipients }),
      signal: AbortSignal.timeout(timeoutMs),
    })
    if (!answer.ok) throw new Error('gate refused')
    const { allowed } = await answer.json()
    if (!allowed || typeof allowed !== 'object') throw new Error('gate unreadable')
    return allowed
  }
}

/// Pushers are set through here so each one carries the push gateway's secret in its data, which the
/// homeserver hands back on every notify. The gateway then wakes only for notes that came from a pusher
/// set this way, so nobody outside can make it wake or probe phones (S24).
export const PUSHERS_SET = /^\/_matrix\/client\/(v3|r0)\/pushers\/set$/
/// Reading them back would hand that secret to whoever is signed in, and the app never does.
export const PUSHERS = /^\/+_matrix\/+client\/+[^/]+\/+pushers\/*$/

export function guard({
  upstream,
  serverName,
  gate,
  clock = Date.now,
  pushGate = null,
  groupInviteSecret = null,
  accountDeletionSecret = null,
  matrixAdminToken = null,
  resolveMxid = null,
  dataDir = null,
  receiptTtlMs = DEFAULT_RECEIPT_TTL_MS,
  markerTtlMs = DEFAULT_MARKER_TTL_MS,
  groupInviteStore = null,
  ringPhones = null,
  movesPerDay = MOVES_PER_DAY,
  movesRemembered = MOVES_REMEMBERED,
}) {
  const target = new URL(upstream)
  const store = groupInviteStore ?? new GroupInviteStore(dataDir, { clock, receiptTtlMs, markerTtlMs })
  // Per sender, when each of their invites in the last hour went out.
  const invited = new Map()

  /// Counts these invites against the sender's hour, or refuses them all if they'd go past it.
  function spendInvites(sender, count) {
    const now = clock()
    const recent = (invited.get(sender) ?? []).filter((at) => now - at < HOUR)
    if (recent.length + count > INVITES_PER_HOUR) {
      invited.set(sender, recent)
      throw new Refusal(429, 'M_LIMIT_EXCEEDED', 'Too many invites. Try again later.')
    }
    for (let i = 0; i < count; i++) recent.push(now)
    invited.set(sender, recent)
    // Senders with nothing in the last hour go, so the map stays small.
    if (invited.size > 1000) for (const [name, times] of invited) if (!times.some((at) => now - at < HOUR)) invited.delete(name)
  }

  // Per sender, when they asked for each ring in the last hour, and in which chat.
  const rung = new Map()
  // Each call that rang, by chat, and when. Asked for again, it rings nobody.
  const calledIn = new Map()

  /// Whether this call hasn't rung in this chat yet.
  function isNewCall(room, call) {
    const now = clock()
    for (const [key, at] of calledIn) if (now - at >= HOUR) calledIn.delete(key)
    const key = `${room} ${call}`
    if (calledIn.has(key)) return false
    calledIn.set(key, now)
    return true
  }

  /// Counts this ring against the caller's limits, or refuses it.
  function spendRing(sender, room) {
    const now = clock()
    const recent = (rung.get(sender) ?? []).filter((ring) => now - ring.at < HOUR)
    if (recent.length >= RINGS_PER_HOUR || recent.filter((ring) => ring.room === room && now - ring.at < RING_WINDOW).length >= RINGS_PER_CHAT) {
      rung.set(sender, recent)
      throw new Refusal(429, 'M_LIMIT_EXCEEDED', 'Too many calls. Try again later.')
    }
    recent.push({ at: now, room })
    rung.set(sender, recent)
    if (rung.size > 1000) for (const [name, rings] of rung) if (!rings.some((ring) => now - ring.at < HOUR)) rung.delete(name)
  }

  /// Rings the other person in a chat of two. They ring only if the caller is in the chat with exactly them and
  /// may message them now, which a block on either side ends. Anything short of that gets the same quiet
  /// answer as a ring that went out, so a call can't be used to find out who blocked you.
  async function ring(req, res) {
    if (!ringPhones) throw new Refusal(404, 'M_UNRECOGNIZED', 'Calls are off.')
    if (req.method !== 'POST') throw new Refusal(405, 'M_UNRECOGNIZED', 'Method not allowed.')
    const body = await readJsonObject(req)
    const room = body.room_id
    const call = typeof body.call_id === 'string' ? body.call_id.toLowerCase() : ''
    if (!isServerRoomId(room, serverName) || !UUID.test(call)) throw new Refusal(400, 'M_BAD_JSON', 'Expected a room and a call.')
    const who = await whoami(req)
    if (who.status) {
      res.writeHead(who.status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
      return res.end(who.text)
    }
    const caller = localpart(who.user, serverName)
    if (!caller) throw new Refusal(403, 'M_FORBIDDEN', 'Only Totality accounts can call.')
    spendRing(caller, room)
    // A room the caller isn't in can't be read, and rings nobody.
    const members = await joinedMembers(req, room).catch(() => [])
    const other = members.length === 2 && members.includes(who.user) ? localpart(members.find((id) => id !== who.user), serverName) : null
    if (other) {
      let allowed
      try { allowed = await gate(caller, [other]) } catch { throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.') }
      if (allowed[other] === true && isNewCall(room, call)) ringPhones({ username: other, room, call }).catch(() => {})
    }
    jsonReply(res, 200, {})
  }

  // Handing a group over moves everyone to rooms its new owner made. By sender: when each old room's person was let
  // into its successor without counting, oldest first. Kept in memory, so a restart starts the day again.
  const movedOn = new Map()
  let movesKept = 0

  /// Whether one more move goes uncounted: once a day for each old room and person, with a daily ceiling for the
  /// sender and a hard limit on what's remembered. At either it counts as an ordinary invite.
  function spendMove(sender, key) {
    const now = clock()
    const forget = (name) => {
      const moves = movedOn.get(name)
      if (!moves) return
      for (const [k, at] of moves) {
        if (now - at < DAY) break
        moves.delete(k)
        movesKept--
      }
      if (moves.size === 0) movedOn.delete(name)
    }
    forget(sender)
    if (movesKept >= movesRemembered) for (const name of [...movedOn.keys()]) forget(name)
    const moves = movedOn.get(sender) ?? new Map()
    if (moves.has(key) || moves.size >= movesPerDay || movesKept >= movesRemembered) return false
    moves.set(key, now)
    movesKept++
    movedOn.set(sender, moves)
    return true
  }

  async function clientState(roomId, token, rest = '') {
    const answer = await fetch(new URL(`/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/state${rest}`, target), {
      headers: { Authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(8_000),
    })
    return answer.ok ? await answer.json() : null
  }

  /// Whether this invites someone from an old room to the one replacing it: the inviter made the new room, it names
  /// the old one, both are in the old one now, and the old one's own maker has said, in its state, that the inviter
  /// accepted this very handover, until a date. An admin can write that state too, so who wrote it is what counts.
  /// Anything that can't be checked counts as an ordinary invite.
  async function followsRoom(token, roomId, inviter, invitee) {
    try {
      const old = (await clientState(roomId, token, '/m.room.create'))?.predecessor?.room_id
      if (!isServerRoomId(old, serverName) || old === roomId) return false
      const [now, before] = await Promise.all([clientState(roomId, token), clientState(old, token)])
      if (!Array.isArray(now) || !Array.isArray(before)) return false
      const made = findState(now, 'm.room.create')
      if (made?.sender !== inviter || made.content?.predecessor?.room_id !== old) return false
      const isIn = (mxid) => findState(before, 'm.room.member', mxid)?.content?.membership === 'join'
      const createEv = findState(before, 'm.room.create')
      if (!createEv || !isIn(inviter) || !isIn(invitee)) return false
      const id = made.content[HANDOVER], agreed = findState(before, HANDOVER)
      if (typeof id !== 'string' || !UUID.test(id) || typeof createEv.sender !== 'string') return false
      if (typeof agreed?.content?.expires !== 'number' || agreed.content.expires <= clock()) return false
      if (agreed.sender !== createEv.sender || agreed.content?.heir !== inviter || agreed.content?.id !== id) return false
      return spendMove(inviter, `${old} ${invitee}`)
    } catch {
      return false
    }
  }

  function pass(req, res, body, stripHeaders = null) {
    const headers = forwardHeaders(req.headers, stripHeaders)
    if (body !== undefined) {
      delete headers['content-encoding']
      headers['content-type'] = 'application/json'
      headers['content-length'] = Buffer.byteLength(body)
    } else if (req.headers['content-length'] !== undefined) {
      headers['content-length'] = req.headers['content-length']
    } else if (req.headers['transfer-encoding']) {
      headers['transfer-encoding'] = 'chunked'
    }
    const out = httpRequest({ host: target.hostname, port: target.port, method: req.method, path: req.url, headers }, (up) => {
      res.writeHead(up.statusCode ?? 502, forwardHeaders(up.headers))
      up.pipe(res)
    })
    out.on('error', () => { if (!res.headersSent) matrixError(res, 502, 'M_UNKNOWN', 'The Matrix server is unreachable.'); else res.destroy() })
    req.on('aborted', () => out.destroy())
    if (body !== undefined) out.end(body)
    else req.pipe(out)
  }

  const isValidMatrixToken = (token) =>
    typeof token === 'string' && token.length >= 1 && token.length <= 4096 && !/[\s\x00-\x1f\x7f]/.test(token)

  function extractRequestToken(req) {
    const auth = req.headers.authorization
    if (typeof auth === 'string') {
      const match = /^Bearer\s+(.+)$/i.exec(auth.trim())
      if (match && isValidMatrixToken(match[1])) return match[1]
    }
    const query = new URLSearchParams(req.url.split('?')[1] ?? '')
    const queryToken = query.get('access_token')
    return isValidMatrixToken(queryToken) ? queryToken : null
  }

  async function verifyTokenIdentity(token, expectedMxid) {
    const answer = await fetch(new URL('/_matrix/client/v3/account/whoami', target), {
      headers: { Authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(8_000),
    })
    if (answer.status === 401 || answer.status === 403) return false
    if (!answer.ok) throw new Error('whoami failed')
    const data = await answer.json()
    if (typeof data?.user_id !== 'string') throw new Error('whoami invalid')
    return data.user_id === expectedMxid
  }

  async function fetchClientRoomState(roomId, token) {
    const path = `/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/state`
    const answer = await fetch(new URL(path, target), {
      headers: { Authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(8_000),
    })
    if (answer.status === 401 || answer.status === 403 || answer.status === 404) {
      return { accessible: false, exists: false, isGroup: false, tombstoned: false }
    }
    if (!answer.ok) throw new Error('room state unreadable')
    const events = await answer.json()
    if (!Array.isArray(events)) throw new Error('room state invalid')
    return { accessible: true, ...inspectGroupRoom(events) }
  }

  async function fetchClientRoomHistory(roomId, token, { rec = null, createEv = null, mxid = null, memberEventId = null, powerEventId = null } = {}) {
    const needBackfill = Boolean(
      rec && rec.active && (memberEventId !== rec.lastMemberEventId || powerEventId !== rec.lastPowerEventId),
    )
    const basePath = `/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/messages`
    const collected = []
    let from = null
    const maxPages = needBackfill ? 10 : 1
    for (let page = 0; page < maxPages; page++) {
      const qs = new URLSearchParams({ dir: 'b', limit: '50' })
      if (from) qs.set('from', from)
      const answer = await fetch(new URL(`${basePath}?${qs.toString()}`, target), {
        headers: { Authorization: `Bearer ${token}` },
        signal: AbortSignal.timeout(8_000),
      })
      if (!answer.ok) throw new Error('room history unreadable')
      const data = await answer.json()
      if (!data || !Array.isArray(data.chunk)) throw new Error('room history invalid')
      if (page === 0 && data.chunk.length === 0) throw new Error('room history missing')
      if (data.chunk.length === 0) break
      collected.push(...data.chunk)
      if (!needBackfill) break
      const reachedBoundary = data.chunk.some((ev) =>
        ev && typeof ev === 'object' && (
          (ev.event_id && (ev.event_id === rec.lastMemberEventId || ev.event_id === rec.lastPowerEventId)) ||
          (typeof ev.origin_server_ts === 'number' && ev.origin_server_ts < rec.establishedTs) ||
          (ev.type === 'm.room.tombstone' && (ev.state_key ?? '') === '') ||
          (mxid && ev.type === 'm.room.member' && ev.state_key === mxid && ev.content?.membership !== 'join') ||
          (mxid && ev.type === 'm.room.power_levels' && (ev.state_key ?? '') === '' && effectivePower(createEv, ev, mxid) < ADMIN_POWER_LEVEL)
        ),
      )
      if (reachedBoundary || typeof data.end !== 'string' || data.end.length === 0) break
      from = data.end
      if (page === maxPages - 1) throw new Error('room history incomplete')
    }
    return collected
  }

  async function checkGroupAdmin(roomId, mxid, token, roomInfo = null, { invalidateOwnOnInaccessible = false } = {}) {
    const info = roomInfo ?? await fetchClientRoomState(roomId, token)
    if (!info.accessible) {
      if (invalidateOwnOnInaccessible) {
        await store.syncAuthority({ roomId, mxid, authorized: false })
      }
      return { ok: false, generation: null, info }
    }
    if (!info.exists || !info.isGroup) {
      await store.invalidateRoom(roomId)
      return { ok: false, generation: null, info }
    }
    const memberEv = findState(info.events, 'm.room.member', mxid)
    const joined = memberEv?.content?.membership === 'join'
    const power = effectivePower(info.createEv, info.powerEv, mxid)
    const currentlyAuthorized = joined && power >= ADMIN_POWER_LEVEL
    const powerEventId = info.powerEv?.event_id ?? null
    const memberEventId = memberEv?.event_id ?? null
    const prevRec = currentlyAuthorized ? await store.getAuthorityRecord(roomId, mxid) : null
    const historyEvents = currentlyAuthorized
      ? await fetchClientRoomHistory(roomId, token, {
          rec: prevRec,
          createEv: info.createEv,
          mxid,
          memberEventId,
          powerEventId,
        })
      : null
    const synced = await store.syncAuthority({
      roomId,
      mxid,
      authorized: currentlyAuthorized,
      createEv: info.createEv,
      memberEventId,
      powerEventId,
      historyEvents,
    })
    return { ok: synced.authorized, generation: synced.generation, info }
  }

  function applicantEligibility(info, mxid) {
    const memberEv = findState(info.events, 'm.room.member', mxid)
    const membership = memberEv?.content?.membership
    return membership !== 'ban' && membership !== 'join'
  }

  async function readJsonObject(req) {
    const encoding = (req.headers['content-encoding'] ?? 'identity').toLowerCase()
    if (encoding !== 'identity') throw new Refusal(415, 'M_UNRECOGNIZED', 'Send this uncompressed.')
    const text = await readBody(req)
    let body
    try { body = JSON.parse(text) } catch { throw new Refusal(400, 'M_NOT_JSON', 'Expected JSON.') }
    if (body === null || typeof body !== 'object' || Array.isArray(body)) {
      throw new Refusal(400, 'M_BAD_JSON', 'Expected a JSON object.')
    }
    return body
  }

  async function handleGroupInviteEndpoint(req, res, path) {
    if (!groupInviteSecret || groupInviteSecret.length < 32) return jsonReply(res, 503, { error: 'unavailable' })
    if (req.method !== 'POST') return jsonReply(res, 405, { error: 'method_not_allowed' })
    if (!sameSecret(req.headers['x-gate-secret'], groupInviteSecret)) return jsonReply(res, 401, { error: 'unauthorized' })
    if (path !== '/group-invites/authority' && path !== '/group-invites/creator-authority' &&
        path !== '/group-invites/link-status' && path !== '/group-invites/redeem' &&
        path !== '/group-invites/revoke') {
      return jsonReply(res, 404, { error: 'not_found' })
    }
    let body
    try {
      body = await readJsonObject(req)
    } catch (error) {
      if (error instanceof Refusal) return jsonReply(res, error.status, { error: 'invalid_request' })
      throw error
    }

    // Edge (trusted through the shared secret) sends the Matrix IDs it derived from each profile, so this
    // server needs no Supabase service key. A configured resolver, used in tests, takes precedence.
    const given = new Map()
    for (const [idKey, mxidKey] of [['userId', 'userMxid'], ['creatorId', 'creatorMxid'], ['applicantId', 'applicantMxid'], ['actorId', 'actorMxid'], ['callerId', 'callerMxid']]) {
      const id = body[idKey]
      const mxid = body[mxidKey]
      if (typeof id === 'string' && typeof mxid === 'string' && localpart(mxid, serverName)) given.set(id.toLowerCase(), mxid)
    }
    const resolve = typeof resolveMxid === 'function'
      ? resolveMxid
      : async (id) => {
          const mxid = typeof id === 'string' ? given.get(id.toLowerCase()) : undefined
          if (!mxid) throw new Refusal(503)
          return mxid
        }

    if (path === '/group-invites/authority') {
      const { userId, groupRoomId, expectedAuthorityGeneration, matrixToken } = body
      if (typeof userId !== 'string' || !UUID.test(userId) || !isServerRoomId(groupRoomId, serverName) ||
          !isValidMatrixToken(matrixToken)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      if (expectedAuthorityGeneration !== undefined &&
          (typeof expectedAuthorityGeneration !== 'number' || !Number.isSafeInteger(expectedAuthorityGeneration) || expectedAuthorityGeneration < 0)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      try {
        const mxid = await resolve(userId)
        if (!localpart(mxid, serverName)) return jsonReply(res, 200, { allowed: false })
        if (!(await verifyTokenIdentity(matrixToken, mxid))) return jsonReply(res, 200, { allowed: false })
        const check = await checkGroupAdmin(groupRoomId, mxid, matrixToken, null, { invalidateOwnOnInaccessible: true })
        if (!check.ok) return jsonReply(res, 200, { allowed: false })
        if (expectedAuthorityGeneration !== undefined && expectedAuthorityGeneration !== check.generation) {
          return jsonReply(res, 200, { allowed: false, authorityGeneration: check.generation })
        }
        return jsonReply(res, 200, { allowed: true, authorityGeneration: check.generation })
      } catch {
        return jsonReply(res, 503, { error: 'unavailable' })
      }
    }

    if (path === '/group-invites/creator-authority') {
      const { creatorId, groupRoomId, authorityGeneration, matrixToken, callerId } = body
      if (typeof creatorId !== 'string' || !UUID.test(creatorId) || !isServerRoomId(groupRoomId, serverName) ||
          typeof authorityGeneration !== 'number' || !Number.isSafeInteger(authorityGeneration) || authorityGeneration < 0 ||
          !isValidMatrixToken(matrixToken) ||
          (callerId !== undefined && (typeof callerId !== 'string' || !UUID.test(callerId)))) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      try {
        const creatorMxid = await resolve(creatorId)
        if (!localpart(creatorMxid, serverName)) return jsonReply(res, 200, { valid: false })
        const callerMxid = callerId !== undefined ? await resolve(callerId) : creatorMxid
        if (!localpart(callerMxid, serverName)) return jsonReply(res, 200, { valid: false })
        if (!(await verifyTokenIdentity(matrixToken, callerMxid))) return jsonReply(res, 200, { valid: false })
        const roomInfo = await fetchClientRoomState(groupRoomId, matrixToken)
        if (!roomInfo.accessible) {
          if (callerMxid === creatorMxid) {
            await store.syncAuthority({ roomId: groupRoomId, mxid: creatorMxid, authorized: false })
          }
          return jsonReply(res, 200, { valid: false })
        }
        if (!roomInfo.exists || !roomInfo.isGroup) {
          await store.invalidateRoom(groupRoomId)
          return jsonReply(res, 200, { valid: false })
        }
        if (callerMxid !== creatorMxid) {
          const callerCheck = await checkGroupAdmin(groupRoomId, callerMxid, matrixToken, roomInfo)
          if (!callerCheck.ok) return jsonReply(res, 200, { valid: false })
        }
        const check = await checkGroupAdmin(groupRoomId, creatorMxid, matrixToken, roomInfo)
        return jsonReply(res, 200, { valid: check.ok && check.generation === authorityGeneration })
      } catch {
        return jsonReply(res, 503, { error: 'unavailable' })
      }
    }

    if (path === '/group-invites/link-status') {
      const { linkId, groupRoomId, creatorId, authorityGeneration } = body
      if (typeof linkId !== 'string' || !UUID.test(linkId) ||
          !isServerRoomId(groupRoomId, serverName) ||
          typeof creatorId !== 'string' || !UUID.test(creatorId) ||
          typeof authorityGeneration !== 'number' || !Number.isSafeInteger(authorityGeneration) || authorityGeneration < 0) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      try {
        const creatorMxid = await resolve(creatorId)
        if (!localpart(creatorMxid, serverName)) return jsonReply(res, 200, { usable: false })
        const usable = await store.isLinkUsable({
          linkId: linkId.toLowerCase(),
          groupRoomId,
          creatorMxid,
          authorityGeneration,
        })
        return jsonReply(res, 200, { usable })
      } catch {
        return jsonReply(res, 503, { error: 'unavailable' })
      }
    }

    if (path === '/group-invites/redeem') {
      const {
        applicantId, linkId, requestId, challenge, authHash, proofDeadlineSec,
        groupRoomId, creatorId, authorityGeneration, maxUses, expiresAtSec,
      } = body
      if (typeof applicantId !== 'string' || !UUID.test(applicantId) ||
          typeof linkId !== 'string' || !UUID.test(linkId) ||
          typeof requestId !== 'string' || !UUID.test(requestId) ||
          typeof challenge !== 'string' || challenge.length < 16 || challenge.length > 256 ||
          !decodeCanonicalBase64Url(authHash, 32) ||
          typeof proofDeadlineSec !== 'number' || !Number.isSafeInteger(proofDeadlineSec)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      if (groupRoomId !== undefined && !isServerRoomId(groupRoomId, serverName)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      if (creatorId !== undefined && (typeof creatorId !== 'string' || !UUID.test(creatorId))) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      if (authorityGeneration !== undefined &&
          (typeof authorityGeneration !== 'number' || !Number.isSafeInteger(authorityGeneration) || authorityGeneration < 0)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      if (maxUses !== undefined && (typeof maxUses !== 'number' || !Number.isSafeInteger(maxUses) || maxUses < 1 || maxUses > 1000)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }
      if (expiresAtSec !== undefined && (typeof expiresAtSec !== 'number' || !Number.isSafeInteger(expiresAtSec) || expiresAtSec <= 0)) {
        return jsonReply(res, 400, { error: 'invalid_request' })
      }

      const nowSec = Math.floor(clock() / 1000)
      if (proofDeadlineSec <= nowSec || proofDeadlineSec > nowSec + MAX_PROOF_DEADLINE_SKEW_SECONDS) {
        return jsonReply(res, 200, { ok: false })
      }
      if (expiresAtSec !== undefined && expiresAtSec <= nowSec) {
        return jsonReply(res, 200, { ok: false })
      }
      if (creatorId !== undefined && creatorId.toLowerCase() === applicantId.toLowerCase()) {
        return jsonReply(res, 200, { ok: false })
      }

      try {
        const applicantMxid = await resolve(applicantId)
        if (!localpart(applicantMxid, serverName)) return jsonReply(res, 200, { ok: false })

        let creatorMxid = null
        if (creatorId !== undefined) {
          creatorMxid = await resolve(creatorId)
          if (!localpart(creatorMxid, serverName)) return jsonReply(res, 200, { ok: false })
        }

        const result = await store.redeem({
          applicantId: applicantId.toLowerCase(),
          applicantMxid,
          linkId: linkId.toLowerCase(),
          requestId: requestId.toLowerCase(),
          challenge,
          authHash,
          groupRoomId: groupRoomId ?? null,
          creatorId: creatorId ? creatorId.toLowerCase() : null,
          creatorMxid,
          authorityGeneration: authorityGeneration ?? null,
          maxUses: maxUses ?? null,
          expiresAtSec: expiresAtSec ?? null,
        })
        return jsonReply(res, 200, result.ok ? { ok: true, receipt: result.receipt } : { ok: false })
      } catch {
        return jsonReply(res, 503, { error: 'unavailable' })
      }
    }

    // /group-invites/revoke
    const { linkId, groupRoomId, actorId, matrixToken } = body
    if (typeof linkId !== 'string' || !UUID.test(linkId) || !isServerRoomId(groupRoomId, serverName) ||
        typeof actorId !== 'string' || !UUID.test(actorId) || !isValidMatrixToken(matrixToken)) {
      return jsonReply(res, 400, { error: 'invalid_request' })
    }
    try {
      const actorMxid = await resolve(actorId)
      if (!localpart(actorMxid, serverName)) return jsonReply(res, 200, { acknowledged: false })
      if (!(await verifyTokenIdentity(matrixToken, actorMxid))) return jsonReply(res, 200, { acknowledged: false })
      const check = await checkGroupAdmin(groupRoomId, actorMxid, matrixToken, null, { invalidateOwnOnInaccessible: true })
      if (!check.ok) return jsonReply(res, 200, { acknowledged: false })
      await store.revoke({
        linkId: linkId.toLowerCase(),
        groupRoomId,
        actorId: actorId.toLowerCase(),
      })
      return jsonReply(res, 200, { acknowledged: true })
    } catch {
      return jsonReply(res, 503, { error: 'unavailable' })
    }
  }

  /// Whether an existing room is a channel, from its power levels as the sender sees them. A room the sender
  /// can't read, or one without power levels, isn't one: Tuwunel refuses an invite from outside the room anyway.
  async function roomIsChannel(req, room) {
    if (!room) return false
    const query = new URLSearchParams(req.url.split('?')[1] ?? '')
    const token = query.get('access_token')
    const path = `/_matrix/client/v3/rooms/${encodeURIComponent(room)}/state/m.room.power_levels` + (token ? `?access_token=${encodeURIComponent(token)}` : '')
    const headers = {}
    if (req.headers.authorization) headers.authorization = req.headers.authorization
    const answer = await fetch(new URL(path, target), { headers, signal: AbortSignal.timeout(8_000) })
    if (answer.status === 404 || answer.status === 403) return false
    if (!answer.ok) throw new Error('power levels unreadable')
    return postsNeedLevel(await answer.json())
  }

  /// Raising the level posts need turns a room into a channel, which only followers may be in. Everyone
  /// already joined is checked as if they were being invited to a channel now.
  async function becomingChannel(req, res, room, body) {
    const checked = JSON.stringify(body)
    let already
    try {
      if (!postsNeedLevel(body)) return pass(req, res, checked)
      already = await roomIsChannel(req, room)
    } catch { throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.') }
    if (already) return pass(req, res, checked)
    const who = await whoami(req)
    if (who.status) {
      res.writeHead(who.status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
      return res.end(who.text)
    }
    const sender = localpart(who.user, serverName)
    if (!sender) throw new Refusal(403, 'M_FORBIDDEN', 'Only Totality accounts can make channels.')
    let names, allowed
    try {
      names = (await joinedMembers(req, room)).map((id) => localpart(id, serverName)).filter((n) => n && n !== sender)
      allowed = names.length ? await gate(sender, names, true) : {}
    } catch { throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.') }
    if (!names.every((n) => allowed[n] === true)) {
      throw new Refusal(403, 'M_FORBIDDEN', 'Only people who follow you can be in a channel.')
    }
    pass(req, res, checked)
  }

  async function joinedMembers(req, room) {
    const query = new URLSearchParams(req.url.split('?')[1] ?? '')
    const token = query.get('access_token')
    const path = `/_matrix/client/v3/rooms/${encodeURIComponent(room)}/joined_members` + (token ? `?access_token=${encodeURIComponent(token)}` : '')
    const headers = {}
    if (req.headers.authorization) headers.authorization = req.headers.authorization
    const answer = await fetch(new URL(path, target), { headers, signal: AbortSignal.timeout(8_000) })
    if (!answer.ok) throw new Error('members unreadable')
    return Object.keys((await answer.json()).joined ?? {})
  }

  /// A to-device message of any other type goes through only when every recipient is the sender.
  async function toOwnDevices(req, res, body) {
    const messages = body?.messages
    if (messages === null || typeof messages !== 'object' || Array.isArray(messages)) throw new Refusal(400, 'M_BAD_JSON', 'Expected messages.')
    const who = await whoami(req)
    if (who.status) {
      res.writeHead(who.status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
      return res.end(who.text)
    }
    if (!Object.keys(messages).every((user) => user === who.user)) {
      throw new Refusal(403, 'M_FORBIDDEN', 'This kind of message can only go to your own devices.')
    }
    pass(req, res, JSON.stringify(body))
  }

  async function whoami(req) {
    const query = new URLSearchParams(req.url.split('?')[1] ?? '')
    const token = query.get('access_token')
    const path = '/_matrix/client/v3/account/whoami' + (token ? `?access_token=${encodeURIComponent(token)}` : '')
    const headers = {}
    if (req.headers.authorization) headers.authorization = req.headers.authorization
    const answer = await fetch(new URL(path, target), { headers, signal: AbortSignal.timeout(8_000) })
    const text = await answer.text()
    if (!answer.ok) return { status: answer.status, text }
    return { user: JSON.parse(text).user_id }
  }

  function readBody(req) {
    return new Promise((resolve, reject) => {
      const chunks = []
      let size = 0
      req.on('data', (c) => {
        size += c.length
        if (size > MAX_BODY) { reject(new Refusal(413, 'M_TOO_LARGE', 'Too large.')); req.destroy() } else chunks.push(c)
      })
      req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')))
      req.on('error', reject)
    })
  }

  async function stampPusher(req, res) {
    const encoding = (req.headers['content-encoding'] ?? 'identity').toLowerCase()
    if (encoding !== 'identity') throw new Refusal(415, 'M_UNRECOGNIZED', 'Send this uncompressed.')
    let body
    try { body = JSON.parse(await readBody(req)) } catch (error) {
      if (error instanceof Refusal) throw error
      throw new Refusal(400, 'M_NOT_JSON', 'Expected JSON.')
    }
    if (body === null || typeof body !== 'object' || Array.isArray(body)) throw new Refusal(400, 'M_BAD_JSON', 'Expected an object.')
    // Removing a pusher (kind null) needs nothing added. Any other kind gets the secret, replacing
    // whatever the client put there.
    if (body.kind !== null && body.kind !== undefined) {
      const data = body.data !== null && typeof body.data === 'object' && !Array.isArray(body.data) ? body.data : {}
      // The homeserver sends the secret to this address, so it's only ever our own gateway.
      if (data.url !== `https://${serverName}/_matrix/push/v1/notify`) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Pushes go through Totality only.')
      }
      body.data = { ...data, totality_gate: pushGate }
    }
    pass(req, res, JSON.stringify(body))
  }

  async function gated(req, res, kind) {
    const encoding = (req.headers['content-encoding'] ?? 'identity').toLowerCase()
    if (encoding !== 'identity') throw new Refusal(415, 'M_UNRECOGNIZED', 'Send this uncompressed.')
    const text = await readBody(req)
    let body
    try { body = JSON.parse(text) } catch { throw new Refusal(400, 'M_NOT_JSON', 'Expected JSON.') }
    if (kind.toDevice !== undefined) return toOwnDevices(req, res, body)
    if (kind.powerLevels) return becomingChannel(req, res, kind.room, body)
    const names = invitees(kind, body, serverName)
    // The body Tuwunel gets is the one checked, written out again, so no trick in the original survives.
    const checked = JSON.stringify(body)
    if (names.length === 0) return pass(req, res, checked)
    const who = await whoami(req)
    if (who.status) {
      res.writeHead(who.status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
      return res.end(who.text)
    }
    const sender = localpart(who.user, serverName)
    if (!sender) throw new Refusal(403, 'M_FORBIDDEN', 'Only Totality accounts can invite.')
    const linkClaim = extractLinkInviteClaim(req, body)
    if (linkClaim.claimed) {
      if (kind.createRoom || !kind.room || names.length !== 1 || !linkClaim.receipt) {
        throw new Refusal(403, 'M_FORBIDDEN', 'A valid group invite receipt is required.')
      }
      const reqToken = extractRequestToken(req)
      if (!reqToken) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Only group admins can send link invites.')
      }
      const targetMxid = `@${names[0]}:${serverName}`
      let roomInfo
      try {
        roomInfo = await fetchClientRoomState(kind.room, reqToken)
      } catch {
        throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.')
      }
      if (!roomInfo.accessible) {
        await store.syncAuthority({ roomId: kind.room, mxid: who.user, authorized: false })
        throw new Refusal(403, 'M_FORBIDDEN', 'Only group admins can send link invites.')
      }
      if (!roomInfo.exists || !roomInfo.isGroup) {
        await store.invalidateRoom(kind.room)
        throw new Refusal(403, 'M_FORBIDDEN', 'Group invite links only work for group rooms.')
      }
      let senderCheck
      try {
        senderCheck = await checkGroupAdmin(kind.room, who.user, reqToken, roomInfo)
      } catch {
        throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.')
      }
      if (!senderCheck.ok) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Only group admins can send link invites.')
      }
      if (!applicantEligibility(roomInfo, targetMxid)) {
        throw new Refusal(403, 'M_FORBIDDEN', 'This person cannot be invited to the group.')
      }
      // People keep their level after leaving. A link only ever makes members, so more than a Member's must be lowered
      // first. A former Member's own level is let through: apps from before custom roles never clear it.
      if (effectivePower(roomInfo.createEv, roomInfo.powerEv, targetMxid) > MEMBER_POWER_LEVEL) {
        throw new Refusal(403, 'M_FORBIDDEN', "This person still has more than a member's level. Lower it before inviting them.")
      }
      const inspected = await store.inspectReceipt(linkClaim.receipt)
      if (!inspected.valid) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Invite receipt is invalid, expired, or already used.')
      }
      const entry = inspected.entry
      if (entry.applicantMxid !== targetMxid ||
          (entry.groupRoomId !== null && entry.groupRoomId !== kind.room) ||
          (linkClaim.linkId !== null && entry.linkId !== linkClaim.linkId.toLowerCase()) ||
          (linkClaim.requestId !== null && entry.requestId !== linkClaim.requestId.toLowerCase())) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Invite receipt does not match this invite.')
      }
      if (entry.creatorMxid && entry.authorityGeneration !== null) {
        let creatorCheck
        try {
          creatorCheck = await checkGroupAdmin(kind.room, entry.creatorMxid, reqToken, roomInfo)
        } catch {
          throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.')
        }
        if (!creatorCheck.ok || creatorCheck.generation !== entry.authorityGeneration) {
          throw new Refusal(403, 'M_FORBIDDEN', 'Invite link authority is no longer valid.')
        }
      }
    }
    const token = !kind.createRoom && names.length === 1 && !linkClaim.claimed && isServerRoomId(kind.room, serverName) ? extractRequestToken(req) : null
    if (!token || !await followsRoom(token, kind.room, who.user, `@${names[0]}:${serverName}`)) spendInvites(sender, names.length)
    let channel
    try {
      channel = kind.createRoom ? createsChannel(body) : await roomIsChannel(req, kind.room)
    } catch { throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.') }
    let allowed
    try { allowed = await gate(sender, names, channel) } catch { throw new Refusal(503, 'M_UNKNOWN', 'Try again in a moment.') }
    if (!names.every((n) => allowed[n] === true)) {
      throw new Refusal(403, 'M_FORBIDDEN', channel
        ? 'You can only invite people who follow you to a channel.'
        : 'Who can message them does not include you. Send a message request.')
    }
    if (linkClaim.claimed) {
      const targetMxid = `@${names[0]}:${serverName}`
      const consumed = await store.consumeReceipt({
        receipt: linkClaim.receipt,
        targetMxid,
        roomId: kind.room,
        linkId: linkClaim.linkId ? linkClaim.linkId.toLowerCase() : null,
        requestId: linkClaim.requestId ? linkClaim.requestId.toLowerCase() : null,
      })
      if (!consumed.ok) {
        throw new Refusal(403, 'M_FORBIDDEN', 'Invite receipt is invalid, expired, or already used.')
      }
      return pass(req, res, checked, new Set(['x-group-invite-receipt']))
    }
    pass(req, res, checked)
  }

  async function handleAccountDeletionEndpoint(req, res, decodedPath) {
    if (!accountDeletionSecret || accountDeletionSecret.length < 32 || !matrixAdminToken) {
      return jsonReply(res, 404, { error: 'not_found' })
    }
    const auth = req.headers.authorization ?? ''
    const token = auth.startsWith('Bearer ') ? auth.slice(7) : ''
    if (!token || !sameSecret(token, accountDeletionSecret)) {
      return jsonReply(res, 401, { error: 'unauthorized' })
    }
    const ownedMatch = /^\/internal\/account-deletion\/owned-groups\/([^/]+)$/.exec(decodedPath)
    if (ownedMatch) {
      if (req.method !== 'GET') return jsonReply(res, 405, { error: 'method_not_allowed' })
      const mxid = ownedMatch[1]
      if (!localpart(mxid, serverName)) return jsonReply(res, 400, { error: 'invalid_mxid' })
      try {
        const headers = { Authorization: `Bearer ${matrixAdminToken}` }
        const roomsRes = await fetch(new URL(`/_synapse/admin/v1/users/${encodeURIComponent(mxid)}/joined_rooms`, target), {
          headers, signal: AbortSignal.timeout(10_000),
        })
        if (!roomsRes.ok) return jsonReply(res, 503, { error: 'matrix_unavailable' })
        const roomsData = await roomsRes.json()
        if (!Array.isArray(roomsData?.joined_rooms)) return jsonReply(res, 503, { error: 'matrix_unavailable' })
        const owned = []
        for (const roomId of roomsData.joined_rooms) {
          if (typeof roomId !== 'string') continue
          const stateRes = await fetch(new URL(`/_synapse/admin/v1/rooms/${encodeURIComponent(roomId)}/state`, target), {
            headers, signal: AbortSignal.timeout(10_000),
          })
          if (!stateRes.ok) return jsonReply(res, 503, { error: 'matrix_unavailable' })
          const stateData = await stateRes.json()
          const events = Array.isArray(stateData?.state) ? stateData.state : null
          if (!events) return jsonReply(res, 503, { error: 'matrix_unavailable' })
          const info = inspectGroupRoom(events)
          if (!info.isGroup) continue
          if (effectivePower(info.createEv, info.powerEv, mxid) >= OWNER_POWER_LEVEL) {
            const name = findState(events, 'm.room.name', '')?.content?.name
            owned.push({ roomId, ...(typeof name === 'string' ? { name } : {}) })
          }
        }
        return jsonReply(res, 200, { ok: true, store: 'matrix', mxid, owned })
      } catch {
        return jsonReply(res, 503, { error: 'matrix_unavailable' })
      }
    }
    const deactivateMatch = /^\/internal\/account-deletion\/deactivate\/([^/]+)$/.exec(decodedPath)
    if (deactivateMatch) {
      if (req.method !== 'POST') return jsonReply(res, 405, { error: 'method_not_allowed' })
      const mxid = deactivateMatch[1]
      if (!localpart(mxid, serverName)) return jsonReply(res, 400, { error: 'invalid_mxid' })
      try {
        const resUpstream = await fetch(new URL(`/_synapse/admin/v1/deactivate/${encodeURIComponent(mxid)}`, target), {
          method: 'POST',
          headers: { Authorization: `Bearer ${matrixAdminToken}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ erase: true }),
          signal: AbortSignal.timeout(15_000),
        })
        // A retry can find an account deactivated by the previous claim.
        // A failed POST needs independent confirmation from the read endpoint.
        // Read back the account state so we never rely on Synapse-only `id_server_unbind_result`.
        const body = await resUpstream.json().catch(() => null)
        let confirmed = resUpstream.ok && (body?.deactivated === true || body?.id_server_unbind_result === 'success')
        if (!confirmed) {
          const checkRes = await fetch(new URL(`/_synapse/admin/v2/users/${encodeURIComponent(mxid)}`, target), {
            headers: { Authorization: `Bearer ${matrixAdminToken}` },
            signal: AbortSignal.timeout(10_000),
          })
          const userData = checkRes.ok ? await checkRes.json().catch(() => null) : null
          confirmed = userData?.deactivated === true
        }
        if (!confirmed) {
          return jsonReply(res, 503, { error: 'matrix_deactivate_unconfirmed' })
        }
        return jsonReply(res, 200, { deleted: true, store: 'matrix', mxid })
      } catch {
        return jsonReply(res, 503, { error: 'matrix_deactivate_failed' })
      }
    }
    return jsonReply(res, 404, { error: 'not_found' })
  }

  return async (req, res) => {
    try {
      const rawPath = req.url.split('?')[0]
      let decodedPath = rawPath
      try { decodedPath = decodeURIComponent(rawPath) } catch { decodedPath = rawPath }
      if (decodedPath.startsWith('/internal/account-deletion/')) {
        return await handleAccountDeletionEndpoint(req, res, decodedPath)
      }
      if (decodedPath === '/group-invites' || decodedPath.startsWith('/group-invites/')) {
        return await handleGroupInviteEndpoint(req, res, rawPath)
      }
      if (pushGate && req.method === 'POST' && PUSHERS_SET.test(rawPath)) return await stampPusher(req, res)
      if (rawPath === RING) return await ring(req, res)
      if (pushGate && PUSHERS.test(decodedPath)) throw new Refusal(403, 'M_FORBIDDEN', 'Not available.')
      const kind = classify(req.method, req.url)
      if (!kind.gated) return pass(req, res)
      await gated(req, res, kind)
    } catch (error) {
      if (res.headersSent) return res.destroy()
      if (error instanceof Refusal) return matrixError(res, error.status, error.errcode, error.message)
      matrixError(res, 500, 'M_UNKNOWN', 'Something went wrong.')
    }
  }
}

export function deletionKey(secret, warn = console.warn) {
  if (secret && secret.length >= 32) return secret
  warn('Account deletion is off. ACCOUNT_DELETION_SECRET needs at least 32 characters.')
  return null
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const {
    SUPABASE_URL,
    SUPABASE_SERVICE_ROLE_KEY = '',
    MESSAGE_GATE_SECRET,
    PUSH_GATE_SECRET,
    CALL_PUSH_SECRET = '',
    PUSH_URL = 'http://push:8080',
    GROUP_INVITE_GUARD_SECRET = '',
    GROUP_INVITE_GUARD_DATA_DIR = '',
    ACCOUNT_DELETION_SECRET = '',
    MATRIX_ADMIN_TOKEN = '',
    UPSTREAM = 'http://tuwunel:8008',
    SERVER_NAME = 'usetotality.com',
  } = process.env
  if (!SUPABASE_URL || !MESSAGE_GATE_SECRET || MESSAGE_GATE_SECRET.length < 32) {
    throw new Error('SUPABASE_URL and MESSAGE_GATE_SECRET (32+ characters) are needed')
  }
  const gate = liveGate({ url: `${SUPABASE_URL}/functions/v1/message-gate`, secret: MESSAGE_GATE_SECRET })
  if (PUSH_GATE_SECRET !== undefined && PUSH_GATE_SECRET.length < 32) throw new Error('PUSH_GATE_SECRET needs 32+ characters')
  if (GROUP_INVITE_GUARD_SECRET && GROUP_INVITE_GUARD_SECRET.length < 32) {
    throw new Error('GROUP_INVITE_GUARD_SECRET needs 32+ characters')
  }
  if (CALL_PUSH_SECRET && CALL_PUSH_SECRET.length < 32) throw new Error('CALL_PUSH_SECRET needs 32+ characters')
  const ringPhones = CALL_PUSH_SECRET
    ? (call) => fetch(`${PUSH_URL}/push/call`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${CALL_PUSH_SECRET}`, 'Content-Type': 'application/json' },
        body: JSON.stringify(call),
        signal: AbortSignal.timeout(5_000),
      })
    : null
  const resolveMxid = SUPABASE_SERVICE_ROLE_KEY
    ? liveResolveMxid({ supabaseUrl: SUPABASE_URL, serviceKey: SUPABASE_SERVICE_ROLE_KEY, serverName: SERVER_NAME })
    : null
  const handler = guard({
    upstream: UPSTREAM,
    serverName: SERVER_NAME,
    gate,
    pushGate: PUSH_GATE_SECRET || null,
    groupInviteSecret: GROUP_INVITE_GUARD_SECRET || null,
    accountDeletionSecret: deletionKey(ACCOUNT_DELETION_SECRET),
    matrixAdminToken: MATRIX_ADMIN_TOKEN || null,
    resolveMxid,
    dataDir: GROUP_INVITE_GUARD_DATA_DIR || null,
    ringPhones,
  })
  // How many requests were refused since it started, for the alerts service. Counts only: never who or what.
  const refusals = { refused: 0, limited: 0 }
  createServer((req, res) => {
    if (req.url === '/guard/health') {
      res.writeHead(200, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify({ ok: true, ...refusals }))
    }
    res.on('finish', () => {
      if (res.statusCode === 403) refusals.refused += 1
      if (res.statusCode === 429) refusals.limited += 1
    })
    handler(req, res)
  }).listen(Number(process.env.PORT ?? 8080))
}
