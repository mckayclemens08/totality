import { after, before, describe, test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { mkdtemp, rm } from 'node:fs/promises'
import { createServer, request } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  classify,
  GroupInviteStore,
  guard,
  invitees,
  liveGate,
  localpart,
  MAX_BODY,
  INVITES_PER_HOUR,
  RING,
  RINGS_PER_CHAT,
  RINGS_PER_HOUR,
} from './guard.mjs'

const SERVER = 'usetotality.com'
const TOKENS = { 'token-leo': '@leo_m:usetotality.com', 'token-mia': '@mia_r:usetotality.com' }
// Mia takes messages from anyone who isn't Leo; Leo takes them from everyone.
const allows = (sender, to) => !(sender === 'leo_m' && to === 'mia_r')

let upstream, front, seen, gateCalls, gateDown
// Rooms whose whole state a test needs, by ID.
const states = {}
before(async () => {
  upstream = createServer((req, res) => {
    if (req.url.startsWith('/_matrix/client/v3/account/whoami')) {
      const token = (req.headers.authorization ?? '').replace('Bearer ', '') || new URL(req.url, 'http://x').searchParams.get('access_token')
      const user = TOKENS[token]
      res.writeHead(user ? 200 : 401, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify(user ? { user_id: user } : { errcode: 'M_UNKNOWN_TOKEN' }))
    }
    if (req.method === 'GET' && req.url.includes('/joined_members')) {
      const room = decodeURIComponent(req.url.split('/rooms/')[1].split('/')[0])
      const joined = room === '!club:usetotality.com'
        ? { '@leo_m:usetotality.com': {}, '@ana_k:usetotality.com': {} }
        : { '@leo_m:usetotality.com': {}, '@bo_t:usetotality.com': {} }
      res.writeHead(200, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify({ joined }))
    }
    if (req.method === 'GET' && (/\/state(\/m\.room\.create)?$/).test(req.url)) {
      const [room, , type] = decodeURIComponent(req.url.split('/rooms/')[1]).split('/')
      const events = states[room]
      res.writeHead(events ? 200 : 404, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify(!events ? {} : type ? events.find((e) => e.type === type)?.content ?? {} : events))
    }
    if (req.method === 'GET' && req.url.includes('/state/m.room.power_levels')) {
      const room = decodeURIComponent(req.url.split('/rooms/')[1].split('/')[0])
      const status = room === '!broken:usetotality.com' ? 500 : room === '!gone:usetotality.com' ? 404 : 200
      res.writeHead(status, { 'Content-Type': 'application/json' })
      return res.end(JSON.stringify({ events_default: room === '!chan:usetotality.com' ? 50 : 0 }))
    }
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      seen.push({ method: req.method, url: req.url, body: Buffer.concat(chunks).toString(), headers: req.headers })
      res.writeHead(200, { 'Content-Type': 'application/json', 'X-Up': 'yes' })
      res.end('{"ok":true}')
    })
  }).listen(0)
  await new Promise((r) => upstream.once('listening', r))
  const gate = async (sender, recipients, channel = false) => {
    gateCalls.push(channel ? { sender, recipients, channel: true } : { sender, recipients })
    if (gateDown) throw new Error('down')
    // In a channel, the person invited must also follow the inviter. Ana doesn't follow Leo.
    return Object.fromEntries(recipients.map((r) => [r, allows(sender, r) && (!channel || !(sender === 'leo_m' && r === 'ana_k'))]))
  }
  front = createServer(guard({ upstream: `http://127.0.0.1:${upstream.address().port}`, serverName: SERVER, gate })).listen(0)
  await new Promise((r) => front.once('listening', r))
})
after(() => { upstream.close(); front.close() })

function send(method, path, { body, token = 'token-leo', headers = {} } = {}) {
  seen = []; gateCalls = []
  return new Promise((resolve, reject) => {
    const req = request({ port: front.address().port, method, path, headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(body !== undefined ? { 'content-type': 'application/json' } : {}), ...headers,
    } }, (res) => {
      const chunks = []
      res.on('data', (c) => chunks.push(c))
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, text: Buffer.concat(chunks).toString() }))
    })
    req.on('error', reject)
    req.end(body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body))
  })
}
const json = (r) => JSON.parse(r.text)

describe('passes everything that invites no one', () => {
  test('sync, sending and media go straight through, untouched', async () => {
    let r = await send('GET', '/_matrix/client/v3/sync?timeout=0')
    assert.equal(r.status, 200)
    assert.equal(r.headers['x-up'], 'yes')
    assert.equal(seen[0].url, '/_matrix/client/v3/sync?timeout=0')
    r = await send('PUT', '/_matrix/client/v3/rooms/!a:usetotality.com/send/m.room.encrypted/t1', { body: '{"ciphertext":"x"}' })
    assert.equal(r.status, 200)
    assert.equal(seen[0].body, '{"ciphertext":"x"}')
    assert.equal(gateCalls.length, 0)
  })

  test('a new room with no one invited, and leaving, are not checked', async () => {
    let r = await send('POST', '/_matrix/client/v3/createRoom', { body: { preset: 'private_chat' } })
    assert.equal(r.status, 200)
    assert.equal(gateCalls.length, 0)
    r = await send('PUT', '/_matrix/client/v3/rooms/!a:usetotality.com/state/m.room.member/@leo_m:usetotality.com', { body: { membership: 'leave' } })
    assert.equal(r.status, 200)
    r = await send('GET', '/_matrix/client/v3/rooms/!a:usetotality.com/state/m.room.member/@mia_r:usetotality.com')
    assert.equal(r.status, 200)
  })
})

describe('checks every way to invite', () => {
  test('an allowed invite reaches the server as the JSON that was checked', async () => {
    const r = await send('POST', '/_matrix/client/v3/rooms/!a:usetotality.com/invite', { body: '{"user_id":"@ana_k:usetotality.com","reason":"hi"}' })
    assert.equal(r.status, 200)
    assert.deepEqual(gateCalls, [{ sender: 'leo_m', recipients: ['ana_k'] }])
    assert.deepEqual(JSON.parse(seen[0].body), { user_id: '@ana_k:usetotality.com', reason: 'hi' })
  })

  test('an invite the setting refuses never reaches the server', async () => {
    const r = await send('POST', '/_matrix/client/v3/rooms/!a:usetotality.com/invite', { body: { user_id: '@mia_r:usetotality.com' } })
    assert.equal(r.status, 403)
    assert.equal(json(r).errcode, 'M_FORBIDDEN')
    assert.equal(seen.length, 0)
  })

  test('createRoom with a refused person in it is refused whole', async () => {
    const r = await send('POST', '/_matrix/client/v3/createRoom', { body: { is_direct: true, invite: ['@ana_k:usetotality.com', '@mia_r:usetotality.com'] } })
    assert.equal(r.status, 403)
    assert.equal(seen.length, 0)
    const ok = await send('POST', '/_matrix/client/v3/createRoom', { token: 'token-mia', body: { invite: ['@leo_m:usetotality.com'] } })
    assert.equal(ok.status, 200)
    assert.deepEqual(gateCalls, [{ sender: 'mia_r', recipients: ['leo_m'] }])
  })

  test('a member event that invites is checked like an invite', async () => {
    const r = await send('PUT', '/_matrix/client/v3/rooms/!a:usetotality.com/state/m.room.member/@mia_r:usetotality.com', { body: { membership: 'invite' } })
    assert.equal(r.status, 403)
    assert.equal(seen.length, 0)
  })

  test('encoded, unstable and differently-cased paths are caught too', async () => {
    for (const path of [
      '/_matrix/client/r0/rooms/%21a%3Ausetotality.com/%69nvite',
      '/_matrix/client/unstable/rooms/!a:usetotality.com/invite',
      '/_matrix/client/v3/CreateRoom',
      '/_matrix/client/v3/rooms/!a:usetotality.com/state/m.room.member/%40mia_r%3Ausetotality.com',
    ]) {
      const body = path.includes('ateRoom') ? { invite: ['@mia_r:usetotality.com'] }
        : path.includes('member') ? { membership: 'invite' } : { user_id: '@mia_r:usetotality.com' }
      const r = await send(path.includes('member') ? 'PUT' : 'POST', path, { body })
      assert.equal(r.status, 403, path)
      assert.equal(seen.length, 0, path)
    }
    const r = await send('POST', '/_matrix/client/v3/rooms/!a:x/in%2Fvite', { body: {} })
    assert.equal(r.status, 400)
  })

  test('a duplicate key can not hide a refused person', async () => {
    const r = await send('POST', '/_matrix/client/v3/rooms/!a:usetotality.com/invite',
      { body: '{"user_id":"@ana_k:usetotality.com","user_id":"@mia_r:usetotality.com"}' })
    // JSON.parse keeps the last one, which is what's checked and what's sent on.
    assert.equal(r.status, 403)
    assert.equal(seen.length, 0)
  })

  test('email invites, initial member events, other servers and odd names are refused outright', async () => {
    const cases = [
      ['POST', '/_matrix/client/v3/rooms/!a:usetotality.com/invite', { id_server: 'x.org', medium: 'email', address: 'a@b.c' }],
      ['POST', '/_matrix/client/v3/createRoom', { invite_3pid: [{ medium: 'email' }] }],
      ['POST', '/_matrix/client/v3/createRoom', { initial_state: [{ type: 'm.room.member', state_key: '@mia_r:usetotality.com', content: { membership: 'invite' } }] }],
      ['POST', '/_matrix/client/v3/createRoom', { invite: ['@mia_r:evil.example'] }],
      ['POST', '/_matrix/client/v3/createRoom', { invite: ['@conduit:usetotality.com:usetotality.com'] }],
      ['POST', '/_matrix/client/v3/createRoom', { invite: '@mia_r:usetotality.com' }],
      ['PUT', '/_matrix/client/v3/rooms/!a:usetotality.com/state/m.room.member/@mia_r:usetotality.com', { membership: 'weird' }],
      ['POST', '/_matrix/client/v3/rooms/!a:usetotality.com/invite', ['@mia_r:usetotality.com']],
    ]
    for (const [method, path, body] of cases) {
      const r = await send(method, path, { body })
      assert.ok(r.status === 403 || r.status === 400, `${path} ${JSON.stringify(body)} -> ${r.status}`)
      assert.equal(seen.length, 0)
    }
  })

  test('compressed, oversized or unreadable bodies are refused', async () => {
    let r = await send('POST', '/_matrix/client/v3/createRoom', { body: '{}', headers: { 'content-encoding': 'gzip' } })
    assert.equal(r.status, 415)
    r = await send('POST', '/_matrix/client/v3/createRoom', { body: '{"invite":["' + 'a'.repeat(MAX_BODY) + '"]}' }).catch(() => ({ status: 413 }))
    assert.equal(r.status, 413)
    r = await send('POST', '/_matrix/client/v3/createRoom', { body: '{nope' })
    assert.equal(r.status, 400)
    r = await send('DELETE', '/_matrix/client/v3/rooms/!a:usetotality.com/invite')
    assert.equal(r.status, 405)
  })

  test('a signed-out invite gets the server\'s own answer, and the gate is never asked', async () => {
    const r = await send('POST', '/_matrix/client/v3/createRoom', { token: 'bad', body: { invite: ['@ana_k:usetotality.com'] } })
    assert.equal(r.status, 401)
    assert.equal(gateCalls.length, 0)
    assert.equal(seen.length, 0)
  })

  test('a token in the query string is the one checked', async () => {
    const r = await send('POST', '/_matrix/client/v3/createRoom?access_token=token-leo', { token: null, body: { invite: ['@mia_r:usetotality.com'] } })
    assert.equal(r.status, 403)
    assert.deepEqual(gateCalls, [{ sender: 'leo_m', recipients: ['mia_r'] }])
  })

  test('when the gate is down nothing is invited', async () => {
    gateDown = true
    try {
      const r = await send('POST', '/_matrix/client/v3/createRoom', { body: { invite: ['@ana_k:usetotality.com'] } })
      assert.equal(r.status, 503)
      assert.equal(seen.length, 0)
    } finally { gateDown = false }
  })
})

