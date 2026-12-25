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
const finish = (s) => service('select public.two_factor_reset_finish($1, $2) as r', [s.id, s.session])
const removeFactors = (u) => db.query('delete from auth.mfa_factors where user_id = $1', [u.id])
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

  test('a token refused while it was on stays refused once it\'s off, because its session ended', async () => {
    const u = await signIn(db, await person()), old = await signIn(db, u)
    const mine = await addObject(db, u)
    const rows = (s) => as(db, s, (q) => q('select id from public.content_objects where id = $1', [mine.id]))
    await addFactor(db, u)
    await db.query('delete from auth.sessions where id = $1', [old.session])
    await removeFactors(u)
    await assert.rejects(preRequest(passwordOnly(old)), (e) => e.code === 'PT401')
    assert.equal((await rows(passwordOnly(old))).length, 0)
    assert.equal((await rows(withCode(old))).length, 0, 'one that had given a code too')
    assert.equal((await rows(passwordOnly(u))).length, 1)
    await assert.rejects(preRequest({ ...u, session: null }), (e) => e.code === 'PT401')
    const stranger = await signIn(db, await person())
    await assert.rejects(preRequest({ ...u, session: stranger.session }), (e) => e.code === 'PT401', 'someone else\'s session')
  })

  test('signed-out readers and the servers\' own role are let through', async () => {
    await preRequest(null)
    await as(db, null, (q) => q(`select public.public_page('nothing-here')`))
    await service('select gate.check_session() as r')
    await service('select count(*)::int as r from public.profiles')
  })

  test('the schema check notices a table without the rule, or the request check gone', async () => {
    const fresh = await newDatabase()
    const problems = async () => (await fresh.query(check)).rows.map((r) => `${r.table_name}: ${r.problem}`)
    assert.deepEqual(await problems(), [])
    await fresh.exec('create table public.later (id uuid); alter table public.later enable row level security')
    assert.ok((await problems()).some((p) => p.startsWith('later: missing the second-step policy')))
    const ready = async () => (await fresh.query('select public.two_factor_ready() as r')).rows[0].r
    assert.equal(await ready(), false, 'the app isn\'t told it can turn two-factor on')
    await fresh.query('select gate.guard_tables()')
    assert.equal(await ready(), true)
    assert.ok(!(await problems()).some((p) => p.includes('second-step')))
    await fresh.exec('alter role authenticator reset pgrst.db_pre_request')
    assert.ok((await problems()).some((p) => p.startsWith('authenticator:')))
    assert.equal(await ready(), false)
  })
})

describe('taking it back', () => {
  const script = (name) => readFileSync(new URL(`../scripts/${name}.sql`, import.meta.url), 'utf8')
  const last = (results) => results.at(-1).rows

  test('the check before turning it on wants a real token that names a live session', async () => {
    const fresh = await newDatabase()
    const results = async () => (await fresh.query(script('check-before-two-factor'))).rows.map((r) => r.result.slice(0, 4))
    assert.deepEqual(await results(), ['STOP', 'STOP', 'ok'])
    const web = await newUser(fresh, 'before_two')
    assert.deepEqual(await results(), ['ok', 'STOP', 'ok'])
    await as(fresh, web, (q) => q(`select public.browser_check_in('Safari on Mac')`))
    assert.deepEqual(await results(), ['ok', 'ok', 'ok'])
  })

  test('stop lets everyone through, and remove waits for it and for accounts that still have two-factor on', async () => {
    const fresh = await newDatabase()
    const u = await newUser(fresh, 'roll_back')
    const mine = await addObject(fresh, u)
    const rows = () => as(fresh, passwordOnly(u), (q) => q('select id from public.content_objects where id = $1', [mine.id]))
    await addFactor(fresh, u)
    assert.equal((await rows()).length, 0)

    await assert.rejects(fresh.exec(script('rollback-two-factor-2-remove')), /still set to call/)
    await fresh.exec('rollback')
    assert.match(last(await fresh.exec(script('rollback-two-factor-1-stop')))[0].result, /^ok/)
    assert.equal((await rows()).length, 1)
    await as(fresh, passwordOnly(u), (q) => q('select gate.check_session()'))
    await as(fresh, null, (q) => q('select gate.check_session()'))
    assert.equal((await fresh.query('select public.two_factor_ready() as r')).rows[0].r, false)

    await assert.rejects(fresh.exec(script('rollback-two-factor-2-remove')), /still have two-factor on/)
    await fresh.exec('rollback')
    await fresh.query('delete from auth.mfa_factors')
    assert.match(last(await fresh.exec(script('rollback-two-factor-2-remove')))[0].result, /^ok/)
    assert.equal((await rows()).length, 1)
    await as(fresh, null, (q) => q(`select public.public_page('nothing-here')`))
  })
})

