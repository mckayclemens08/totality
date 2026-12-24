import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { newDatabase, newUser, as, signIn, addObject, addFactor } from './harness.js'

const check = readFileSync(new URL('../scripts/check-schema-invariants.sql', import.meta.url), 'utf8')
let db, n = 0
before(async () => { db = await newDatabase() })
const person = async () => { n += 1; return newUser(db, `two_${n}`) }
const KEY = randomBytes(32).toString('hex'), OTHER = randomBytes(32).toString('hex')
/** The same session as Supabase's token describes it: a password alone, or a password and a code. */
const passwordOnly = (s) => ({ ...s, claims: { aal: 'aal1', amr: [{ method: 'password', timestamp: Math.floor(Date.now() / 1000) }] } })
const withCode = (s, secondsAgo = 0) => ({ ...s, claims: { aal: 'aal2', amr: [{ method: 'totp', timestamp: Math.floor(Date.now() / 1000) - secondsAgo }] } })
const setKey = (s, key) => as(db, s, (q) => q('select public.set_two_factor_reset_key($1)', [key]))
const getKey = (s) => as(db, s, async (q) => (await q('select public.two_factor_reset_key() as k'))[0].k)
/** Runs as the edge function does, with the service role. */
const service = async (sql, params) => db.transaction(async (tx) => {
  await tx.exec('set local role service_role')
  return (await tx.query(sql, params)).rows[0]?.r
})
const begin = (s) => service('select public.two_factor_reset_begin($1, $2) as r', [s.id, s.session])
const take = (s) => service('select public.two_factor_reset_take($1, $2) as r', [s.id, s.session])
const endOthers = (s) => service('select public.two_factor_reset_end_others($1, $2) as r', [s.id, s.session])
const preRequest = (s) => as(db, s, (q) => q('select gate.check_session()'))

describe('a password alone gets nothing once two-factor is on', () => {
  test('tables, writes and stored files are refused, and a code opens them again', async () => {
    const u = await signIn(db, await person())
    const mine = await addObject(db, u)
    const rows = (s) => as(db, s, (q) => q('select id from public.content_objects where id = $1', [mine.id]))
    const files = (s) => as(db, s, (q) => q(`select name from storage.objects where name = $1`, [mine.storage_key]))
    assert.equal((await rows(passwordOnly(u))).length, 1, 'off: a password is enough')
    await addFactor(db, u, 'unverified')
    assert.equal((await rows(passwordOnly(u))).length, 1, 'starting to set it up changes nothing')

    await addFactor(db, u)
    assert.equal((await rows(passwordOnly(u))).length, 0)
    assert.equal((await rows(u)).length, 0, 'a token that says nothing about it counts as a password alone')
    assert.equal((await files(passwordOnly(u))).length, 0)
    assert.equal((await as(db, passwordOnly(u), (q) => q('select id from public.profiles'))).length, 0, 'other people included')
    await assert.rejects(addObject(db, passwordOnly(u)), /row-level security/)

    assert.equal((await rows(withCode(u))).length, 1)
    assert.equal((await files(withCode(u))).length, 1)
    await addObject(db, withCode(u))
  })

  test('the check before each request refuses it too, which covers functions with their owner\'s rights', async () => {
    const u = await signIn(db, await person())
    await preRequest(passwordOnly(u))
    await addFactor(db, u)
    await assert.rejects(preRequest(passwordOnly(u)), (e) => e.code === 'PT401')
    await assert.rejects(preRequest(u), (e) => e.code === 'PT401')
    await preRequest(withCode(u))
    await preRequest(null)
    await service('select gate.check_session() as r')
    const { rows } = await db.query(`select s.setconfig from pg_db_role_setting s where s.setrole = 'authenticator'::regrole`)
    assert.ok(rows[0].setconfig.includes('pgrst.db_pre_request=gate.check_session'))
  })

  test('one person\'s two-factor says nothing about another\'s', async () => {
    const u1 = await signIn(db, await person()), u2 = await signIn(db, await person())
    await addFactor(db, u1)
    await preRequest(passwordOnly(u2))
    await assert.rejects(as(db, u2, (q) => q('select * from auth.mfa_factors')), /permission denied/)
  })

  test('the schema check notices a table without the rule, or the request check gone', async () => {
    const fresh = await newDatabase()
    const problems = async () => (await fresh.query(check)).rows.map((r) => `${r.table_name}: ${r.problem}`)
    assert.deepEqual(await problems(), [])
    await fresh.exec('create table public.later (id uuid); alter table public.later enable row level security')
    assert.ok((await problems()).some((p) => p.startsWith('later: missing the second-step policy')))
    await fresh.query('select gate.guard_tables()')
    assert.ok(!(await problems()).some((p) => p.includes('second-step')))
    await fresh.exec('alter role authenticator reset pgrst.db_pre_request')
    assert.ok((await problems()).some((p) => p.startsWith('authenticator:')))
  })
})