describe('broadcast channels', () => {
  test('inviting to an existing channel asks whether the invitee follows the inviter', async () => {
    const refused = await send('POST', '/_matrix/client/v3/rooms/!chan:usetotality.com/invite', { body: { user_id: '@ana_k:usetotality.com' } })
    assert.equal(refused.status, 403)
    assert.match(json(refused).error, /follow you/)
    assert.deepEqual(gateCalls, [{ sender: 'leo_m', recipients: ['ana_k'], channel: true }])
    assert.equal(seen.length, 0)
    const ok = await send('POST', '/_matrix/client/v3/rooms/!chan:usetotality.com/invite', { token: 'token-mia', body: { user_id: '@leo_m:usetotality.com' } })
    assert.equal(ok.status, 200)
    assert.equal(gateCalls[0].channel, true)
  })

  test('a room whose posting is open is a group and keeps the ordinary rule', async () => {
    const r = await send('POST', '/_matrix/client/v3/rooms/!a:usetotality.com/invite', { body: { user_id: '@ana_k:usetotality.com' } })
    assert.equal(r.status, 200)
    assert.deepEqual(gateCalls, [{ sender: 'leo_m', recipients: ['ana_k'] }])
  })

  test('a new room that restricts posting is a channel, however its levels are given', async () => {
    let r = await send('POST', '/_matrix/client/v3/createRoom', { body: { power_level_content_override: { events_default: 50 }, invite: ['@ana_k:usetotality.com'] } })
    assert.equal(r.status, 403)
    assert.equal(gateCalls[0].channel, true)
    r = await send('POST', '/_matrix/client/v3/createRoom', {
      body: { initial_state: [{ type: 'm.room.power_levels', state_key: '', content: { events_default: '50' } }], invite: ['@ana_k:usetotality.com'] },
    })
    assert.equal(r.status, 403)
    r = await send('POST', '/_matrix/client/v3/createRoom', { body: { power_level_content_override: { events_default: 0 }, invite: ['@ana_k:usetotality.com'] } })
    assert.equal(r.status, 200)
  })

  test('a member invite is checked the same way, and an unreadable room fails closed', async () => {
    let r = await send('PUT', '/_matrix/client/v3/rooms/!chan:usetotality.com/state/m.room.member/@ana_k:usetotality.com', { body: { membership: 'invite' } })
    assert.equal(r.status, 403)
    r = await send('POST', '/_matrix/client/v3/rooms/!broken:usetotality.com/invite', { body: { user_id: '@ana_k:usetotality.com' } })
    assert.equal(r.status, 503)
    assert.equal(seen.length, 0)
    r = await send('POST', '/_matrix/client/v3/rooms/!gone:usetotality.com/invite', { body: { user_id: '@ana_k:usetotality.com' } })
    assert.equal(r.status, 200)
  })

  test('the live gate says when it is asking about a channel', async () => {
    const bodies = []
    const fetcher = async (url, init) => { bodies.push(JSON.parse(init.body)); return { ok: true, json: async () => ({ allowed: {} }) } }
    const ask = liveGate({ url: 'x', secret: 's'.repeat(40), fetcher })
    await ask('leo_m', ['mia_r'])
    await ask('leo_m', ['mia_r'], true)
    assert.equal(bodies[0].channel, undefined)
    assert.equal(bodies[1].channel, true)
  })
})

describe('pieces', () => {
  test('localpart takes only this server\'s usernames', () => {
    assert.equal(localpart('@mia_r:usetotality.com', SERVER), 'mia_r')
    assert.equal(localpart('@Mia:usetotality.com', SERVER), null)
    assert.equal(localpart('mia_r:usetotality.com', SERVER), null)
    assert.equal(localpart(7, SERVER), null)
  })

  test('classify ignores reads and paths outside the client API', () => {
    assert.equal(classify('GET', '/_matrix/client/v3/rooms/!a:x/invite').gated, false)
    assert.equal(classify('POST', '/_matrix/media/v3/upload').gated, false)
    assert.equal(classify('PUT', '/_matrix/client/v3/rooms/!a:x/state/m.room.member/').stateKey, '')
  })

  test('a member invite with no one named is refused', () => {
    assert.throws(() => invitees({ member: true, stateKey: '' }, { membership: 'invite' }, SERVER), /usernames/)
  })

  test('the live gate sends the secret and reads only a yes', async () => {
    let sent
    const fetcher = async (url, init) => { sent = { url, init }; return { ok: true, json: async () => ({ allowed: { mia_r: true, ana_k: 'yes' } }) } }
    const ask = liveGate({ url: 'https://x/functions/v1/message-gate', secret: 's'.repeat(40), fetcher })
    const allowed = await ask('leo_m', ['mia_r', 'ana_k'])
    assert.equal(sent.init.headers['X-Gate-Secret'], 's'.repeat(40))
    assert.equal(allowed.mia_r, true)
    assert.notEqual(allowed.ana_k, true)
    const refused = liveGate({ url: 'x', secret: 's', fetcher: async () => ({ ok: false }) })
    await assert.rejects(refused('leo_m', ['mia_r']))
  })
})

describe('to-device messages', () => {
  test('encryption keys go to anyone, untouched and unchecked', async () => {
    const body = '{"messages":{"@mia_r:usetotality.com":{"DEV":{"x":1}}}}'
    const r = await send('PUT', '/_matrix/client/v3/sendToDevice/m.room.encrypted/t1', { body })
    assert.equal(r.status, 200)
    assert.equal(seen[0].body, body)
  })

  test('a verification prompt to someone else is refused', async () => {
    const r = await send('PUT', '/_matrix/client/v3/sendToDevice/m.key.verification.request/t2', {
      body: { messages: { '@mia_r:usetotality.com': { '*': { from_device: 'A' } } } },
    })
    assert.equal(r.status, 403)
    assert.equal(seen.length, 0)
  })

  test("verifying one's own devices still works", async () => {
    const r = await send('PUT', '/_matrix/client/v3/sendToDevice/m.key.verification.request/t3', {
      body: { messages: { '@leo_m:usetotality.com': { '*': { from_device: 'A' } } } },
    })
    assert.equal(r.status, 200)
    assert.equal(seen.length, 1)
  })
})

