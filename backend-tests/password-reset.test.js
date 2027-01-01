import { test, before } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { newDatabase, newUser, as, signIn, addFactor } from './harness.js'

let db, n = 0
before(async () => { db = await newDatabase() })
const KEY = randomBytes(32).toString('hex'), OTHER = randomBytes(32).toString('hex')
/** Someone with a recovery key, as an account has once its backup is up. */
const person = async (backedUp = true) => {
  n += 1
  const u = await newUser(db, `reset_${n}`)
  if (backedUp) await as(db, u, (q) => q('insert into public.key_backups (owner_id, key_id, backup) values ($1, $2, $3)', [u.id, randomBytes(16).toString('hex'), '{}']))
  return { ...u, name: `reset_${n}` }
}
const proof = (method, age = 0) => ({ method, timestamp: Math.floor(Date.now()/1000) - age })
const setKey = (s, key) => as(db, s && { ...s, claims: {
  amr: [proof('password'), ...(s.claims?.aal === 'aal2' ? [proof('totp')] : [])], ...s.claims
} },  async (q) => (await q('select public.set_password_reset_key($1, $2) as r', [s?.id ?? null, key]))[0].r)
const service = async (sql, params) => db.transaction(async (tx) => {
  await tx.exec('set local role service_role')
  return (await tx.query(sql, params)).rows[0]?.r
})
const lookup = (name) => service('select public.password_reset_lookup($1) as r', [name])
const challenge = () => randomBytes(32).toString('hex')
const claim = (u, key = KEY, given = challenge()) => service('select public.password_reset_claim($1, $2, $3) as r', [u.id, key, given])
const refused = (u, given) => service('select public.password_reset_refused($1, $2) as r', [u.id, given])
const setPassword = (u, hash) => db.query('update auth.users set encrypted_password = $2 where id = $1', [u.id, hash])
const sessions = async (u) => (await db.query('select id from auth.sessions where user_id = $1', [u.id])).rows.length

test('a key goes on file once and is never replaced', async () => {
  const u = await person()
  assert.equal(await lookup(u.name), null)
  assert.equal(await setKey(u, KEY), true)
  assert.equal(await setKey(u, KEY), true, 'the same key again is fine')
  assert.equal(await setKey(u, OTHER), false, 'another key is refused, and the iPhone is told')
  assert.deepEqual(await lookup(u.name.toUpperCase()), { user: u.id, key: KEY })
})

test('it needs a recovery key, a live session and a whole key', async () => {
  const none = await person(false), u = await person()
  await assert.rejects(setKey(none, KEY), /no recovery key/)
  for (const bad of [null, '', 'zz'.repeat(32), KEY.slice(2)]) await assert.rejects(setKey(u, bad), /bad key/)
  await assert.rejects(setKey(null, KEY), /permission denied/)
  await db.query('delete from auth.sessions where user_id = $1', [u.id])
  await assert.rejects(setKey(u, KEY), /not signed in/)
  assert.equal(await lookup(u.name), null)
})

test('with two-factor on, a password alone can\'t put one there', async () => {
  const u = await person()
  await addFactor(db, u)
  await assert.rejects(setKey(u, KEY), /not signed in/)
  assert.equal(await setKey({ ...u, claims: { aal: 'aal2' } }, KEY), true)
})

test('a new password clears a key someone else put there, and only a new password does', async () => {
  const u = await person(), other = await person()
  await setPassword(u, 'old')
  await setKey(u, OTHER)
  await setKey(other, KEY)
  await setPassword(u, 'old')
  await db.query(`update auth.users set email = email where id = $1`, [u.id])
  assert.ok(await lookup(u.name))
  await setPassword(u, 'new')
  assert.equal(await lookup(u.name), null)
  assert.ok(await lookup(other.name), 'nobody else\'s goes')
  assert.equal(await setKey(u, KEY), true, 'the owner\'s own goes back')
})

const withTwoFactor = async () => {
  const u = await person()
  await signIn(db, u)
  await setKey(u, KEY)
  await addFactor(db, u)
  await db.query(`insert into private.two_factor_resets (owner_id, reset_key, factors)
    select $1, decode($2, 'hex'), array_agg(id) from auth.mfa_factors where user_id = $1`, [u.id, KEY])
  return u
}
const wayBack = async (u) => {
  const back = await signIn(db, u)
  return (await service('select public.two_factor_reset_begin($1, $2) as r', [u.id, back.session])).state
}

test('a reset ends this account\'s sessions with the password, and the recovery key stops replacing a code', async () => {
  const u = await withTwoFactor(), other = await person()
  assert.equal(await claim(u), true)
  assert.ok(await sessions(u) > 0, 'nothing ends before the password is new')
  await setPassword(u, 'reset')
  assert.equal(await sessions(u), 0)
  assert.equal(await sessions(other), 1)
  assert.equal(await wayBack(u), 'no_key')
  assert.equal((await db.query('select 1 from auth.mfa_factors where user_id = $1', [u.id])).rows.length, 1, 'two-factor itself stays on')
})

