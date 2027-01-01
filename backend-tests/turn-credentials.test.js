import { test, before, beforeEach } from 'node:test'
import assert from 'node:assert/strict'
import { newDatabase, newUser, as } from './harness.js'

// The function itself, exactly as deployed. Only Deno, the account server and Cloudflare are stood in for;
// the count of passes is the real one, in the real migration.
let db, serve, cloudflare, account, counting
const SECRETS = {
  SUPABASE_URL: 'https://project.test', SUPABASE_ANON_KEY: 'public', SUPABASE_SERVICE_ROLE_KEY: 'service',
  CLOUDFLARE_TURN_KEY_ID: 'stand-in-key', CLOUDFLARE_TURN_API_TOKEN: 'stand-in-token',
}
const PASS = { iceServers: [{ urls: ['stun:relay.test:3478', 'turns:relay.test:5349', 'https://elsewhere.test'], username: 'u', credential: 'c' }] }
const json = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
const reserve = (owner) => db.transaction(async (tx) => {
  await tx.exec('set local role service_role')
  return (await tx.query('select public.turn_pass_reserve($1) as r', [owner])).rows[0].r
})
const load = async (env) => {
  globalThis.Deno = { env: { get: (name) => env[name] }, serve: (handler) => { serve = handler } }
  await import(`../supabase/functions/turn-credentials/index.ts?${Math.random()}`)
}
const token = (claims) => `Bearer head.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.signature`
const ask = (claims = { aal: 'aal1' }, method = 'POST') => serve(new Request('https://project.test/functions/v1/turn-credentials', {
  method, headers: claims ? { Authorization: token(claims) } : {},
}))
const setAside = async () => Number((await db.query('select coalesce(sum(reserved_bytes), 0) as n from private.turn_relay_days')).rows[0].n)

before(async () => {
  db = await newDatabase()
  globalThis.fetch = async (url, init) => {
    if (url === 'https://project.test/auth/v1/user') return account ? json(account) : json({}, 401)
    if (url === 'https://project.test/rest/v1/rpc/turn_pass_reserve') {
      assert.equal(init.headers.Authorization, 'Bearer service')
      return counting ? json(await reserve(JSON.parse(init.body).p_owner)) : json({}, 500)
    }
    assert.equal(url, 'https://rtc.live.cloudflare.com/v1/turn/keys/stand-in-key/credentials/generate-ice-servers')
    cloudflare.push(JSON.parse(init.body))
    return json(PASS, 201)
  }
})
beforeEach(async () => {
  await db.exec('delete from private.turn_relay_days; delete from private.turn_relay_people')
  cloudflare = []
  counting = true
  account = { id: (await newUser(db, null)).id }
  await load(SECRETS)
})

test('someone signed in gets a pass for two hours, and what it could use is set aside', async () => {
  const answer = await ask()
  assert.equal(answer.status, 200)
  assert.equal(answer.headers.get('Cache-Control'), 'no-store')
  assert.equal(answer.headers.get('X-Second-Step'), '1')
  assert.deepEqual(await answer.json(), {
    iceServers: [{ urls: ['stun:relay.test:3478', 'turns:relay.test:5349'], username: 'u', credential: 'c' }], ttl: 7200,
  })
  assert.deepEqual(cloudflare, [{ ttl: 7200 }])
  assert.equal(await setAside(), 100_000_000)
})

test('nobody signed out, and nobody who has only given a password when two-factor is on', async () => {
  assert.equal((await ask(null)).status, 401)
  account.factors = [{ id: 'f', status: 'verified' }]
  assert.equal((await ask({ aal: 'aal1' })).status, 401)
  assert.equal(cloudflare.length, 0)
  assert.equal(await setAside(), 0)
  assert.equal((await ask({ aal: 'aal2' })).status, 200)
  account = null
  assert.equal((await ask()).status, 401)
  assert.equal((await ask({}, 'GET')).status, 405)
})

test('each person has their own limit, and it holds when the function restarts', async () => {
  for (let i = 0; i < 20; i++) assert.equal((await ask()).status, 200)
  await load(SECRETS)
  assert.equal((await ask()).status, 429)
  assert.equal(cloudflare.length, 20)
  assert.equal(await setAside(), 2_000_000_000, 'a refusal sets nothing aside')
  const tired = account
  account = { id: (await newUser(db, null)).id }
  assert.equal((await ask()).status, 200, 'someone else can still call')

  account = tired
  await db.query(`update private.turn_relay_people set hour_start = hour_start - interval '61 minutes' where owner_id = $1`, [tired.id])
  assert.equal((await ask()).status, 200, 'an hour later they can too')
  await db.query('update private.turn_relay_people set day_passes = 60, hour_passes = 0 where owner_id = $1', [tired.id])
  assert.equal((await ask()).status, 429, 'but not more than 60 in a day')
})

test('it stops at 900 GB in any 31 days, for everyone', async () => {
  const day = (ago, bytes) => db.query(
    `insert into private.turn_relay_days values ((now() at time zone 'UTC')::date - $1::int, $2)`, [ago, bytes])
  await day(31, 900_000_000_000)
  assert.equal((await ask()).status, 200, 'what was used before that is over')
  await day(30, 899_800_000_000)
  assert.equal((await ask()).status, 200, 'the last of it')
  const refused = await ask()
  assert.equal(refused.status, 429)
  assert.deepEqual(await refused.json(), { error: 'monthly_cap_reached' })
  assert.equal(cloudflare.length, 2)
})

test('two calls at once cannot both take the last pass', async () => {
  await db.query(`insert into private.turn_relay_days values ((now() at time zone 'UTC')::date, 899900000000)`)
  const answers = await Promise.all([ask(), ask(), ask()])
  assert.deepEqual(answers.map((a) => a.status).sort(), [200, 429, 429])
})

test('no pass when the count or the key is missing', async () => {
  counting = false
  assert.equal((await ask()).status, 503)
  counting = true
  await load({ ...SECRETS, CLOUDFLARE_TURN_API_TOKEN: undefined })
  assert.equal((await ask()).status, 503)
  assert.equal(cloudflare.length, 0)
  assert.equal(await setAside(), 0)
})

test('only the server can count, and nobody can read the count', async () => {
  const u = await newUser(db, null)
  for (const who of [u, null]) {
    await assert.rejects(as(db, who, (q) => q('select public.turn_pass_reserve($1)', [u.id])), /permission denied/)
    for (const table of ['turn_relay_days', 'turn_relay_people']) {
      await assert.rejects(as(db, who, (q) => q(`select * from private.${table}`)), /permission denied/)
    }
  }
  await assert.rejects(db.transaction(async (tx) => {
    await tx.exec('set local role service_role')
    await tx.query('select * from private.turn_relay_people')
  }), /permission denied/)
})

test("someone's count goes with their account, and a day after their last pass", async () => {
  const people = async () => (await db.query('select owner_id from private.turn_relay_people')).rows.map((r) => r.owner_id)
  await ask()
  const first = account.id
  account = { id: (await newUser(db, null)).id }
  await ask()
  assert.equal((await people()).length, 2)
  await db.query(`update private.turn_relay_people set day_start = now() - interval '25 hours', hour_start = now() - interval '25 hours' where owner_id = $1`, [first])
  await ask()
  assert.deepEqual(await people(), [account.id])
  await db.query('delete from auth.users where id = $1', [account.id])
  assert.deepEqual(await people(), [])
})