describe('turning a room into a channel', () => {
  const levels = (n) => ({ events_default: n, users: { '@leo_m:usetotality.com': 100 } })

  test('is refused when someone already in it does not follow the sender', async () => {
    const r = await send('PUT', '/_matrix/client/v3/rooms/!club:usetotality.com/state/m.room.power_levels/', { body: levels(50) })
    assert.equal(r.status, 403)
    assert.deepEqual(gateCalls, [{ sender: 'leo_m', recipients: ['ana_k'], channel: true }])
    assert.equal(seen.length, 0)
  })

  test('goes through when everyone in it follows the sender', async () => {
    const r = await send('PUT', '/_matrix/client/v3/rooms/!a:usetotality.com/state/m.room.power_levels/', { body: levels(50) })
    assert.equal(r.status, 200)
    assert.deepEqual(gateCalls, [{ sender: 'leo_m', recipients: ['bo_t'], channel: true }])
  })

  test('other power level changes are not checked', async () => {
    const r = await send('PUT', '/_matrix/client/v3/rooms/!club:usetotality.com/state/m.room.power_levels/', { body: levels(0) })
    assert.equal(r.status, 200)
    assert.deepEqual(gateCalls, [])
  })
})

describe('invite limits', () => {
  test('one account can invite only so many people an hour', async () => {
    let now = 1_000_000
    const gate = async (sender, recipients) => Object.fromEntries(recipients.map((r) => [r, true]))
    const up = createServer((req, res) => {
      if (req.url.startsWith('/_matrix/client/v3/account/whoami')) {
        res.writeHead(200, { 'Content-Type': 'application/json' })
        return res.end(JSON.stringify({ user_id: '@zed_q:usetotality.com' }))
      }
      req.resume()
      req.on('end', () => { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end('{}') })
    }).listen(0)
    await new Promise((r) => up.once('listening', r))
    const limited = createServer(guard({ upstream: `http://127.0.0.1:${up.address().port}`, serverName: SERVER, gate, clock: () => now })).listen(0)
    await new Promise((r) => limited.once('listening', r))
    const invite = () => new Promise((resolve, reject) => {
      const req = request({ port: limited.address().port, method: 'POST', path: '/_matrix/client/v3/rooms/!a:usetotality.com/invite',
        headers: { authorization: 'Bearer z', 'content-type': 'application/json' } }, (res) => { res.resume(); res.on('end', () => resolve(res.statusCode)) })
      req.on('error', reject)
      req.end(JSON.stringify({ user_id: '@ana_k:usetotality.com' }))
    })
    try {
      for (let i = 0; i < INVITES_PER_HOUR; i++) assert.equal(await invite(), 200)
      assert.equal(await invite(), 429)
      now += 60 * 60 * 1000
      assert.equal(await invite(), 200)
    } finally {
      up.close(); limited.close()
    }
  })
})

describe('handing a group over', () => {
  const id = (name) => `@${name}:usetotality.com`
  const OLD = '!old:usetotality.com', NEW = '!new:usetotality.com'
  const HANDOVER = '3f2c8a50-6d4e-4b7a-9c1d-2e5f60718293', OTHER = '9b1d7e42-0a3c-4f58-8e6d-7c2b1a504f3e'
  const NOW = 1_700_000_000_000
  // The old room's maker, zed_q, says leo_m accepted.
  const old = ({ level = 75, joined = ['leo_m', 'ana_k', 'zed_q'], heir = 'leo_m', says = 'zed_q', which = HANDOVER, expires = NOW + 60_000 } = {}) => [
    { type: 'm.room.create', state_key: '', sender: id('zed_q'), content: { room_version: '12' } },
    { type: 'm.room.power_levels', state_key: '', content: { users: { [id('leo_m')]: level } } },
    ...(heir ? [{ type: 'app.totality.handover', state_key: '', sender: id(says), content: { id: which, heir: id(heir), expires } }] : []),
    ...joined.map((name) => ({ type: 'm.room.member', state_key: id(name), content: { membership: 'join' } })),
  ]
  const successor = (sender = 'leo_m', from = OLD) => [
    { type: 'm.room.create', state_key: '', sender: id(sender), content: { room_version: '12', predecessor: { room_id: from }, 'app.totality.handover': HANDOVER } },
  ]
  let now, gateSays

  /// A guard of its own with these rooms, and how many ordinary invites it still takes after `count` to `who`.
  async function left(rooms, who, count = 1, limits = {}) {
    now = NOW
    for (const key of Object.keys(states)) delete states[key]
    Object.assign(states, rooms)
    const g = createServer(guard({ upstream: `http://127.0.0.1:${upstream.address().port}`, serverName: SERVER,
      gate: async (_, names) => Object.fromEntries(names.map((n) => [n, gateSays])), clock: () => now, ...limits })).listen(0)
    await new Promise((r) => g.once('listening', r))
    const invite = (room, name) => new Promise((resolve, reject) => {
      const req = request({ port: g.address().port, method: 'POST', path: `/_matrix/client/v3/rooms/${room}/invite`,
        headers: { authorization: 'Bearer token-leo', 'content-type': 'application/json' } }, (res) => { res.resume(); res.on('end', () => resolve(res.statusCode)) })
      req.on('error', reject)
      req.end(JSON.stringify({ user_id: id(name) }))
    })
    try {
      const answers = []
      for (const name of [who].flat()) for (let i = 0; i < count; i++) answers.push(await invite(NEW, name))
      let free = 0
      while (await invite('!a:usetotality.com', 'bo_t') !== 429) { free++; if (free > INVITES_PER_HOUR || !gateSays) break }
      return { answers, free, invite }
    } finally { g.close() }
  }

  test('someone in the old room now goes to its successor without counting, once a day', async () => {
    gateSays = true
    let r = await left({ [OLD]: old(), [NEW]: successor() }, 'ana_k')
    assert.deepEqual([r.answers, r.free], [[200], INVITES_PER_HOUR])
    // The second one that day counts like any other.
    r = await left({ [OLD]: old(), [NEW]: successor() }, 'ana_k', 3)
    assert.equal(r.free, INVITES_PER_HOUR - 2)
  })

  test('anything that does not check out counts', async () => {
    gateSays = true
    const cases = {
      'no predecessor': { [OLD]: old(), [NEW]: [{ ...successor()[0], content: { room_version: '12', 'app.totality.handover': HANDOVER } }] },
      'an old room this account cannot see': { [NEW]: successor() },
      'a new room someone else made': { [OLD]: old(), [NEW]: successor('mia_r') },
      'an admin nobody handed it to': { [OLD]: old({ heir: null }), [NEW]: successor() },
      'an admin when someone else accepted': { [OLD]: old({ heir: 'ana_k' }), [NEW]: successor() },
      'an admin who wrote that they accepted': { [OLD]: old({ says: 'leo_m' }), [NEW]: successor() },
      'a handover whose time ran out': { [OLD]: old({ expires: NOW }), [NEW]: successor() },
      'a handover with no end': { [OLD]: old({ expires: null }), [NEW]: successor() },
      'a handover whose end is no number': { [OLD]: old({ expires: '9999999999999' }), [NEW]: successor() },
      'a room made for another handover': { [OLD]: old({ which: OTHER }), [NEW]: successor() },
      'a room that names no handover': { [OLD]: old(), [NEW]: [{ ...successor()[0], content: { room_version: '12', predecessor: { room_id: OLD } } }] },
      'an inviter who left': { [OLD]: old({ joined: ['ana_k', 'zed_q'] }), [NEW]: successor() },
      'someone who left the old room': { [OLD]: old({ joined: ['leo_m', 'zed_q'] }), [NEW]: successor() },
      'a room that names itself': { [NEW]: [...old(), ...successor('leo_m', NEW)].filter((e, i) => i !== 0) },
    }
    for (const [name, rooms] of Object.entries(cases)) {
      assert.equal((await left(rooms, 'ana_k')).free, INVITES_PER_HOUR - 1, name)
    }
  })

  test('there is a daily ceiling for the sender, and only so much is remembered', async () => {
    gateSays = true
    const rooms = () => ({ [OLD]: old(), [NEW]: successor() }), three = ['ana_k', 'zed_q', 'mia_r']
    const all = () => ({ [OLD]: old({ joined: ['leo_m', ...three] }), [NEW]: successor() })
    assert.equal((await left(all(), three)).free, INVITES_PER_HOUR)
    assert.equal((await left(all(), three, 1, { movesPerDay: 2 })).free, INVITES_PER_HOUR - 1)
    assert.equal((await left(all(), three, 1, { movesRemembered: 1 })).free, INVITES_PER_HOUR - 2)
    assert.equal((await left(rooms(), 'ana_k', 1, { movesPerDay: 0 })).free, INVITES_PER_HOUR - 1)
  })

  test('a block or a messages setting still refuses them', async () => {
    gateSays = false
    const r = await left({ [OLD]: old(), [NEW]: successor() }, 'ana_k')
    assert.deepEqual(r.answers, [403])
  })
})