test('a reset the account server refuses changes nothing, and neither does it later', async () => {
  const u = await withTwoFactor(), before = await sessions(u)
  const given = challenge()
  await claim(u, KEY, given)
  await refused(u, given)
  assert.equal(await sessions(u), before)
  assert.notEqual(await wayBack(u), 'no_key')
  assert.ok(await lookup(u.name), 'they can try again')
  await setPassword(u, 'changed the usual way')
  assert.ok(await sessions(u) > 0)
  assert.notEqual(await wayBack(u), 'no_key')
})

test('two resets at once each end every session, and one refused doesn\'t speak for the other', async () => {
  const u = await person(), first = challenge(), second = challenge(), third = challenge()
  await setKey(u, KEY)
  for (const given of [first, second, third]) assert.equal(await claim(u, KEY, given), true)
  await refused(u, third)
  await setPassword(u, 'first')
  await signIn(db, u)
  assert.equal(await sessions(u), 1)
  await setPassword(u, 'second')
  assert.equal(await sessions(u), 0)
})

test('a challenge works once, and only with the key on file', async () => {
  const u = await person(), given = challenge()
  await setKey(u, KEY)
  assert.equal(await claim(u, OTHER, given), false)
  assert.equal(await claim(u, KEY, given), true)
  assert.equal(await claim(u, KEY, given), false)
  await setPassword(u, 'reset')
  assert.equal(await claim(u, KEY), false, 'the key went with the old password')
  const back = await signIn(db, u)
  await setKey({ ...u, ...back }, KEY)
  assert.equal(await claim(u, KEY, given), false, 'not even once the same key is back')
  assert.equal(await claim(u, KEY), true)
  await assert.rejects(claim(u, KEY, 'nope'), /bad challenge/)
})

test('a key made for one account never goes on file under another', async () => {
  const u = await person(), other = await person()
  await assert.rejects(as(db, u, (q) => q('select public.set_password_reset_key($1, $2)', [other.id, KEY])), /not yours/)
  assert.equal(await lookup(u.name), null)
})

test('nobody signed in or out can read the keys or use the reset function\'s steps', async () => {
  const u = await person(), other = await person()
  await setKey(u, KEY)
  for (const who of [u, other, null]) {
    await assert.rejects(as(db, who, q => q('select public.password_reset_attempt($1,$2)', [challenge(), challenge()])), /permission denied/)
    await assert.rejects(as(db, who, q => q('select * from private.reset_attempts')), /permission denied/)
    await assert.rejects(as(db, who, (q) => q('select * from private.password_resets')), /permission denied/)
    await assert.rejects(as(db, who, (q) => q('select public.password_reset_lookup($1)', [u.name])), /permission denied/)
    await assert.rejects(as(db, who, (q) => q('select * from private.password_reset_uses')), /permission denied/)
    await assert.rejects(as(db, who, (q) => q('select public.password_reset_claim($1, $2, $3)', [u.id, KEY, challenge()])), /permission denied/)
    await assert.rejects(as(db, who, (q) => q('select public.password_reset_refused($1, $2)', [u.id, challenge()])), /permission denied/)
  }
  assert.equal(await sessions(u), 1)
})

test('deleting the account takes the key with it', async () => {
  const u = await person()
  await setKey(u, KEY)
  await db.query('delete from auth.users where id = $1', [u.id])
  assert.equal((await db.query('select 1 from private.password_resets where owner_id = $1', [u.id])).rows.length, 0)
})

test('a stolen session cannot enroll a reset key even with a refreshed token or old aal2', async () => {
  const u = await person()
  const enroll = (...amr) => setKey({ ...u, claims: { aal: 'aal2', amr } }, OTHER)
  for (const entry of [proof('password',901),proof('password',-90),proof('token_refresh')])
    await assert.rejects(enroll(entry), /fresh sign-in/)
  await assert.rejects(enroll(), /fresh sign-in/)
  await addFactor(db,u)
  await assert.rejects(enroll(proof('password'),proof('totp',301)), /fresh sign-in/)
  assert.equal(await lookup(u.name), null)
  assert.equal(await enroll(proof('password'),proof('totp')), true)
  assert.equal(await enroll(), true)
})

test('rolling reset limits reject the sixth account and twenty-first address attempt', async () => {
  const account = challenge(), address = challenge()
  const take = (a,b) => service('select public.password_reset_attempt($1,$2) as r',[a,b])
  for (let i=0;i<5;i++) assert.equal(await take(account,address), true)
  assert.equal(await take(account,challenge()), false)
  for (let i=5;i<20;i++) assert.equal(await take(challenge(),address), true)
  assert.equal(await take(challenge(),address), false)
  await db.exec("update private.reset_attempts set created_at=now()-interval '61 minutes'")
  assert.equal(await take(account,address), true)
  assert.equal((await db.query('select * from private.reset_attempts')).rows.length,21)
  await db.exec("update private.reset_attempts set created_at=now()-interval '25 hours'")
  assert.equal(await take(account,address), true)
  assert.equal((await db.query('select * from private.reset_attempts')).rows.length,1)
})