describe('the key that gets you back in', () => {
  test('belongs to one person, and only its public half is ever asked for', async () => {
    const u1 = await signIn(db, await person()), u2 = await signIn(db, await person())
    await addFactor(db, u1)
    await setKey(withCode(u1), KEY)
    assert.equal(await getKey(withCode(u1)), KEY)
    assert.equal(await getKey(u2), null)
    for (const bad of [null, '', 'xyz', KEY.slice(2), KEY.toUpperCase().replace(/[0-9]/g, 'A')]) await assert.rejects(setKey(withCode(u1), bad), /bad key/)
    await assert.rejects(setKey(null, KEY))
    for (const table of ['two_factor_resets', 'two_factor_challenges']) {
      await assert.rejects(as(db, withCode(u1), (q) => q(`select * from private.${table}`)), /permission denied/)
    }
  })

  test('can\'t be put there ahead of time, or without a code from the last five minutes', async () => {
    const u = await signIn(db, await person())
    await assert.rejects(setKey(passwordOnly(u), OTHER), /two-factor is off/)
    await addFactor(db, u)
    await assert.rejects(setKey(passwordOnly(u), OTHER), /fresh code/)
    await assert.rejects(setKey(withCode(u, 3600), KEY), /fresh code/)
    assert.deepEqual(await begin(u), { state: 'no_key' })
    await setKey(withCode(u), KEY)
    await assert.rejects(setKey(withCode(u, 3600), OTHER), /fresh code/)
    assert.equal(await getKey(withCode(u)), KEY)
  })

  test('works only for the authenticators it was confirmed with', async () => {
    const u = await signIn(db, await person())
    await addFactor(db, u)
    await setKey(withCode(u), KEY)
    await addFactor(db, u)
    assert.equal(await getKey(withCode(u)), null, 'moving to another app needs it confirmed again')
    assert.deepEqual(await begin(u), { state: 'no_key' })
    await setKey(withCode(u), KEY)
    assert.equal((await begin(u)).state, 'ready')
    await removeFactors(u)
    await addFactor(db, u)
    assert.deepEqual(await begin(u), { state: 'no_key' }, 'turned off and on again')
  })
})

describe('the reset', () => {
  const ready = async () => {
    const u = await signIn(db, await person())
    await addFactor(db, u)
    await setKey(withCode(u), KEY)
    return u
  }

  test('a signed-in person can\'t call its steps', async () => {
    const u = await ready()
    for (const step of ['two_factor_reset_begin', 'two_factor_reset_take', 'two_factor_reset_end_others', 'two_factor_reset_finish']) {
      await assert.rejects(as(db, withCode(u), (q) => q(`select public.${step}($1, $2)`, [u.id, u.session])), /permission denied/)
    }
    await assert.rejects(as(db, withCode(u), (q) => q('select public.two_factor_ready()')), /permission denied/)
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
    await db.query(`update private.two_factor_challenges set good_until = now() - interval '1 second' where session_id = $1`, [u.session])
    assert.equal(await take(u), null)
  })

  test('someone else with the password can\'t use up the owner\'s tries or replace their challenge', async () => {
    const u = await ready()
    const { challenge } = await begin(u)
    for (let i = 0; i < 3; i++) {
      const thief = await signIn(db, u)
      for (let j = 0; j < 5; j++) assert.equal((await begin(thief)).state, 'ready')
      assert.deepEqual(await begin(thief), { state: 'limited' }, 'five an hour for a session')
    }
    assert.deepEqual(await take(u), { challenge, key: KEY })
    assert.equal((await begin(u)).state, 'ready')
    for (let i = 0; i < 3; i++) await begin(u)
    assert.deepEqual(await begin(u), { state: 'limited' })
    await db.query(`update private.two_factor_challenges set since = now() - interval '61 minutes' where owner_id = $1`, [u.id])
    assert.equal((await begin(u)).state, 'ready')
  })

  test('it isn\'t finished while an authenticator is left, and a sign-in made meanwhile ends', async () => {
    const u = await ready()
    await endOthers(u)
    assert.equal(await finish(u), false)
    const between = await signIn(db, u)
    await removeFactors(u)
    assert.equal(await finish(u), true)
    await assert.rejects(preRequest(passwordOnly(between)), (e) => e.code === 'PT401')
    await preRequest(passwordOnly(u))
    assert.deepEqual((await db.query('select 1 from private.two_factor_resets where owner_id = $1', [u.id])).rows, [])
  })

  test('there\'s nothing to reset when it\'s off, and no way in when no key was ever put on file', async () => {
    const u = await signIn(db, await person())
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
    const listed = await endOthers(u)
    assert.deepEqual(listed, (await db.query('select id from auth.mfa_factors where user_id = $1', [u.id])).rows.map((r) => r.id))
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