describe('pushers', () => {
  test('every pusher set through the guard carries the push secret, replacing any the client sent', async () => {
    const seen = []
    const up = createServer((req, res) => {
      let text = ''
      req.on('data', (c) => { text += c })
      req.on('end', () => { seen.push({ url: req.url, body: text }); res.writeHead(200, { 'Content-Type': 'application/json' }); res.end('{}') })
    }).listen(0)
    await new Promise((r) => up.once('listening', r))
    const secret = 's'.repeat(40)
    const g = createServer(guard({ upstream: `http://127.0.0.1:${up.address().port}`, serverName: SERVER, gate: async () => ({}), pushGate: secret })).listen(0)
    await new Promise((r) => g.once('listening', r))
    const set = (body) => new Promise((resolve, reject) => {
      const req = request({ port: g.address().port, method: 'POST', path: '/_matrix/client/v3/pushers/set',
        headers: { authorization: 'Bearer z', 'content-type': 'application/json' } }, (res) => { res.resume(); res.on('end', () => resolve(res.statusCode)) })
      req.on('error', reject)
      req.end(JSON.stringify(body))
    })
    try {
      assert.equal(await set({ kind: 'http', app_id: 'app.totality.ios', pushkey: 'ab', data: { url: 'https://usetotality.com/_matrix/push/v1/notify', format: 'event_id_only', totality_gate: 'mine' } }), 200)
      const first = JSON.parse(seen[0].body)
      assert.equal(first.data.totality_gate, secret)
      assert.equal(first.data.url, 'https://usetotality.com/_matrix/push/v1/notify')
      assert.equal(first.data.format, 'event_id_only')
      assert.equal(await set({ kind: null, app_id: 'app.totality.ios', pushkey: 'ab' }), 200)
      assert.equal(JSON.parse(seen[1].body).data, undefined)
      // Nobody can have the secret sent to an address of their own, or read it back.
      for (const url of ['https://example.com/_matrix/push/v1/notify', 'https://usetotality.com.example.com/_matrix/push/v1/notify', undefined]) {
        assert.equal(await set({ kind: 'http', app_id: 'app.totality.ios', pushkey: 'ab', data: { url } }), 403)
      }
      for (const path of ['/_matrix/client/v3/pushers', '/_matrix/client/v3/pushers/', '/_matrix/client/v3/%70ushers?x=1', '/_matrix/client/r0/pushers', '//_matrix/client/v3/pushers']) {
        const status = await new Promise((resolve, reject) => {
          const req = request({ port: g.address().port, method: 'GET', path, headers: { authorization: 'Bearer z' } }, (res) => { res.resume(); res.on('end', () => resolve(res.statusCode)) })
          req.on('error', reject); req.end()
        })
        assert.equal(status, 403, path)
      }
      assert.equal(seen.length, 2)
    } finally {
      up.close(); g.close()
    }
  })
})

