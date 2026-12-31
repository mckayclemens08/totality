import { describe, test } from 'node:test'
import assert from 'node:assert/strict'
import { generateKeyPairSync, randomUUID, sign, verify } from 'node:crypto'
import { mkdtemp, readFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Readable } from 'node:stream'
import { APNs, CALL_SECONDS, DEVICE_DAYS, MATRIX_NOTIFY, VISIBLE_PER_MINUTE, messageAlert, MAX_DEVICES, POKES_PER_MINUTE, PushGate, PushStore, QUIET_SECONDS, WAKE, accountFrom, addressHash, apnsToken, googleKeys, rememberingSignIns } from './push.mjs'

const MCKAY = { name: 'mckayclemens', id: randomUUID() }
const DANA = { name: 'dana_whitfield', id: randomUUID() }
const signIns = new Map([['token-mckay', MCKAY], ['token-dana', DANA]])
const phone = (n) => n.toString(16).padStart(64, '0')
const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' })

function fakeApple(answers = {}) {
  const sent = []
  const request = async (host, headers, body) => {
    const token = headers[':path'].split('/').pop()
    sent.push({ host, headers, body, token })
    return answers[`${host} ${token}`] ?? answers[token] ?? { status: 200 }
  }
  return { sent, apns: new APNs({ key: privateKey, keyId: 'KEY1234567', teamId: 'TEAM123456', topic: 'app.totality.ios', request }) }
}

async function newGate({ answers, clock, pushGate, previousPushGate, refuseUnstamped, alertSecret, callSecret, deletionSecret } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'totality-push-'))
  const store = new PushStore(root, { clock })
  const apple = fakeApple(answers)
  const gate = new PushGate({ checkSignIn: async (token) => signIns.get(token) ?? null, store, apns: apple.apns, ...(clock ? { clock } : {}), ...(pushGate ? { pushGate } : {}), ...(previousPushGate ? { previousPushGate } : {}), ...(refuseUnstamped ? { refuseUnstamped } : {}), ...(alertSecret ? { alertSecret } : {}), ...(callSecret ? { callSecret } : {}), ...(deletionSecret ? { deletionSecret } : {}) })
  return { root, store, gate, sent: apple.sent }
}

const call = (gate, path, { token = 'token-mckay', body, method = 'POST' } = {}) =>
  gate.respond({
    method, path, headers: token ? { authorization: `Bearer ${token}` } : {},
    body: Readable.from(body === undefined ? [] : [Buffer.from(typeof body === 'string' ? body : JSON.stringify(body))]),
  })

describe('accounts', () => {
  test('only Totality accounts count', () => {
    assert.deepEqual(accountFrom({ id: MCKAY.id, email: 'mckayclemens@totality.invalid' }), MCKAY)
    assert.equal(accountFrom({ id: MCKAY.id, email: 'someone@gmail.com' }), null)
    assert.equal(accountFrom({ id: 'nope', email: 'mckayclemens@totality.invalid' }), null)
  })
})

describe('registering a phone', () => {
  test('needs a sign-in', async () => {
    const { gate } = await newGate()
    assert.equal((await call(gate, '/push/device', { token: null, body: { token: phone(1), sandbox: true } })).status, 401)
    assert.equal((await call(gate, '/push/device', { token: 'forged', body: { token: phone(1), sandbox: true } })).status, 401)
  })

  test('takes only a real-looking token and says which Apple host', async () => {
    const { gate } = await newGate()
    for (const body of [{ token: 'abc', sandbox: true }, { token: phone(1) }, { token: 'AB'.repeat(32), sandbox: false }, 'not json']) {
      assert.equal((await call(gate, '/push/device', { body })).status, 400)
    }
    assert.equal((await call(gate, '/push/device', { body: { token: 'a'.repeat(2_000), sandbox: true } })).status, 400)
  })

  test('other paths and methods are refused', async () => {
    const { gate } = await newGate()
    assert.equal((await call(gate, '/push/device', { method: 'GET' })).status, 405)
    assert.equal((await call(gate, '/push/devices', {})).status, 404)
    assert.equal((await call(gate, '/push/health', { method: 'GET', token: null })).status, 200)
  })

  test('is kept on disk and survives a restart', async () => {
    const { root, gate } = await newGate()
    assert.equal((await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })).status, 204)
    const again = new PushStore(root)
    assert.deepEqual((await again.devices(MCKAY.id)).map((d) => d.token), [phone(1)])
    const text = await readFile(join(root, 'push.json'), 'utf8')
    assert.ok(!text.includes('mckayclemens'), 'no username on disk')
  })

  test('a phone belongs to one account at a time', async () => {
    const { gate, store } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(1), sandbox: true } })
    assert.deepEqual(await store.devices(MCKAY.id), [])
    assert.equal((await store.devices(DANA.id)).length, 1)
  })

  test('an account keeps at most MAX_DEVICES, newest first', async () => {
    let now = 1_000_000
    const { gate, store } = await newGate({ clock: () => now })
    for (let n = 1; n <= MAX_DEVICES + 2; n++) {
      now += 1
      await call(gate, '/push/device', { body: { token: phone(n), sandbox: false } })
    }
    const kept = (await store.devices(MCKAY.id)).map((d) => d.token)
    assert.equal(kept.length, MAX_DEVICES)
    assert.ok(!kept.includes(phone(1)) && !kept.includes(phone(2)))
  })

  test('a phone not seen for DEVICE_DAYS is dropped', async () => {
    let now = Date.now()
    const { gate, store } = await newGate({ clock: () => now })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    now += (DEVICE_DAYS + 1) * 24 * 60 * 60 * 1000
    assert.deepEqual(await store.devices(MCKAY.id), [])
  })

  test('removing only touches your own phones', async () => {
    const { gate, store } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    assert.equal((await call(gate, '/push/device/remove', { token: 'token-dana', body: { token: phone(1) } })).status, 204)
    assert.equal((await store.devices(MCKAY.id)).length, 1)
    await call(gate, '/push/device/remove', { body: { token: phone(1) } })
    assert.deepEqual(await store.devices(MCKAY.id), [])
  })
})

