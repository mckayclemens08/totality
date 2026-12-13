import { after, before, describe, test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer, request } from 'node:http'
import { classify, guard, invitees, liveGate, localpart, MAX_BODY, INVITES_PER_HOUR } from './guard.mjs'

const SERVER = 'usetotality.com'
const TOKENS = { 'token-leo': '@leo_m:usetotality.com', 'token-mia': '@mia_r:usetotality.com' }
// Mia takes messages from anyone who isn't Leo; Leo takes them from everyone.
const allows = (sender, to) => !(sender === 'leo_m' && to === 'mia_r')

let upstream, front, seen, gateCalls, gateDown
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
    } finally {
      up.close(); g.close()
    }
  })
})