describe('group invite guard endpoints and invite enforcement', () => {
  const GUARD_SECRET = 'g'.repeat(40)
  const AUTH_HASH = Buffer.alloc(32, 7).toString('base64url')

  const IDS = {
    owner: '11111111-1111-4111-8111-111111111111',
    admin: '22222222-2222-4222-8222-222222222222',
    member: '33333333-3333-4333-8333-333333333333',
    applicant: '44444444-4444-4444-8444-444444444444',
    applicant2: '55555555-5555-4555-8555-555555555555',
    banned: '66666666-6666-4666-8666-666666666666',
    joined: '77777777-7777-4777-8777-777777777777',
  }
  const MXIDS = {
    [IDS.owner]: '@alice_o:usetotality.com',
    [IDS.admin]: '@carol_a:usetotality.com',
    [IDS.member]: '@dave_m:usetotality.com',
    [IDS.applicant]: '@bob_a:usetotality.com',
    [IDS.applicant2]: '@erin_a:usetotality.com',
    [IDS.banned]: '@mallory_b:usetotality.com',
    [IDS.joined]: '@frank_j:usetotality.com',
  }
  const TOKEN_TO_MXID = {
    'tok-owner': MXIDS[IDS.owner],
    'tok-admin': MXIDS[IDS.admin],
    'tok-member': MXIDS[IDS.member],
  }

  function makeGroupEnv({ dataDir = null, receiptTtlMs = 60_000, store = null, clockRef = { now: 1_800_000_000_000 }, groupInviteSecret = GUARD_SECRET, edgeMxids = false } = {}) {
    const rooms = new Map()
    const history = new Map()
    const historyStatus = new Map()
    const clientReads = []
    const upstreamSeen = []

    // Default v12 group room: owner omitted from power_levels.users (implicit 100), carol=75, dave=50, frank joined, mallory banned.
    rooms.set('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', [
      { type: 'm.room.create', state_key: '', sender: MXIDS[IDS.owner], content: { room_version: '12' }, event_id: '$cr1', origin_server_ts: 1000 },
      { type: 'm.room.name', state_key: '', sender: MXIDS[IDS.owner], content: { name: 'Totality group' }, event_id: '$nm1', origin_server_ts: 1001 },
      { type: 'm.room.topic', state_key: '', sender: MXIDS[IDS.owner], content: { topic: 'app.totality.groups.v1' }, event_id: '$tp1', origin_server_ts: 1002 },
      {
        type: 'm.room.power_levels',
        state_key: '',
        sender: MXIDS[IDS.owner],
        content: { users_default: 0, users: { [MXIDS[IDS.admin]]: 75, [MXIDS[IDS.member]]: 50 } },
        event_id: '$pl1',
        origin_server_ts: 1003,
      },
      { type: 'm.room.member', state_key: MXIDS[IDS.owner], sender: MXIDS[IDS.owner], content: { membership: 'join' }, event_id: '$m_owner', origin_server_ts: 1004 },
      { type: 'm.room.member', state_key: MXIDS[IDS.admin], sender: MXIDS[IDS.admin], content: { membership: 'join' }, event_id: '$m_admin', origin_server_ts: 1005 },
      { type: 'm.room.member', state_key: MXIDS[IDS.member], sender: MXIDS[IDS.member], content: { membership: 'join' }, event_id: '$m_member', origin_server_ts: 1006 },
      { type: 'm.room.member', state_key: MXIDS[IDS.joined], sender: MXIDS[IDS.joined], content: { membership: 'join' }, event_id: '$m_joined', origin_server_ts: 1007 },
      { type: 'm.room.member', state_key: MXIDS[IDS.banned], sender: MXIDS[IDS.owner], content: { membership: 'ban' }, event_id: '$m_banned', origin_server_ts: 1008 },
    ])
    // A channel room (not a group room).
    rooms.set('!chan1:usetotality.com', [
      { type: 'm.room.create', state_key: '', sender: MXIDS[IDS.owner], content: { room_version: '12' }, event_id: '$cr2', origin_server_ts: 1000 },
      { type: 'm.room.name', state_key: '', sender: MXIDS[IDS.owner], content: { name: 'Totality group channel' }, event_id: '$nm2', origin_server_ts: 1001 },
      { type: 'm.room.topic', state_key: '', sender: MXIDS[IDS.owner], content: { topic: 'app.totality.groups.channel.v1' }, event_id: '$tp2', origin_server_ts: 1002 },
      { type: 'm.room.member', state_key: MXIDS[IDS.owner], sender: MXIDS[IDS.owner], content: { membership: 'join' }, event_id: '$m2', origin_server_ts: 1003 },
    ])

    const bearerToken = (req) => {
      const auth = req.headers.authorization ?? ''
      const m = /^Bearer\s+(.+)$/i.exec(auth.trim())
      if (m) return m[1]
      return new URL(req.url, 'http://x').searchParams.get('access_token')
    }

    const up = createServer((req, res) => {
      const rawUrl = req.url.split('?')[0]
      if (rawUrl === '/_matrix/client/v3/account/whoami') {
        const user = TOKEN_TO_MXID[bearerToken(req)]
        res.writeHead(user ? 200 : 401, { 'Content-Type': 'application/json' })
        return res.end(JSON.stringify(user ? { user_id: user } : { errcode: 'M_UNKNOWN_TOKEN' }))
      }
      if (req.method === 'GET' && rawUrl.startsWith('/_matrix/client/v3/rooms/')) {
        const rest = rawUrl.slice('/_matrix/client/v3/rooms/'.length)
        const parts = rest.split('/')
        const roomId = decodeURIComponent(parts[0])
        if (parts[1] === 'state' && parts[2] === 'm.room.power_levels') {
          const state = rooms.get(roomId)
          const pl = state?.find((e) => e.type === 'm.room.power_levels')
          res.writeHead(200, { 'Content-Type': 'application/json' })
          return res.end(JSON.stringify(pl?.content ?? { events_default: 0 }))
        }
        if (parts[1] === 'state' && parts.length === 2) {
          clientReads.push({ kind: 'state', roomId })
          const callerMxid = TOKEN_TO_MXID[bearerToken(req)]
          if (!callerMxid) {
            res.writeHead(401, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_UNKNOWN_TOKEN' }))
          }
          const state = rooms.get(roomId)
          if (!state) {
            res.writeHead(404, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_NOT_FOUND' }))
          }
          const joined = state.some((e) => e.type === 'm.room.member' && e.state_key === callerMxid && e.content?.membership === 'join')
          if (!joined) {
            res.writeHead(403, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_FORBIDDEN' }))
          }
          res.writeHead(200, { 'Content-Type': 'application/json' })
          return res.end(JSON.stringify(state))
        }
        if (parts[1] === 'messages' && parts.length === 2) {
          clientReads.push({ kind: 'messages', roomId })
          const callerMxid = TOKEN_TO_MXID[bearerToken(req)]
          if (!callerMxid) {
            res.writeHead(401, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_UNKNOWN_TOKEN' }))
          }
          const state = rooms.get(roomId)
          if (!state) {
            res.writeHead(404, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_NOT_FOUND' }))
          }
          const joined = state.some((e) => e.type === 'm.room.member' && e.state_key === callerMxid && e.content?.membership === 'join')
          if (!joined) {
            res.writeHead(403, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_FORBIDDEN' }))
          }
          const errStatus = historyStatus.get(roomId)
          if (errStatus) {
            res.writeHead(errStatus, { 'Content-Type': 'application/json' })
            return res.end(JSON.stringify({ errcode: 'M_UNKNOWN' }))
          }
          const chunk = history.get(roomId) ?? [...state].reverse()
          res.writeHead(200, { 'Content-Type': 'application/json' })
          return res.end(JSON.stringify({ chunk }))
        }
      }
      const chunks = []
      req.on('data', (c) => chunks.push(c))
      req.on('end', () => {
        upstreamSeen.push({ method: req.method, url: req.url, body: Buffer.concat(chunks).toString(), headers: req.headers })
        res.writeHead(200, { 'Content-Type': 'application/json' })
        res.end('{"event_id":"$inv1"}')
      })
    }).listen(0)

    const start = async () => {
      await new Promise((r) => up.once('listening', r))
      const g = createServer(guard({
        upstream: `http://127.0.0.1:${up.address().port}`,
        serverName: SERVER,
        gate: async (_sender, recipients) => Object.fromEntries(recipients.map((r) => [r, true])),
        clock: () => clockRef.now,
        groupInviteSecret,
        resolveMxid: edgeMxids ? null : async (id) => MXIDS[id] ?? null,
        dataDir,
        receiptTtlMs,
        groupInviteStore: store,
      })).listen(0)
      await new Promise((r) => g.once('listening', r))
      const call = (method, path, { body, headers = {} } = {}) => new Promise((resolve, reject) => {
        const req = request({
          port: g.address().port,
          method,
          path,
          headers: { ...(body !== undefined ? { 'content-type': 'application/json' } : {}), ...headers },
        }, (res) => {
          const chunks = []
          res.on('data', (c) => chunks.push(c))
          res.on('end', () => resolve({ status: res.statusCode, text: Buffer.concat(chunks).toString() }))
        })
        req.on('error', reject)
        req.end(body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body))
      })
      const postGuard = (path, body, secret = GUARD_SECRET) =>
        call('POST', path, { body, headers: secret === null ? {} : { 'X-Gate-Secret': secret } })
      const inviteMember = (token, roomId, targetMxid, body) =>
        call('PUT', `/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/state/m.room.member/${encodeURIComponent(targetMxid)}`, {
          body,
          headers: { Authorization: `Bearer ${token}` },
        })
      const postInvite = (token, roomId, body) =>
        call('POST', `/_matrix/client/v3/rooms/${encodeURIComponent(roomId)}/invite`, {
          body,
          headers: { Authorization: `Bearer ${token}` },
        })
      return {
        up, g, call, postGuard, inviteMember, postInvite,
        rooms, history, historyStatus, clientReads, upstreamSeen,
        close: () => { g.close(); up.close() },
      }
    }
    return start
  }

  test('all /group-invites/* endpoints fail closed on missing/bad/unset secret and bad methods', async () => {
    const env = await makeGroupEnv()()
    const closedEnv = await makeGroupEnv({ groupInviteSecret: null })()
    try {
      const payloads = [
        ['/group-invites/authority', { userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-owner' }],
        ['/group-invites/creator-authority', { creatorId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-owner' }],
        ['/group-invites/link-status', {
          linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
          creatorId: IDS.owner,
          authorityGeneration: 1,
        }],
        ['/group-invites/redeem', {
          applicantId: IDS.applicant,
          linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
          challenge: 'challenge-0123456789',
          authHash: AUTH_HASH,
          proofDeadlineSec: 1_800_000_120,
        }],
        ['/group-invites/revoke', {
          linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
          actorId: IDS.owner,
          matrixToken: 'tok-owner',
        }],
      ]
      for (const [path, body] of payloads) {
        assert.equal((await env.postGuard(path, body, null)).status, 401, `${path} missing secret`)
        assert.equal((await env.postGuard(path, body, 'x'.repeat(40))).status, 401, `${path} wrong secret`)
        assert.equal((await env.postGuard(path, body, 'short')).status, 401, `${path} short secret`)
        assert.equal((await env.call('GET', path, { headers: { 'X-Gate-Secret': GUARD_SECRET } })).status, 405, `${path} GET`)
        assert.equal((await closedEnv.postGuard(path, body, GUARD_SECRET)).status, 503, `${path} unset server secret`)
      }
      assert.equal((await env.postGuard('/group-invites/unknown', {})).status, 404)
      assert.equal(env.upstreamSeen.length, 0)
      assert.equal(closedEnv.upstreamSeen.length, 0)
    } finally {
      env.close()
      closedEnv.close()
    }
  })

  test('without a resolver, the guard uses only the Matrix IDs Edge sends and fails closed without them', async () => {
    const env = await makeGroupEnv({ edgeMxids: true })()
    try {
      const missing = await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-owner',
      })
      assert.equal(missing.status, 503)
      const foreign = await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, userMxid: '@mckay:evil.example', groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-owner',
      })
      assert.equal(foreign.status, 503)
      const given = await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, userMxid: MXIDS[IDS.owner], groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-owner',
      })
      assert.equal(JSON.parse(given.text).allowed, true)
    } finally {
      await env.close()
    }
  })

  test('authority and creator-authority verify caller token, whoami match, group room, power >= 75, v12 owner 100, history fail-closed, and permanent demotion/departure invalidation', async () => {
    const clockRef = { now: 1_800_000_000_000 }
    const env = await makeGroupEnv({ clockRef })()
    try {
      // Missing or bad matrixToken fails closed.
      assert.equal((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
      })).status, 400)
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-invalid',
      })).text), { allowed: false })

      // whoami mismatch: admin's token cannot authorize owner's userId or creatorId.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-admin',
      })).text), { allowed: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { valid: false })

      // Room v12 owner (100, omitted from power_levels.users) and admin (75) succeed at generation 1.
      const ownerAuth = await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', expectedAuthorityGeneration: 1, matrixToken: 'tok-owner',
      })
      assert.deepEqual(JSON.parse(ownerAuth.text), { allowed: true, authorityGeneration: 1 })

      const adminAuth = await env.postGuard('/group-invites/authority', {
        userId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', expectedAuthorityGeneration: 1, matrixToken: 'tok-admin',
      })
      assert.deepEqual(JSON.parse(adminAuth.text), { allowed: true, authorityGeneration: 1 })

      // Non-admin (power 50), missing room, and channel room are denied.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.member, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-member',
      })).text), { allowed: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!missing:usetotality.com', matrixToken: 'tok-owner',
      })).text), { allowed: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!chan1:usetotality.com', matrixToken: 'tok-owner',
      })).text), { allowed: false })

      // Fail closed on missing or errored /messages history.
      env.historyStatus.set('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', 500)
      assert.equal((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-owner',
      })).status, 503)
      env.historyStatus.delete('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')
      env.history.set('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', [])
      assert.equal((await env.postGuard('/group-invites/authority', {
        userId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-owner',
      })).status, 503)
      env.history.delete('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')

      // creator-authority confirms carol (admin) at generation 1, and admin callerId can verify owner.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { valid: true })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.owner, callerId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { valid: true })

      // Demote carol to 50, check creator-authority -> false, then re-promote carol to 75 -> gen 1 stays dead, gen 2 works.
      const state = env.rooms.get('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')
      const pl = state.find((e) => e.type === 'm.room.power_levels')
      pl.content.users[MXIDS[IDS.admin]] = 50
      pl.event_id = '$pl2'
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { valid: false })

      pl.content.users[MXIDS[IDS.admin]] = 75
      pl.event_id = '$pl3'
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { valid: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 2, matrixToken: 'tok-admin',
      })).text), { valid: true })

      // Simulate intervening departure+rejoin of owner between checks recorded in /messages history.
      clockRef.now += 1_000
      const ownerMember = state.find((e) => e.type === 'm.room.member' && e.state_key === MXIDS[IDS.owner])
      ownerMember.event_id = '$m_owner_rejoin'
      env.history.set('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', [
        { type: 'm.room.member', state_key: MXIDS[IDS.owner], content: { membership: 'join' }, event_id: '$m_owner_rejoin', origin_server_ts: clockRef.now },
        { type: 'm.room.member', state_key: MXIDS[IDS.owner], content: { membership: 'leave' }, event_id: '$m_owner_leave', origin_server_ts: clockRef.now - 100 },
      ])
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-owner',
      })).text), { valid: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/creator-authority', {
        creatorId: IDS.owner, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 2, matrixToken: 'tok-owner',
      })).text), { valid: true })
    } finally {
      env.close()
    }
  })

  test('redeem and link-status perform no live room reads, reject ended generations, enforce retries/maxUses, and keep post-purge replay markers', async () => {
    const clockRef = { now: 1_800_000_000_000 }
    const store = new GroupInviteStore(null, { clock: () => clockRef.now, receiptTtlMs: 60_000, markerTtlMs: 30 * 86_400_000 })
    const env = await makeGroupEnv({ clockRef, store })()
    try {
      const nowSec = Math.floor(clockRef.now / 1000)
      const link1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
      const link2 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2'
      const linkDemoted = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa9'
      const req1 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
      const req2 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'

      // Establish admin at generation 1, then demote admin to end generation 1.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', expectedAuthorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { allowed: true, authorityGeneration: 1 })
      const state = env.rooms.get('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')
      state.find((e) => e.type === 'm.room.power_levels').content.users[MXIDS[IDS.admin]] = 50
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-admin',
      })).text), { allowed: false })

      env.clientReads.length = 0

      // link-status and redeem reject links whose recorded creator generation ended, with zero live room reads.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/link-status', {
        linkId: linkDemoted,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.admin,
        authorityGeneration: 1,
      })).text), { usable: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant,
        linkId: linkDemoted,
        requestId: req1,
        challenge: 'challenge-endedgen-001',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.admin,
        authorityGeneration: 1,
      })).text), { ok: false })
      assert.equal(env.clientReads.length, 0)

      // Valid link-status and redeem (with maxUses: 1) issue a receipt with zero live room reads;
      // identical retry returns same receipt; substitution rejected.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/link-status', {
        linkId: link1,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.owner,
        authorityGeneration: 1,
      })).text), { usable: true })
      const redeemPayload = {
        applicantId: IDS.applicant,
        linkId: link1,
        requestId: req1,
        challenge: 'challenge-valid-00001',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.owner,
        authorityGeneration: 1,
        maxUses: 1,
        expiresAtSec: nowSec + 20 * 86_400,
      }
      const first = JSON.parse((await env.postGuard('/group-invites/redeem', redeemPayload)).text)
      assert.equal(first.ok, true)
      assert.ok(typeof first.receipt === 'string' && first.receipt.length >= 16)
      assert.equal(env.clientReads.length, 0)

      const retry = JSON.parse((await env.postGuard('/group-invites/redeem', redeemPayload)).text)
      assert.deepEqual(retry, first)

      // Challenge/requestId substitution rejected.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        ...redeemPayload,
        requestId: req2,
      })).text), { ok: false })

      // Second applicant blocked by maxUses: 1.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        ...redeemPayload,
        applicantId: IDS.applicant2,
        requestId: req2,
        challenge: 'challenge-second-0001',
      })).text), { ok: false })

      // Simulate 8 days passing (past 7-day request purge, before 20-day link expiry) and run purge.
      clockRef.now += 8 * 86_400_000
      await store.purgeExpired(clockRef.now)
      const afterPurgeSec = Math.floor(clockRef.now / 1000)

      // Post-purge replay markers still reject repeat applicant, reused challenge, and second applicant over maxUses.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        ...redeemPayload,
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3',
        challenge: 'challenge-repeat-0001',
        proofDeadlineSec: afterPurgeSec + 120,
      })).text), { ok: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        ...redeemPayload,
        applicantId: IDS.applicant2,
        requestId: req2,
        challenge: 'challenge-second-0002',
        proofDeadlineSec: afterPurgeSec + 120,
      })).text), { ok: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant2,
        linkId: link2,
        requestId: req2,
        challenge: 'challenge-valid-00001',
        authHash: AUTH_HASH,
        proofDeadlineSec: afterPurgeSec + 120,
      })).text), { ok: false })
    } finally {
      env.close()
    }
  })

  test('revoke requires admin >= 75 and whoami match and blocks redemption, link-status, and invite use', async () => {
    const clockRef = { now: 1_800_000_000_000 }
    const env = await makeGroupEnv({ clockRef })()
    try {
      const nowSec = Math.floor(clockRef.now / 1000)
      const linkId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3'
      const reqId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb4'

      // Non-admin cannot revoke; whoami mismatch cannot revoke.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/revoke', {
        linkId, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', actorId: IDS.member, matrixToken: 'tok-member',
      })).text), { acknowledged: false })
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/revoke', {
        linkId, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', actorId: IDS.owner, matrixToken: 'tok-admin',
      })).text), { acknowledged: false })

      // Redeem using the exact 6-field shape that Edge can send.
      const redeemed = JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant,
        linkId,
        requestId: reqId,
        challenge: 'challenge-revoke-0001',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
      })).text)
      assert.equal(redeemed.ok, true)

      // Another admin (power 75) revokes the link.
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/revoke', {
        linkId, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', actorId: IDS.admin, matrixToken: 'tok-admin',
      })).text), { acknowledged: true })

      // Unspent receipt is now rejected on m.room.member invite, link-status is false, and new redemptions are rejected.
      const inv = await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: redeemed.receipt, link_id: linkId, request_id: reqId },
      })
      assert.equal(inv.status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/link-status', {
        linkId, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', creatorId: IDS.owner, authorityGeneration: 1,
      })).text), { usable: false })

      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant2,
        linkId,
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb5',
        challenge: 'challenge-revoke-0002',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
      })).text), { ok: false })
    } finally {
      env.close()
    }
  })

  test('invite enforcement checks live admin/creator authority, banned/joined applicants, single-use/expiry/binding while preserving ordinary invites', async () => {
    const clockRef = { now: 1_800_000_000_000 }
    const env = await makeGroupEnv({ clockRef, receiptTtlMs: 30_000 })()
    try {
      const nowSec = Math.floor(clockRef.now / 1000)

      // 1. Ordinary group invite (does not claim to come from a link) follows existing invite-gate behaviour unchanged.
      const ordinary = await env.inviteMember('tok-member', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
        membership: 'invite',
      })
      assert.equal(ordinary.status, 200)
      // Besides the guard's own look at whether the room follows an older one.
      assert.equal(env.upstreamSeen.filter((r) => r.method !== 'GET').length, 1)
      env.upstreamSeen.length = 0

      // 2. Link-claimed m.room.member invite without a receipt is refused.
      const missingReceipt = await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
        membership: 'invite',
        'app.totality.group_invite': { link_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4' },
      })
      assert.equal(missingReceipt.status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      // 3. Banned and already-joined applicants are rejected at send enforcement even with a valid receipt.
      const bannedReceipt = JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.banned,
        linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaab1',
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
        challenge: 'challenge-banned-0001',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.owner,
        authorityGeneration: 1,
      })).text)
      assert.equal(bannedReceipt.ok, true)
      assert.equal((await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.banned], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: bannedReceipt.receipt },
      })).status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      const joinedReceipt = JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.joined,
        linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaab2',
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2',
        challenge: 'challenge-joined-0001',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.owner,
        authorityGeneration: 1,
      })).text)
      assert.equal(joinedReceipt.ok, true)
      assert.equal((await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.joined], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: joinedReceipt.receipt },
      })).status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      // 4. Issue a valid receipt for applicant1 and verify invite succeeds once, then replay fails.
      const r1 = JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant,
        linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4',
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb6',
        challenge: 'challenge-invite-0001',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
      })).text)
      assert.equal(r1.ok, true)

      // Wrong applicant cannot use r1.
      const wrongTarget = await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant2], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: r1.receipt },
      })
      assert.equal(wrongTarget.status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      // Non-admin sender cannot send link invite even with valid receipt.
      const nonAdminInvite = await env.inviteMember('tok-member', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: r1.receipt },
      })
      assert.equal(nonAdminInvite.status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      // Someone who left with more than a member's level still has it, so a link can't bring them back until it's lowered.
      const levels = env.rooms.get('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz').find((e) => e.type === 'm.room.power_levels').content.users
      for (const level of [75, 60, 51]) {
        levels[MXIDS[IDS.applicant]] = level
        assert.equal((await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
          membership: 'invite',
          'app.totality.group_invite': { receipt: r1.receipt },
        })).status, 403, `level ${level}`)
        assert.equal(env.upstreamSeen.length, 0)
      }
      // Apps from before custom roles leave a former member at 50, and still have to be able to ask them back.
      levels[MXIDS[IDS.applicant]] = 50

      // Admin sends invite via POST /invite with valid receipt -> 200, then replay fails -> 403.
      const accepted = await env.postInvite('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', {
        user_id: MXIDS[IDS.applicant],
        'app.totality.group_invite': { receipt: r1.receipt },
      })
      assert.equal(accepted.status, 200)
      assert.equal(env.upstreamSeen.length, 1)
      env.upstreamSeen.length = 0

      // Replayed receipt -> 403.
      const replayed = await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: r1.receipt },
      })
      assert.equal(replayed.status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      // 5. Expired receipt -> 403.
      const r2 = JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant2,
        linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5',
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb7',
        challenge: 'challenge-invite-0002',
        authHash: AUTH_HASH,
        proofDeadlineSec: nowSec + 120,
      })).text)
      assert.equal(r2.ok, true)

      clockRef.now += 31_000
      const expiredInvite = await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant2], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: r2.receipt },
      })
      assert.equal(expiredInvite.status, 403)
      assert.equal(env.upstreamSeen.length, 0)

      // 6. Creator demoted between syncs is caught at send enforcement with live client-API read.
      const afterDemoteSec = Math.floor(clockRef.now / 1000)
      assert.deepEqual(JSON.parse((await env.postGuard('/group-invites/authority', {
        userId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', expectedAuthorityGeneration: 1, matrixToken: 'tok-admin',
      })).text), { allowed: true, authorityGeneration: 1 })
      const r3 = JSON.parse((await env.postGuard('/group-invites/redeem', {
        applicantId: IDS.applicant,
        linkId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaab3',
        requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb8',
        challenge: 'challenge-demote-send-1',
        authHash: AUTH_HASH,
        proofDeadlineSec: afterDemoteSec + 120,
        groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz',
        creatorId: IDS.admin,
        authorityGeneration: 1,
      })).text)
      assert.equal(r3.ok, true)
      const state = env.rooms.get('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')
      const pl = state.find((e) => e.type === 'm.room.power_levels')
      pl.content.users[MXIDS[IDS.admin]] = 50
      pl.event_id = '$pl_demote_send'
      const demotedCreatorInvite = await env.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
        membership: 'invite',
        'app.totality.group_invite': { receipt: r3.receipt },
      })
      assert.equal(demotedCreatorInvite.status, 403)
      assert.equal(env.upstreamSeen.length, 0)
    } finally {
      env.close()
    }
  })

  test('replay store, authority generations, and revocations survive restarts', async () => {
    const dir = await mkdtemp(join(tmpdir(), 'matrix-guard-test-'))
    const clockRef = { now: 1_800_000_000_000 }
    try {
      const nowSec = Math.floor(clockRef.now / 1000)
      const linkKeep = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6'
      const linkSpent = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa7'
      const linkRevoked = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa8'

      let receiptKeep, receiptSpent
      const env1 = await makeGroupEnv({ dataDir: dir, clockRef, receiptTtlMs: 300_000 })()
      try {
        // Bump admin generation 1 -> 2 before restart.
        assert.deepEqual(JSON.parse((await env1.postGuard('/group-invites/authority', {
          userId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', expectedAuthorityGeneration: 1, matrixToken: 'tok-admin',
        })).text), { allowed: true, authorityGeneration: 1 })
        const state = env1.rooms.get('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')
        const pl = state.find((e) => e.type === 'm.room.power_levels')
        pl.content.users[MXIDS[IDS.admin]] = 50
        assert.deepEqual(JSON.parse((await env1.postGuard('/group-invites/authority', {
          userId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', matrixToken: 'tok-admin',
        })).text), { allowed: false })

        // Issue two receipts: spend one before restart, keep one unspent.
        receiptKeep = JSON.parse((await env1.postGuard('/group-invites/redeem', {
          applicantId: IDS.applicant,
          linkId: linkKeep,
          requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb8',
          challenge: 'challenge-persist-001',
          authHash: AUTH_HASH,
          proofDeadlineSec: nowSec + 120,
        })).text).receipt
        receiptSpent = JSON.parse((await env1.postGuard('/group-invites/redeem', {
          applicantId: IDS.applicant2,
          linkId: linkSpent,
          requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb9',
          challenge: 'challenge-persist-002',
          authHash: AUTH_HASH,
          proofDeadlineSec: nowSec + 120,
        })).text).receipt
        assert.equal((await env1.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant2], {
          membership: 'invite',
          'app.totality.group_invite': { receipt: receiptSpent },
        })).status, 200)

        // Revoke linkRevoked before restart.
        assert.deepEqual(JSON.parse((await env1.postGuard('/group-invites/revoke', {
          linkId: linkRevoked, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', actorId: IDS.owner, matrixToken: 'tok-owner',
        })).text), { acknowledged: true })
      } finally {
        env1.close()
      }

      // Start fresh guard instance against the same dataDir (simulating process restart).
      clockRef.now += 5_000
      const env2 = await makeGroupEnv({ dataDir: dir, clockRef, receiptTtlMs: 300_000 })()
      try {
        // Re-promote admin in upstream room: generation 1 must STILL be rejected after restart; generation 2 valid.
        const state = env2.rooms.get('!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz')
        state.find((e) => e.type === 'm.room.power_levels').content.users[MXIDS[IDS.admin]] = 75
        assert.deepEqual(JSON.parse((await env2.postGuard('/group-invites/creator-authority', {
          creatorId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 1, matrixToken: 'tok-admin',
        })).text), { valid: false })
        assert.deepEqual(JSON.parse((await env2.postGuard('/group-invites/creator-authority', {
          creatorId: IDS.admin, groupRoomId: '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', authorityGeneration: 2, matrixToken: 'tok-admin',
        })).text), { valid: true })

        // Spent receipt stays spent across restart.
        assert.equal((await env2.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant2], {
          membership: 'invite',
          'app.totality.group_invite': { receipt: receiptSpent },
        })).status, 403)
        assert.equal(env2.upstreamSeen.length, 0)

        // Unspent receipt survives restart and works once, then replay is rejected.
        assert.equal((await env2.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
          membership: 'invite',
          'app.totality.group_invite': { receipt: receiptKeep },
        })).status, 200)
        assert.equal((await env2.inviteMember('tok-owner', '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz', MXIDS[IDS.applicant], {
          membership: 'invite',
          'app.totality.group_invite': { receipt: receiptKeep },
        })).status, 403)

        // Revoked link stays revoked across restart.
        assert.deepEqual(JSON.parse((await env2.postGuard('/group-invites/redeem', {
          applicantId: IDS.applicant,
          linkId: linkRevoked,
          requestId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbb10',
          challenge: 'challenge-persist-003',
          authHash: AUTH_HASH,
          proofDeadlineSec: Math.floor(clockRef.now / 1000) + 120,
        })).text), { ok: false })
      } finally {
        env2.close()
      }
    } finally {
      await rm(dir, { recursive: true, force: true })
    }
  })
})