describe('waking phones', () => {
  test('sends an empty silent push to each of the account’s phones', async () => {
    const { gate, sent } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    await call(gate, '/push/device', { body: { token: phone(2), sandbox: false } })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(3), sandbox: false } })
    assert.equal(await gate.wake([MCKAY.id]), 2)
    assert.deepEqual(sent.map((s) => s.host).sort(), ['api.push.apple.com', 'api.sandbox.push.apple.com'])
    for (const { headers, body } of sent) {
      assert.equal(headers['apns-push-type'], 'background')
      assert.equal(headers['apns-priority'], '5')
      assert.equal(headers['apns-topic'], 'app.totality.ios')
      assert.deepEqual(body, WAKE)
    }
    assert.deepEqual(JSON.parse(WAKE), { aps: { 'content-available': 1 } })
  })

  test('forgets a token Apple says is gone', async () => {
    const { gate, store } = await newGate({ answers: { [phone(1)]: { status: 410 }, [phone(2)]: { status: 400, reason: 'BadDeviceToken' }, [phone(3)]: { status: 500 } } })
    for (const n of [1, 2, 3]) await call(gate, '/push/device', { body: { token: phone(n), sandbox: false } })
    assert.equal(await gate.wake([MCKAY.id]), 0)
    assert.deepEqual((await store.devices(MCKAY.id)).map((d) => d.token), [phone(3)])
  })

  test('tries the other Apple service before forgetting a bad token', async () => {
    const { gate, store, sent } = await newGate({ answers: { [`api.sandbox.push.apple.com ${phone(1)}`]: { status: 400, reason: 'BadDeviceToken' } } })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    assert.equal(await gate.wake([MCKAY.id]), 1)
    assert.deepEqual(sent.map((s) => s.host), ['api.sandbox.push.apple.com', 'api.push.apple.com'])
    assert.deepEqual((await store.devices(MCKAY.id)).map((d) => d.token), [phone(1)])
  })

  test('sends nothing while the Apple key is missing', async () => {
    const root = await mkdtemp(join(tmpdir(), 'totality-push-'))
    const gate = new PushGate({ checkSignIn: async (t) => signIns.get(t) ?? null, store: new PushStore(root) })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    assert.equal(await gate.wake([MCKAY.id]), 0)
  })
})