describe('the key that gets you back in', () => {
  test('belongs to one person, and only its public half is ever asked for', async () => {
    const u1 = await signIn(db, await person()), u2 = await signIn(db, await person())
    await setKey(u1, KEY)
    assert.equal(await getKey(u1), KEY)
    assert.equal(await getKey(u2), null)
    for (const bad of [null, '', 'xyz', KEY.slice(2), KEY.toUpperCase().replace(/[0-9]/g, 'A')]) await assert.rejects(setKey(u1, bad), /bad key/)
    await assert.rejects(setKey(null, KEY))
    await assert.rejects(as(db, u1, (q) => q('select * from private.two_factor_resets')), /permission denied/)
  })

  test('can\'t be swapped while two-factor is on without a code from the last five minutes', async () => {
    const u = await signIn(db, await person())
    await setKey(u, KEY)
    await addFactor(db, u)
    await setKey(withCode(u, 3600), KEY)
    await assert.rejects(setKey(withCode(u, 3600), OTHER), /fresh code/)
    await assert.rejects(setKey(passwordOnly(u), OTHER), /fresh code/)
    assert.equal(await getKey(withCode(u)), KEY)
    await setKey(withCode(u), OTHER)
    assert.equal(await getKey(withCode(u)), OTHER)
  })
})

describe('the reset', () => {
  const ready = async () => {
    const u = await signIn(db, await person())
    await setKey(u, KEY)
    await addFactor(db, u)
    return u
  }

  test('a signed-in person can\'t call its steps', async () => {
    const u = await ready()
    for (const step of ['two_factor_reset_begin', 'two_factor_reset_take', 'two_factor_reset_end_others']) {
      await assert.rejects(as(db, withCode(u), (q) => q(`select public.${step}($1, $2)`, [u.id, u.session])), /permission denied/)
    }
  })

  test('a challenge works once, only for the session that asked, and only for five minutes', async () => {
    const u = await ready()
    const other = await signIn(db, u)
    const { state, challenge } = await begin(u)
    assert.equal(state, 'ready')
    assert.match(challenge, /^[0-9a-f]{64}$/)
    assert.equal(await take(other), null)
    assert.deepEqual(await take(u), { challenge, key: KEY })
    assert.equal(await take(u), null)

    await begin(u)
    await db.query(`update private.two_factor_resets set challenge_until = now() - interval '1 second' where owner_id = $1`, [u.id])
    assert.equal(await take(u), null)
  })

  test('five an hour, then it waits', async () => {
    const u = await ready()
    for (let i = 0; i < 5; i++) assert.equal((await begin(u)).state, 'ready')
    assert.deepEqual(await begin(u), { state: 'limited' })
    await db.query(`update private.two_factor_resets set tries_since = now() - interval '61 minutes' where owner_id = $1`, [u.id])
    assert.equal((await begin(u)).state, 'ready')
  })

  test('there\'s nothing to reset when it\'s off, and no way in when no key was ever put on file', async () => {
    const u = await signIn(db, await person())
    await setKey(u, KEY)
    assert.deepEqual(await begin(u), { state: 'off' })
    const keyless = await signIn(db, await person())
    await addFactor(db, keyless)
    assert.deepEqual(await begin(keyless), { state: 'no_key' })
  })

  test('ends every other session and tells paired browsers, and leaves keys and other people alone', async () => {
    const u = await ready()
    const browser = await signIn(db, u), stranger = await signIn(db, await person())
    await as(db, withCode(browser), (q) => q(`select public.browser_check_in('Safari on Mac')`))
    const mine = await addObject(db, withCode(u))
    await as(db, withCode(u), (q) => q(`insert into public.key_backups (owner_id, key_id, backup) values ($1, $2, '{}')`, [u.id, 'ab'.repeat(16)]))
    await endOthers(u)
    const left = (await db.query('select id from auth.sessions where user_id = $1', [u.id])).rows
    assert.deepEqual(left, [{ id: u.session }])
    assert.equal((await db.query('select 1 from auth.sessions where id = $1', [stranger.session])).rows.length, 1)
    assert.ok((await db.query('select removed_at from public.web_browsers where session_id = $1', [browser.session])).rows[0].removed_at)
    assert.equal((await db.query('select key_id from public.key_backups where owner_id = $1', [u.id])).rows[0].key_id, 'ab'.repeat(16))
    assert.equal((await db.query('select key_ref from public.content_objects where id = $1', [mine.id])).rows[0].key_ref, mine.key_ref)
    assert.equal((await db.query('select status from auth.mfa_factors where user_id = $1', [u.id])).rows[0].status, 'verified',
      'the authenticator goes last, through Supabase\'s own admin call')
    await assert.rejects(endOthers({ ...u, session: browser.session }), /session ended/)
  })
})