describe('ringing', () => {
  const NAMES = { 'token-leo': '@leo_m:usetotality.com', 'token-mia': '@mia_r:usetotality.com', 'token-odd': '@Odd!:usetotality.com' }
  const ROOMS = {
    '!two:usetotality.com': ['@leo_m:usetotality.com', '@mia_r:usetotality.com'],
    '!three:usetotality.com': ['@leo_m:usetotality.com', '@mia_r:usetotality.com', '@ana_k:usetotality.com'],
    '!alone:usetotality.com': ['@leo_m:usetotality.com'],
  }
  const CALL = '0b9c1f6e-5d6f-4a51-9a53-0d1f1b2c3d4e'
  const fresh = () => ({ room_id: '!two:usetotality.com', call_id: randomUUID() })
  let matrix, door, rings, reached, allowed, now

  before(async () => {
    // As the homeserver does, it shows a room's members only to someone in it.
    matrix = createServer((req, res) => {
      const user = NAMES[(req.headers.authorization ?? '').replace('Bearer ', '')]
      const reply = (status, body) => { res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(body)) }
      if (!user) return reply(401, { errcode: 'M_UNKNOWN_TOKEN' })
      if (req.url.startsWith('/_matrix/client/v3/account/whoami')) return reply(200, { user_id: user })
      const room = /\/rooms\/([^/]+)\/joined_members/.exec(req.url)?.[1]
      const members = room && ROOMS[decodeURIComponent(room)]
      if (members) return members.includes(user) ? reply(200, { joined: Object.fromEntries(members.map((m) => [m, {}])) }) : reply(403, { errcode: 'M_FORBIDDEN' })
      reached.push(req.url)
      reply(404, { errcode: 'M_UNRECOGNIZED' })
    }).listen(0)
    await new Promise((r) => matrix.once('listening', r))
  })
  after(() => matrix.close())

  async function open({ ringing = true } = {}) {
    rings = []; reached = []; allowed = true; now = 1_800_000_000_000
    door?.close()
    door = createServer(guard({
      upstream: `http://127.0.0.1:${matrix.address().port}`, serverName: SERVER, clock: () => now,
      gate: async (sender, names) => {
        if (allowed === 'down') throw new Error('down')
        return Object.fromEntries(names.map((name) => [name, allowed]))
      },
      ringPhones: ringing ? async (ring) => { rings.push(ring) } : null,
    })).listen(0)
    await new Promise((r) => door.once('listening', r))
  }
  after(() => door?.close())
  const ask = (body = { room_id: '!two:usetotality.com', call_id: CALL }, { token = 'token-leo', method = 'POST' } = {}) =>
    fetch(`http://127.0.0.1:${door.address().port}${RING}`, {
      method, headers: token ? { authorization: `Bearer ${token}` } : {},
      ...(method === 'POST' ? { body: typeof body === 'string' ? body : JSON.stringify(body) } : {}),
    })

  test('rings the other person in a chat of two, and never the caller', async () => {
    await open()
    assert.equal((await ask()).status, 200)
    const back = fresh()
    assert.equal((await ask(back, { token: 'token-mia' })).status, 200)
    assert.deepEqual(rings, [
      { username: 'mia_r', room: '!two:usetotality.com', call: CALL },
      { username: 'leo_m', room: '!two:usetotality.com', call: back.call_id },
    ])
    assert.deepEqual(reached, [], 'the homeserver never sees it')
  })

  test('someone blocked, or not allowed to message them, rings nobody and is told nothing', async () => {
    await open()
    const rang = await ask()
    allowed = false
    const refused = await ask(fresh())
    assert.equal(refused.status, rang.status)
    assert.equal(await refused.text(), await rang.text())
    assert.equal(rings.length, 1)
  })

  test('a group, an empty chat and a room the caller is not in ring nobody', async () => {
    await open()
    for (const room_id of ['!three:usetotality.com', '!alone:usetotality.com', '!unknown:usetotality.com']) {
      assert.equal((await ask({ room_id, call_id: CALL })).status, 200)
    }
    ROOMS['!others:usetotality.com'] = ['@mia_r:usetotality.com', '@ana_k:usetotality.com']
    assert.equal((await ask({ room_id: '!others:usetotality.com', call_id: CALL })).status, 200)
    assert.deepEqual(rings, [])
  })

  test('needs a sign-in, a room here and a call ID', async () => {
    await open()
    assert.equal((await ask(undefined, { token: null })).status, 401)
    assert.equal((await ask(undefined, { token: 'token-odd' })).status, 403)
    assert.equal((await ask(undefined, { method: 'GET' })).status, 405)
    for (const body of ['nope', {}, { room_id: '!two:elsewhere.org', call_id: CALL }, { room_id: '!two:usetotality.com', call_id: 'abc' }]) {
      assert.equal((await ask(body)).status, 400)
    }
    assert.deepEqual(rings, [])
  })

  test('when the gate is down nobody rings', async () => {
    await open()
    allowed = 'down'
    assert.equal((await ask()).status, 503)
    assert.deepEqual(rings, [])
  })

  test('one call rings once in a chat, however often and by whoever it is asked for', async () => {
    await open()
    assert.equal((await ask()).status, 200)
    const again = await ask({ room_id: '!two:usetotality.com', call_id: CALL.toUpperCase() })
    assert.equal(again.status, 200)
    assert.equal(await again.text(), '{}')
    assert.equal((await ask(undefined, { token: 'token-mia' })).status, 200)
    assert.equal(rings.length, 1)
    // One the gate couldn't answer for never rang, so it may be asked for again.
    const call = fresh()
    allowed = 'down'
    assert.equal((await ask(call)).status, 503)
    allowed = true
    assert.equal((await ask(call)).status, 200)
    assert.equal(rings.length, 2)
  })

  test('one chat can be rung only so often, refused calls counted too', async () => {
    await open()
    allowed = false
    for (let n = 0; n < RINGS_PER_CHAT; n++) assert.equal((await ask(fresh())).status, 200)
    allowed = true
    assert.equal((await ask(fresh())).status, 429)
    assert.equal((await ask(fresh(), { token: 'token-mia' })).status, 200, 'the other person can still call back')
    now += 10 * 60 * 1000
    assert.equal((await ask(fresh())).status, 200)
    assert.equal(rings.length, 2)
  })

  test('and one account only so often in an hour, whatever the chats', async () => {
    await open()
    for (let n = 0; n < RINGS_PER_HOUR; n++) assert.equal((await ask({ room_id: `!room${n}:usetotality.com`, call_id: CALL })).status, 200)
    assert.equal((await ask(fresh())).status, 429)
    now += 60 * 60 * 1000
    assert.equal((await ask(fresh())).status, 200)
  })

  test('is off without the push secret', async () => {
    await open({ ringing: false })
    assert.equal((await ask()).status, 404)
    assert.deepEqual(reached, [])
  })
})