describe("Apple's sign-in token", () => {
  test('is an ES256 JWT for the team, made again after 45 minutes', () => {
    const token = apnsToken({ key: privateKey, keyId: 'KEY1234567', teamId: 'TEAM123456', now: 1_700_000_000_000 })
    const [head, claims, signature] = token.split('.')
    assert.deepEqual(JSON.parse(Buffer.from(head, 'base64url')), { alg: 'ES256', kid: 'KEY1234567' })
    assert.deepEqual(JSON.parse(Buffer.from(claims, 'base64url')), { iss: 'TEAM123456', iat: 1_700_000_000 })
    assert.ok(verify('sha256', Buffer.from(`${head}.${claims}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(signature, 'base64url')))

    let now = 0
    const apns = new APNs({ key: privateKey, keyId: 'K', teamId: 'T', topic: 'x', clock: () => now, request: async () => ({ status: 200 }) })
    const first = apns.bearer()
    now += 44 * 60_000
    assert.equal(apns.bearer(), first)
    now += 2 * 60_000
    assert.notEqual(apns.bearer(), first)
  })
})

// Google's side, with a key made for the test.
const google = generateKeyPairSync('rsa', { modulusLength: 2048 })
const stranger = generateKeyPairSync('rsa', { modulusLength: 2048 })
const CLIENT = '973899545310-test.apps.googleusercontent.com'
const AUDIENCE = 'https://usetotality.com/push/gmail/notify'
const SENDER = 'gmail-push@totality-test.iam.gserviceaccount.com'
const ADDRESS_KEY = 'k'.repeat(48)
const seconds = () => Math.floor(Date.now() / 1000)
function jwt(claims, { key = google.privateKey, kid = 'g1', alg = 'RS256' } = {}) {
  const part = (v) => Buffer.from(JSON.stringify(v)).toString('base64url')
  const data = `${part({ alg, kid, typ: 'JWT' })}.${part({ iss: 'https://accounts.google.com', iat: seconds(), exp: seconds() + 3600, ...claims })}`
  return `${data}.${sign('RSA-SHA256', Buffer.from(data), key).toString('base64url')}`
}
const idToken = (email, extra = {}) => jwt({ aud: CLIENT, email, email_verified: true, ...extra })
const pubsubToken = (extra = {}) => jwt({ aud: AUDIENCE, email: SENDER, email_verified: true, ...extra })
const note = (emailAddress, historyId = 9_876_543) => ({
  message: { data: Buffer.from(JSON.stringify({ emailAddress, historyId })).toString('base64'), messageId: '1', publishTime: new Date().toISOString() },
  subscription: 'projects/totality-test/subscriptions/gmail-push',
})

async function gmailGate({ clock = Date.now } = {}) {
  const made = await newGate({ clock })
  const timers = []
  made.gate.gmail = { addressKey: ADDRESS_KEY, keys: async (kid) => (kid === 'g1' ? google.publicKey : null), clientIDs: [CLIENT], pubsubAudience: AUDIENCE, pubsubSender: SENDER }
  made.gate.clock = clock
  made.gate.later = (fn, ms) => timers.push({ fn, ms })
  made.timers = timers
  return made
}
const notify = async (gate, body, token = pubsubToken()) => {
  const answer = await call(gate, '/push/gmail/notify', { token, body })
  await gate.waking
  return answer.status
}

describe('linking a Gmail address', () => {
  test('needs a Totality sign-in and a Google ID token for that address', async () => {
    const { gate, store } = await gmailGate()
    assert.equal((await call(gate, '/push/gmail/link', { token: null, body: { idToken: idToken('mckay@gmail.com') } })).status, 401)
    for (const bad of [
      idToken('mckay@gmail.com', { email_verified: false }),
      idToken('mckay@gmail.com', { aud: 'someone-else.apps.googleusercontent.com' }),
      idToken('mckay@gmail.com', { iss: 'https://evil.example' }),
      idToken('mckay@gmail.com', { exp: seconds() - 3600 }),
      jwt({ aud: CLIENT, email: 'mckay@gmail.com', email_verified: true }, { key: stranger.privateKey }),
      jwt({ aud: CLIENT, email: 'mckay@gmail.com', email_verified: true }, { kid: 'unknown' }),
      jwt({ aud: CLIENT, email: 'mckay@gmail.com', email_verified: true }, { alg: 'none' }),
      'not.a.jwt', undefined,
    ]) {
      assert.equal((await call(gate, '/push/gmail/link', { body: { idToken: bad } })).status, 403)
    }
    assert.equal((await call(gate, '/push/gmail/link', { body: { idToken: idToken('McKay@Gmail.com') } })).status, 204)
    assert.deepEqual(await store.linked(addressHash(ADDRESS_KEY, 'mckay@gmail.com')), [MCKAY.id])
  })

  test('keeps only a keyed hash of the address', async () => {
    const { gate, root } = await gmailGate()
    await call(gate, '/push/gmail/link', { body: { idToken: idToken('mckay@gmail.com') } })
    const text = await readFile(join(root, 'push.json'), 'utf8')
    assert.ok(!text.toLowerCase().includes('mckay'), 'no address on disk')
    assert.notEqual(addressHash(ADDRESS_KEY, 'mckay@gmail.com'), addressHash('other'.repeat(10), 'mckay@gmail.com'))
  })

  test('unlinking only removes your own link', async () => {
    const { gate, store } = await gmailGate()
    await call(gate, '/push/gmail/link', { body: { idToken: idToken('mckay@gmail.com') } })
    await call(gate, '/push/gmail/unlink', { token: 'token-dana', body: { address: 'mckay@gmail.com' } })
    assert.deepEqual(await store.linked(addressHash(ADDRESS_KEY, 'mckay@gmail.com')), [MCKAY.id])
    await call(gate, '/push/gmail/unlink', { body: { address: 'mckay@gmail.com' } })
    assert.deepEqual(await store.linked(addressHash(ADDRESS_KEY, 'mckay@gmail.com')), [])
  })

  test('is off until the server has its Gmail settings', async () => {
    const { gate } = await newGate()
    assert.equal((await call(gate, '/push/gmail/link', { body: { idToken: idToken('mckay@gmail.com') } })).status, 503)
    assert.equal((await call(gate, '/push/gmail/notify', { token: pubsubToken(), body: note('mckay@gmail.com') })).status, 503)
  })
})

describe("Google's Pub/Sub note", () => {
  test('wakes the phones linked to that address, and only those', async () => {
    const { gate, sent } = await gmailGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(2), sandbox: false } })
    await call(gate, '/push/gmail/link', { body: { idToken: idToken('mckay@gmail.com') } })
    assert.equal(await notify(gate, note('mckay@gmail.com')), 204)
    assert.deepEqual(sent.map((s) => s.token), [phone(1)])
    assert.deepEqual(sent[0].body, WAKE)
  })

  test('has to be signed by Google for this endpoint, as the Gmail sender', async () => {
    const { gate, sent } = await gmailGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    await call(gate, '/push/gmail/link', { body: { idToken: idToken('mckay@gmail.com') } })
    for (const bad of [
      pubsubToken({ aud: 'https://elsewhere.example/push' }),
      pubsubToken({ email: 'attacker@evil.iam.gserviceaccount.com' }),
      pubsubToken({ email_verified: false }),
      pubsubToken({ exp: seconds() - 3600 }),
      jwt({ aud: AUDIENCE, email: SENDER, email_verified: true }, { key: stranger.privateKey }),
      idToken('mckay@gmail.com'),
    ]) {
      assert.equal(await notify(gate, note('mckay@gmail.com'), bad), 401)
    }
    assert.equal((await call(gate, '/push/gmail/notify', { token: null, body: note('mckay@gmail.com') })).status, 401)
    assert.equal(sent.length, 0)
  })

  test('answers the same for an unknown address or a broken note', async () => {
    const { gate, sent } = await gmailGate()
    assert.equal(await notify(gate, note('nobody@gmail.com')), 204)
    assert.equal(await notify(gate, { message: { data: 'not base64 json' } }), 204)
    assert.equal(await notify(gate, {}), 204)
    assert.equal(sent.length, 0)
  })

  test('a burst of notes becomes one push now and one at the end of the quiet gap', async () => {
    let now = Date.now()
    const { gate, sent, timers } = await gmailGate({ clock: () => now })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    await call(gate, '/push/gmail/link', { body: { idToken: idToken('mckay@gmail.com') } })
    for (let i = 0; i < 5; i++) {
      await notify(gate, note('mckay@gmail.com', 100 + i))
      now += 1000
    }
    assert.equal(sent.length, 1)
    assert.equal(timers.length, 1)
    assert.ok(timers[0].ms > 0 && timers[0].ms <= QUIET_SECONDS * 1000)
    now += QUIET_SECONDS * 1000
    timers[0].fn()
    await gate.waking
    assert.equal(sent.length, 2)
  })
})

describe('mail arriving', () => {
  const SECRET = 'm'.repeat(32)
  const mckay = '11111111-1111-4111-8111-111111111111'

  test('wakes only that account, with an empty push', async () => {
    const { gate, sent } = await newGate()
    gate.mailSecret = SECRET
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(2), sandbox: false } })
    const account = await gate.store.accountNamed('dana_whitfield')
    assert.equal((await call(gate, '/push/mail', { token: SECRET, body: { account } })).status, 204)
    await gate.waking
    assert.deepEqual(sent.map((s) => s.token), [phone(2)])
    assert.deepEqual(JSON.parse(sent[0].body), JSON.parse(WAKE))
  })

  test('needs the mail server\'s secret, and is off without one', async () => {
    const { gate, sent } = await newGate()
    assert.equal((await call(gate, '/push/mail', { token: SECRET, body: { account: mckay } })).status, 401)
    gate.mailSecret = SECRET
    for (const token of [null, 'token-mckay', 'x'.repeat(32)]) {
      assert.equal((await call(gate, '/push/mail', { token, body: { account: mckay } })).status, 401)
    }
    for (const account of ['dana_whitfield', 5, undefined]) {
      assert.equal((await call(gate, '/push/mail', { token: SECRET, body: { account } })).status, 400)
    }
    assert.equal(sent.length, 0)
  })
})

describe('pokes', () => {
  async function pokeGate() {
    let now = Date.now()
    const made = await newGate({ clock: () => now })
    const timers = []
    made.gate.later = (fn, ms) => timers.push({ fn, ms })
    await call(made.gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    await call(made.gate, '/push/device', { token: 'token-dana', body: { token: phone(2), sandbox: false } })
    return { ...made, timers, tick: (ms) => { now += ms } }
  }
  const poke = (gate, to, token = 'token-mckay') => call(gate, '/push/poke', { token, body: { to } })

  test('wakes the named account with an empty push, and never the one poking', async () => {
    const { gate, sent } = await pokeGate()
    assert.equal((await poke(gate, ['dana_whitfield', 'mckayclemens'])).status, 204)
    await gate.waking
    assert.deepEqual(sent.map((s) => s.token), [phone(2)])
    assert.deepEqual(JSON.parse(sent[0].body), JSON.parse(WAKE))
  })

  test('needs a sign-in and well-formed names', async () => {
    const { gate, sent } = await pokeGate()
    assert.equal((await poke(gate, ['dana_whitfield'], null)).status, 401)
    for (const to of [[], ['Dana Whitfield'], 'dana_whitfield', Array(21).fill('dana_whitfield'), [5]]) {
      assert.equal((await poke(gate, to)).status, 400)
    }
    assert.equal(sent.length, 0)
  })

  test('answers the same for a name with no phone', async () => {
    const { gate, sent } = await pokeGate()
    assert.equal((await poke(gate, ['nobody_here'])).status, 204)
    await gate.waking
    assert.equal(sent.length, 0)
  })

  test('a burst wakes once now and once after the quiet gap', async () => {
    const { gate, sent, timers, tick } = await pokeGate()
    for (let i = 0; i < 4; i++) { await poke(gate, ['dana_whitfield']); await gate.waking; tick(1000) }
    assert.equal(sent.length, 1)
    assert.equal(timers.length, 1)
    tick(QUIET_SECONDS * 1000)
    timers[0].fn()
    await gate.waking
    assert.equal(sent.length, 2)
  })

  test('is limited per account per minute', async () => {
    const { gate, tick } = await pokeGate()
    for (let i = 0; i < POKES_PER_MINUTE / 20; i++) assert.equal((await poke(gate, Array(20).fill('dana_whitfield'))).status, 204)
    assert.equal((await poke(gate, ['dana_whitfield'])).status, 429)
    tick(60_000)
    assert.equal((await poke(gate, ['dana_whitfield'])).status, 204)
  })

  test('keeps no username on disk, and forgets names after a restart without a key', async () => {
    const { root, gate } = await pokeGate()
    assert.ok(!(await readFile(join(root, 'push.json'), 'utf8')).includes('dana_whitfield'))
    assert.equal(await new PushStore(root).accountNamed('dana_whitfield'), null)
    const key = Buffer.alloc(32, 7)
    const keyed = new PushStore(root, { nameKey: key })
    await keyed.addDevice(DANA.id, phone(2), false, 'dana_whitfield')
    assert.equal(await new PushStore(root, { nameKey: key }).accountNamed('dana_whitfield'), DANA.id)
  })
})

describe('the Matrix push gateway', () => {
  const note = (devices) => ({ notification: { event_id: '$e', room_id: '!r:usetotality.com', counts: { unread: 1 }, devices } })
  const matrix = (gate, body) => call(gate, MATRIX_NOTIFY, { token: null, body })

  test('wakes a registered phone and rejects any other pushkey', async () => {
    const { gate, sent } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    const answer = await matrix(gate, note([
      { app_id: 'app.totality.ios', pushkey: phone(1) },
      { app_id: 'app.totality.ios', pushkey: phone(9) },
      { app_id: 'someone.else', pushkey: phone(1) },
    ]))
    await gate.waking
    assert.equal(answer.status, 200)
    assert.deepEqual(JSON.parse(answer.body).rejected, [phone(9), phone(1)])
    assert.deepEqual(sent.map((s) => [s.token, s.host]), [[phone(1), 'api.sandbox.push.apple.com']])
    assert.deepEqual(JSON.parse(sent[0].body), JSON.parse(WAKE))
    const health = JSON.parse((await call(gate, '/push/health', { method: 'GET', token: null })).body)
    assert.deepEqual(health.matrix, { received: 3, woken: 1, rejected: 2, stamped: 0, old: 0, unstamped: 0, forged: 0, apnsSent: 1, apnsFailed: 0 })
    // Public health never reveals server settings (S24).
    assert.equal('persistentNameKey' in health, false)
    assert.equal('refuseUnstamped' in health, false)

    const root = await mkdtemp(join(tmpdir(), 'push-health-persistent-'))
    const store = new PushStore(root, { nameKey: Buffer.alloc(32, 7) })
    const keyedGate = new PushGate({ checkSignIn: async () => null, store, pushGate: 'g'.repeat(40), refuseUnstamped: true })
    const keyedHealth = JSON.parse((await call(keyedGate, '/push/health', { method: 'GET', token: null })).body)
    assert.equal('persistentNameKey' in keyedHealth, false)
    assert.equal('refuseUnstamped' in keyedHealth, false)
  })

  test('with a gate secret, wakes only for notes carrying it, and says nothing about forged ones', async () => {
    const secret = 'g'.repeat(40)
    const { gate, sent } = await newGate({ pushGate: secret })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    const forged = await matrix(gate, note([
      { app_id: 'app.totality.ios', pushkey: phone(1), data: { totality_gate: 'wrong'.repeat(8) } },
      { app_id: 'app.totality.ios', pushkey: phone(9), data: { totality_gate: 'wrong'.repeat(8) } },
    ]))
    await gate.waking
    assert.deepEqual(JSON.parse(forged.body).rejected, [])
    assert.equal(sent.length, 0)
    await matrix(gate, note([{ app_id: 'app.totality.ios', pushkey: phone(1), data: { totality_gate: secret } }]))
    await gate.waking
    assert.equal(sent.length, 1)
  })

  test('an old unstamped pusher is served until refusing is turned on, then refused so the homeserver drops it', async () => {
    const serving = await newGate({ pushGate: 'g'.repeat(40) })
    await call(serving.gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    await matrix(serving.gate, note([{ app_id: 'app.totality.ios', pushkey: phone(1) }]))
    await serving.gate.waking
    assert.equal(serving.sent.length, 1)
    const refusing = await newGate({ pushGate: 'g'.repeat(40), refuseUnstamped: true })
    await call(refusing.gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    const late = await matrix(refusing.gate, note([{ app_id: 'app.totality.ios', pushkey: phone(1) }]))
    assert.deepEqual(JSON.parse(late.body).rejected, [phone(1)])
    assert.equal(refusing.sent.length, 0)
    const { matrix: counts } = JSON.parse((await refusing.gate.respond({ method: 'GET', path: '/push/health' })).body)
    assert.deepEqual([counts.unstamped, counts.rejected, counts.woken], [1, 1, 0])
  })

  test('keeps nothing from the note', async () => {
    const { root, gate } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    await matrix(gate, note([{ app_id: 'app.totality.ios', pushkey: phone(1) }]))
    await gate.waking
    const text = await readFile(join(root, 'push.json'), 'utf8')
    assert.ok(!text.includes('!r:') && !text.includes('$e'))
  })

  const secret = 's'.repeat(40)
  const stampedNote = (n = 1) => note([{ app_id: 'app.totality.ios', pushkey: phone(n), data: { totality_gate: secret } }])

  test('a phone with the notification extension gets an alert for every message, with only the two IDs', async () => {
    const { root, gate, sent } = await newGate({ pushGate: secret })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true, visible: true } })
    await matrix(gate, stampedNote())
    await matrix(gate, stampedNote())
    await gate.waking
    assert.equal(sent.length, 2)
    for (const { headers, body } of sent) {
      assert.equal(headers['apns-push-type'], 'alert')
      assert.equal(headers['apns-priority'], '10')
      assert.deepEqual(JSON.parse(body), {
        aps: { alert: { title: 'Totality', body: 'New message' }, 'mutable-content': 1 },
        room_id: '!r:usetotality.com', event_id: '$e',
      })
    }
    const text = await readFile(join(root, 'push.json'), 'utf8')
    assert.ok(!text.includes('!r:') && !text.includes('$e'))
  })

  test('a newer room, whose address names no server, gets visible alerts too', async () => {
    const { gate, sent } = await newGate({ pushGate: secret })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true, visible: true } })
    const room = '!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz'
    const body = stampedNote()
    body.notification.room_id = room
    await matrix(gate, body)
    await gate.waking
    assert.equal(sent[0].headers['apns-push-type'], 'alert')
    assert.equal(JSON.parse(sent[0].body).room_id, room)
  })

  test('visible alerts need the homeserver stamp and are limited per minute', async () => {
    const unstamped = await newGate()
    await call(unstamped.gate, '/push/device', { body: { token: phone(1), sandbox: true, visible: true } })
    await matrix(unstamped.gate, note([{ app_id: 'app.totality.ios', pushkey: phone(1) }]))
    await unstamped.gate.waking
    assert.deepEqual(unstamped.sent.map((s) => s.headers['apns-push-type']), ['background'])
    const { gate, sent } = await newGate({ pushGate: secret })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true, visible: true } })
    for (let i = 0; i < VISIBLE_PER_MINUTE + 3; i++) await matrix(gate, stampedNote())
    await gate.waking
    assert.equal(sent.filter((s) => s.headers['apns-push-type'] === 'alert').length, VISIBLE_PER_MINUTE)
  })

  test('an older phone, or a note with odd IDs, still gets only the silent wake', async () => {
    const { gate, sent } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(2), sandbox: true, visible: true } })
    await matrix(gate, note([{ app_id: 'app.totality.ios', pushkey: phone(1) }]))
    await matrix(gate, { notification: { event_id: '$e', room_id: 'not a room <script>', devices: [{ app_id: 'app.totality.ios', pushkey: phone(2) }] } })
    await gate.waking
    assert.deepEqual(sent.map((s) => [s.token, s.headers['apns-push-type']]), [[phone(1), 'background'], [phone(2), 'background']])
    assert.ok(sent.every((s) => s.body.equals(Buffer.from(JSON.stringify({ aps: { 'content-available': 1 } })))))
    assert.equal((await call(gate, '/push/device', { body: { token: phone(3), sandbox: true, visible: 'yes' } })).status, 400)
  })

  test('turns away a malformed or oversized note', async () => {
    const { gate, sent } = await newGate()
    assert.equal((await matrix(gate, 'nope')).status, 400)
    assert.equal((await matrix(gate, note(Array(21).fill({ app_id: 'app.totality.ios', pushkey: phone(1) })))).status, 400)
    assert.equal((await call(gate, MATRIX_NOTIFY, { token: null, method: 'GET' })).status, 405)
    assert.equal(sent.length, 0)
  })
})

describe("Google's keys", () => {
  test('are fetched once, and again for a new key ID at most once a minute', async () => {
    let now = 0
    let loads = 0
    const jwk = { ...google.publicKey.export({ format: 'jwk' }), kid: 'g1' }
    const load = async () => { loads += 1; return { ok: true, headers: new Headers({ 'cache-control': 'public, max-age=20000' }), json: async () => ({ keys: [jwk] }) } }
    const keys = googleKeys({ load, clock: () => now })
    now = 100_000
    assert.ok(await keys('g1'))
    assert.ok(await keys('g1'))
    assert.equal(loads, 1)
    assert.equal(await keys('g2'), null)
    assert.equal(loads, 1)
    now += 61_000
    assert.equal(await keys('g2'), null)
    assert.equal(loads, 2)
  })
})

describe('alerts to the owner', () => {
  const alertSecret = 'a'.repeat(40)
  const alert = { username: 'mckayclemens', title: 'Mail is down', body: 'It has not answered since 10:02 UTC.' }

  test('only the alerts service can send one, never a signed-in account', async () => {
    const { gate, sent } = await newGate({ alertSecret })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    for (const token of [null, 'token-mckay', 'b'.repeat(40)]) assert.equal((await call(gate, '/push/alert', { token, body: alert })).status, 401)
    const off = await newGate()
    assert.equal((await call(off.gate, '/push/alert', { token: alertSecret, body: alert })).status, 401)
    assert.equal(sent.length, 0)
  })

  test('it reaches every phone of the one account named, as a visible alert', async () => {
    const { gate, sent } = await newGate({ alertSecret })
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: false } })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(2), sandbox: false } })
    assert.equal((await call(gate, '/push/alert', { token: alertSecret, body: alert })).status, 200)
    assert.deepEqual(sent.map((one) => one.token), [phone(1)])
    assert.equal(JSON.parse(sent[0].body).aps.alert.title, 'Mail is down')
    assert.equal(JSON.parse(sent[0].body)['totality.open'], 'activity')
    assert.equal(sent[0].headers['apns-push-type'], 'alert')
  })

  test('ordinary push device registration echoes its random UUID as recipient in Matrix alerts', async () => {
    const pushGate = 'g'.repeat(32)
    const { gate, sent } = await newGate({ pushGate })
    const reg = randomUUID()
    assert.equal((await call(gate, '/push/device', { body: { token: phone(3), sandbox: false, visible: true, registration: reg } })).status, 204)
    const room = '!abc123:usetotality.com'
    const event = '$evt123:usetotality.com'
    const reply = await call(gate, MATRIX_NOTIFY, {
      token: null,
      body: {
        notification: {
          room_id: room,
          event_id: event,
          devices: [{ app_id: 'app.totality.ios', pushkey: phone(3), data: { totality_gate: pushGate } }],
        },
      },
    })
    assert.equal(reply.status, 200)
    assert.equal(sent.length, 1)
    assert.equal(JSON.parse(sent[0].body).recipient, reg)
  })

  test('previous gate key wakes silently without counting as forged; unknown stamp wakes nothing and counts as forged', async () => {
    const pushGate = 'n'.repeat(32)
    const previousPushGate = 'p'.repeat(32)
    const { gate, sent } = await newGate({ pushGate, previousPushGate })
    await call(gate, '/push/device', { body: { token: phone(4), sandbox: false, visible: true } })
    const room = '!rot123:usetotality.com'
    const event = '$evrot:usetotality.com'
    await call(gate, MATRIX_NOTIFY, {
      token: null,
      body: { notification: { room_id: room, event_id: event, devices: [{ app_id: 'app.totality.ios', pushkey: phone(4), data: { totality_gate: previousPushGate } }] } },
    })
    await gate.waking
    assert.equal(gate.matrixStats.old, 1)
    assert.equal(gate.matrixStats.forged, 0)
    assert.equal(sent.length, 1)
    assert.equal(sent[0].headers['apns-push-type'], 'background')

    await call(gate, MATRIX_NOTIFY, {
      token: null,
      body: { notification: { room_id: room, event_id: event, devices: [{ app_id: 'app.totality.ios', pushkey: phone(4), data: { totality_gate: 'x'.repeat(32) } }] } },
    })
    await gate.waking
    const health = JSON.parse((await call(gate, '/push/health', { method: 'GET', token: null })).body)
    assert.equal(health.matrix.forged, 1)
    assert.equal(health.matrix.old, 1)
    assert.equal(sent.length, 1)
  })

  test('it says so when nothing could be sent', async () => {
    const { gate } = await newGate({ alertSecret })
    assert.equal((await call(gate, '/push/alert', { token: alertSecret, body: alert })).status, 503)
    assert.equal((await call(gate, '/push/alert', { token: alertSecret, body: { title: 'x' } })).status, 400)
  })
})

test('only a sign-in that gave a code is remembered', async () => {
  const token = (aal) => `h.${Buffer.from(JSON.stringify({ aal })).toString('base64url')}.s`
  let twoFactorOn = false, asked = 0
  const check = rememberingSignIns(async (t) => { asked += 1; return t === token('aal1') && twoFactorOn ? null : { name: 'mckayclemens' } })
  await check(token('aal2')); await check(token('aal2'))
  assert.equal(asked, 1)
  assert.ok(await check(token('aal1')))
  twoFactorOn = true
  assert.equal(await check(token('aal1')), null)
})

test('a password alone is refused once two-factor is on (docs/two-factor-security.md)', () => {
  const token = (claims) => `h.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.s`
  const user = { id: '0f0e0d0c-0b0a-4908-8706-050403020100', email: 'mckayclemens@totality.invalid' }
  const on = { ...user, factors: [{ status: 'verified', factor_type: 'totp' }] }
  assert.ok(accountFrom(user, token({ aal: 'aal1' })), 'off: a password is enough')
  assert.ok(accountFrom({ ...user, factors: [{ status: 'unverified' }] }, token({ aal: 'aal1' })), 'not finished setting up')
  assert.ok(accountFrom(on, token({ aal: 'aal2' })))
  for (const bad of [token({ aal: 'aal1' }), token({}), token(null), 'not-a-token', undefined]) assert.equal(accountFrom(on, bad), null, String(bad))
})

describe('calls', () => {
  const secret = 'call-secret-call-secret-call-secret'
  const room = '!abc123:usetotality.com'
  const id = randomUUID()
  const registration = randomUUID()
  const invite = { username: 'dana_whitfield', room, call: id }

  test('a call token is kept apart from the ordinary one, and only it rings', async () => {
    const { gate, store, sent } = await newGate({ callSecret: secret })
    await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(1), sandbox: false } })
    assert.equal((await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(2), sandbox: false, registration } })).status, 204)
    assert.deepEqual((await store.devices(DANA.id)).map((d) => d.token), [phone(1)])
    assert.deepEqual((await store.devices(DANA.id, 'calls')).map((d) => d.token), [phone(2)])
    assert.equal(await store.device(phone(2)), null, 'a call token is no Matrix pushkey')
    const before = Math.floor(Date.now() / 1000)
    assert.equal((await call(gate, '/push/call', { token: secret, body: invite })).status, 204)
    await gate.waking
    assert.equal(sent.length, 1)
    assert.equal(sent[0].token, phone(2))
    assert.equal(sent[0].headers['apns-push-type'], 'voip')
    assert.equal(sent[0].headers['apns-topic'], 'app.totality.ios.voip')
    assert.equal(sent[0].headers['apns-priority'], '10')
    const lasts = Number(sent[0].headers['apns-expiration']) - before
    assert.ok(lasts >= CALL_SECONDS && lasts <= CALL_SECONDS + 5, 'Apple drops it once the caller has given up')
    // An ordinary wake never reaches the call token, which would have to ring for it.
    await gate.wake([DANA.id])
    assert.deepEqual(sent.slice(1).map((s) => s.token), [phone(1)])
  })

  test('the push says which room, which call and when, and nothing else', async () => {
    const { gate, sent } = await newGate({ callSecret: secret, clock: () => 1_800_000_000_500 })
    await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(2), sandbox: false, registration } })
    await call(gate, '/push/call', { token: secret, body: { ...invite, caller: 'mckayclemens', words: 'hello' } })
    await gate.waking
    assert.deepEqual(JSON.parse(sent[0].body), { aps: {}, room_id: room, call_id: id, registration, sent: 1_800_000_000 })
  })

  test('only the guard can ring anyone', async () => {
    const { gate, sent } = await newGate({ callSecret: secret })
    await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(2), sandbox: false, registration } })
    for (const token of ['token-mckay', 'token-dana', 'wrong', null]) {
      assert.equal((await call(gate, '/push/call', { token, body: invite })).status, 401)
    }
    assert.equal((await call(gate, '/push/call', { token: secret, method: 'GET' })).status, 405)
    const off = await newGate()
    assert.equal((await call(off.gate, '/push/call', { token: secret, body: invite })).status, 401)
    assert.equal(sent.length, 0)
  })

  test('turns away a malformed call, and answers the same for someone with no phone', async () => {
    const { gate, sent } = await newGate({ callSecret: secret })
    for (const body of [{}, 'not json', { ...invite, room: 'abc' }, { ...invite, call: 'abc' }, { ...invite, username: 'Dana!' }, { ...invite, room: ['!a:b'] }]) {
      assert.equal((await call(gate, '/push/call', { token: secret, body })).status, 400)
    }
    assert.equal((await call(gate, '/push/call', { token: secret, body: invite })).status, 204)
    assert.equal(sent.length, 0)
  })

  test('a call token belongs to one account at a time, and only its owner removes it', async () => {
    const { gate, store } = await newGate()
    await call(gate, '/push/voip', { body: { token: phone(2), sandbox: true, registration } })
    await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(2), sandbox: true, registration } })
    assert.deepEqual(await store.devices(MCKAY.id, 'calls'), [])
    await call(gate, '/push/voip/remove', { body: { token: phone(2) } })
    assert.equal((await store.devices(DANA.id, 'calls')).length, 1)
    await call(gate, '/push/voip/remove', { token: 'token-dana', body: { token: phone(2) } })
    assert.deepEqual(await store.devices(DANA.id, 'calls'), [])
    assert.equal((await call(gate, '/push/voip', { token: null, body: { token: phone(2), sandbox: true, registration } })).status, 401)
    for (const body of [{ registration }, { sandbox: true }, { sandbox: true, registration: 'abc' }]) {
      assert.equal((await call(gate, '/push/voip', { body: { token: phone(2), ...body } })).status, 400)
    }
  })

  test('each phone gets back its own registration, and the newest one', async () => {
    const { gate, sent } = await newGate({ callSecret: secret })
    const [first, second, other] = [randomUUID(), randomUUID(), randomUUID()]
    for (const [n, made] of [[2, first], [2, second], [3, other]]) {
      await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(n), sandbox: false, registration: made } })
    }
    await call(gate, '/push/call', { token: secret, body: invite })
    await gate.waking
    assert.deepEqual(Object.fromEntries(sent.map((s) => [s.token, JSON.parse(s.body).registration])), { [phone(2)]: second, [phone(3)]: other })
  })

  test('signing out of alerts leaves the call token, and the other way round', async () => {
    const { gate, store } = await newGate()
    await call(gate, '/push/device', { body: { token: phone(1), sandbox: true } })
    await call(gate, '/push/voip', { body: { token: phone(2), sandbox: true, registration } })
    await call(gate, '/push/device/remove', { body: { token: phone(1) } })
    assert.equal(await store.accountNamed('mckayclemens'), MCKAY.id)
    await call(gate, '/push/voip/remove', { body: { token: phone(2) } })
    assert.equal(await store.accountNamed('mckayclemens'), null, 'no phone left, so no name either')
  })

  test('forgets a call token Apple says is gone, and keeps the rest over a restart', async () => {
    const { root, gate, store } = await newGate({ callSecret: secret, answers: { [phone(2)]: { status: 410 } } })
    await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(2), sandbox: false, registration } })
    await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(3), sandbox: false, registration } })
    await call(gate, '/push/call', { token: secret, body: invite })
    await gate.waking
    assert.deepEqual((await store.devices(DANA.id, 'calls')).map((d) => d.token), [phone(3)])
    assert.deepEqual((await new PushStore(root).devices(DANA.id, 'calls')).map((d) => d.token), [phone(3)])
  })
})

test('admin account deletion removes devices, call tokens, names, and gmail links with explicit ack (GAP-05)', async () => {
  const secret = 'q'.repeat(32)
  const registration = randomUUID()
  const { root, gate, store } = await newGate({ deletionSecret: secret })
  await call(gate, '/push/device', { token: 'token-dana', body: { token: phone(1), sandbox: true } })
  await call(gate, '/push/voip', { token: 'token-dana', body: { token: phone(2), sandbox: true, registration } })
  await store.link('gmail-hash-1', DANA.id)
  assert.equal((await gate.respond({ method: 'DELETE', path: `/push/admin/accounts/${DANA.id}`, headers: { authorization: 'Bearer wrong' } })).status, 401)
  const ok = await gate.respond({ method: 'DELETE', path: `/push/admin/accounts/${DANA.id}`, headers: { authorization: `Bearer ${secret}` } })
  assert.equal(ok.status, 200)
  assert.deepEqual(JSON.parse(ok.body.toString('utf8')), { deleted: true, store: 'push_tokens', account: DANA.id })
  const reloaded = new PushStore(root)
  assert.deepEqual(await reloaded.devices(DANA.id, 'devices'), [])
  assert.deepEqual(await reloaded.devices(DANA.id, 'calls'), [])
  assert.deepEqual(await reloaded.linked('gmail-hash-1'), [])
})