test('internal account deletion checks Tuwunel group ownership and requires deactivation ack (GAP-05)', async () => {
  const secret = 't'.repeat(32)
  const mxid = '@alice:usetotality.com'
  let retry = false, confirmed = false
  const upstream = createServer((req, res) => {
    if (retry && req.method === 'POST') {
      res.writeHead(409)
      return res.end('{}')
    }
    if (req.url.includes('/admin/v2/users/')) return res.end(JSON.stringify({ deactivated: confirmed }))
    res.writeHead(200, { 'Content-Type': 'application/json' })
    if (req.url.includes('/joined_rooms')) {
      return res.end(JSON.stringify({ joined_rooms: ['!grp:usetotality.com'] }))
    }
    if (req.url.includes('/state')) {
      return res.end(JSON.stringify({
        state: [
          { type: 'm.room.create', state_key: '', sender: mxid, content: { room_version: '12' } },
          { type: 'm.room.topic', state_key: '', content: { topic: 'app.totality.groups.v1' } },
          { type: 'm.room.name', state_key: '', content: { name: 'Climbing' } },
          { type: 'm.room.power_levels', state_key: '', content: { users: {} } },
        ],
      }))
    }
    if (req.method === 'POST' && req.url.includes('/deactivate/')) {
      return res.end(JSON.stringify({ id_server_unbind_result: 'success' }))
    }
    res.end(JSON.stringify({}))
  })
  await new Promise((resolve) => upstream.listen(0, '127.0.0.1', resolve))
  const door = createServer(guard({
    upstream: `http://127.0.0.1:${upstream.address().port}`,
    serverName: 'usetotality.com',
    gate: async () => ({}),
    accountDeletionSecret: secret,
    matrixAdminToken: 'tuwunel-admin-tok',
  }))
  await new Promise((resolve) => door.listen(0, '127.0.0.1', resolve))
  const base = `http://127.0.0.1:${door.address().port}`
  try {
    assert.equal((await fetch(`${base}/internal/account-deletion/owned-groups/${encodeURIComponent(mxid)}`)).status, 401)
    const ownedRes = await fetch(`${base}/internal/account-deletion/owned-groups/${encodeURIComponent(mxid)}`, {
      headers: { Authorization: `Bearer ${secret}` },
    })
    assert.equal(ownedRes.status, 200)
    assert.deepEqual(await ownedRes.json(), { ok: true, store: 'matrix', mxid, owned: [{ roomId: '!grp:usetotality.com', name: 'Climbing' }] })

    const deactRes = await fetch(`${base}/internal/account-deletion/deactivate/${encodeURIComponent(mxid)}`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${secret}` },
    })
    assert.equal(deactRes.status, 200)
    assert.deepEqual(await deactRes.json(), { deleted: true, store: 'matrix', mxid })
    retry = true
    const again = () => fetch(deactRes.url, { method: 'POST', headers: { Authorization: 'Bearer ' + secret } })
    assert.equal((await again()).status, 503)
    confirmed = true
    assert.equal((await again()).status, 200)
  } finally {
    await new Promise((resolve) => door.close(resolve))
    await new Promise((resolve) => upstream.close(resolve))
  }
})

test('optional deletion credentials cannot stop chat startup', async () => {
  const { deletionKey } = await import('./guard.mjs')
  for (const key of [undefined, '', 'x'.repeat(31)]) {
    const messages = []
    assert.equal(deletionKey(key, line => messages.push(line)), null)
    assert.equal(messages.length, 1)
    assert.match(messages[0], /deletion is off/)
  }
  const good = randomUUID()
  assert.equal(deletionKey(good, assert.fail), good)
})
