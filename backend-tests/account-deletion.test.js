// Account deletion against the real migration: what may be removed and when, by the database's own clock,
// and the delete-account worker run over it with stand-ins for the other stores.
import { test, before } from 'node:test'
import assert from 'node:assert/strict'
import { newDatabase, newUser, as } from './harness.js'
import { DELETION_STEPS, createDeleteAccountHandler, runDueDeletions } from '../supabase/functions/delete-account/lib.ts'

let db, n = 0
before(async () => { db = await newDatabase() })

const value = async (sql, args = []) => Object.values((await db.query(sql, args)).rows[0])[0]
const newPerson = () => newUser(db, `leaving_${++n}`)
const request = (user) => as(db, user, (q) => q('select public.request_account_deletion($1)', [user.email.split('@')[0]]))
const cancel = (user) => as(db, user, async (q) => (await q('select public.cancel_account_deletion() as done'))[0].done)
const schedule = (user, from) => db.query(`update private.account_deletions set scheduled_for = now() + $2::interval where owner_id = $1`, [user.id, from])
const claim = () => value('select public.account_deletion_due_jobs(100)')
const claimed = async (user) => (await claim()).some((job) => job.ownerId === user.id)
const leaseOver = () => db.query(`update private.account_deletions set next_retry_at = now() - interval '1 second'`)
const forget = () => db.query('delete from private.account_deletions')

/** Every way the worker, or anyone holding its key, can ask the database to remove something. */
async function everyCallRefused(user) {
  const calls = [
    ['account_deletion_mark_step($1, \'mailbox\')'], ['account_deletion_purge_db($1)'],
    ...['account_database', 'push_tokens', 'group_invites', 'saved_keys', 'profile_and_photo']
      .map((step) => [`account_deletion_purge_step($1, '${step}')`]),
    ['account_deletion_checkpoint_ownership($1, \'@a:totality.test\')'], ['account_deletion_mark_access_revoked($1)'],
    ['account_deletion_finish($1)'],
  ]
  for (const [call] of calls) await assert.rejects(db.query(`select public.${call}`, [user.id]), /deletion not due/, call)
  assert.equal(await value('select count(*)::int from public.profiles where id = $1', [user.id]), 1)
  assert.equal(await value('select count(*)::int from auth.sessions where user_id = $1', [user.id]), 1)
}

test('an account whose seven days are not over, or that cancelled, is never touched', async () => {
  const waiting = await newPerson()
  await request(waiting)
  await schedule(waiting, '1 minute')
  assert.equal(await claimed(waiting), false)
  await everyCallRefused(waiting)
  assert.equal(await cancel(waiting), true)
  await schedule(waiting, '-2 days')
  assert.equal(await claimed(waiting), false)
  await everyCallRefused(waiting)
  const never = await newPerson()
  assert.equal(await claimed(never), false)
  await everyCallRefused(never)
})

test('the database picks one winner between cancelling and the timer', async () => {
  const early = await newPerson()
  await request(early)
  await schedule(early, '1 second')
  assert.equal(await cancel(early), true)
  await schedule(early, '-1 second')
  assert.equal(await claimed(early), false)

  const late = await newPerson()
  await request(late)
  await schedule(late, '-1 millisecond')
  assert.equal(await cancel(late), false)
  assert.equal(await claimed(late), true)
  await forget()
})

test('a group page holds the account until it is handed over, up to the very last call', async () => {
  const owner = await newPerson()
  await request(owner)
  await schedule(owner, '-1 second')
  await db.query("insert into public.group_pages(owner_id, name, binding) values ($1, 'Trail Crew', repeat('b', 64))", [owner.id])
  for (const call of ['account_deletion_checkpoint_ownership($1, null)', 'account_deletion_purge_step($1, \'account_database\')']) {
    await assert.rejects(db.query(`select public.${call}`, [owner.id]), /deletion not due/)
  }
  for (const step of DELETION_STEPS) await db.query('select public.account_deletion_mark_step($1, $2)', [owner.id, step])
  await assert.rejects(db.query('select public.account_deletion_finish($1)', [owner.id]), /deletion not due/)
  await forget()
})

test('signed-in people cannot claim jobs or count them', async () => {
  const user = await newPerson()
  for (const call of ['account_deletion_due_jobs(25)', 'account_deletion_overdue()', "account_deletion_report(null,'ownership',true)"]) {
    await assert.rejects(as(db, user, (q) => q(`select public.${call}`)), /permission denied/)
  }
})

const SECRET = 's'.repeat(32)

/** The real worker over the real database. Each other store is a stand-in that records its call. */
function worker({ failAt } = {}) {
  const seen = []
  let failed = false
  const step = (name, sql) => async (id) => {
    if (name === failAt && !failed) { failed = true; throw new Error('down') }
    seen.push(name)
    if (sql) await db.query('select public.account_deletion_purge_step($1, $2)', [id, sql])
  }
  const rpc = (name, ...args) => db.query(`select public.${name}(${args.map((_, i) => `$${i + 1}`).join()})`, args)
  const handler = createDeleteAccountHandler({
    workerSecrets: [SECRET],
    userRpc: async () => null,
    resolveCallerOwner: async () => null,
    checkOwnership: async () => [],
    overdue: () => value('select public.account_deletion_overdue()'),
    runDue: () => runDueDeletions({
      dueJobs: claim,
      resolveMxid: async () => null,
      checkOwnership: async () => [],
      checkpointOwnership: (id, mxid) => rpc('account_deletion_checkpoint_ownership', id, mxid),
      revokeAccess: async () => { seen.push('ban') },
      markAccessRevoked: (id) => rpc('account_deletion_mark_access_revoked', id),
      executors: {
        accountDatabase: step('account_database', 'account_database'),
        matrixAccount: step('matrix_account'),
        sealedFiles: step('sealed_files'),
        socialMedia: step('social_media'),
        mailbox: step('mailbox'),
        profileAndPhoto: step('profile_and_photo', 'profile_and_photo'),
        pushTokens: step('push_tokens', 'push_tokens'),
        groupInvites: step('group_invites', 'group_invites'),
        savedKeys: step('saved_keys', 'saved_keys'),
      },
      markDone: (id, done) => rpc('account_deletion_mark_step', id, done),
      markFailed: (id, error) => rpc('account_deletion_fail', id, error),
      finish: (id) => rpc('account_deletion_finish', id),
      deleteAuthUser: (id) => db.query('delete from auth.users where id = $1', [id]),
    }),
  })
  const run = async (secret = SECRET) => {
    const reply = await handler(new Request('http://local/delete-account', {
      method: 'POST', headers: { Authorization: `Bearer ${secret}` }, body: '{"action":"run_due"}',
    }))
    return { status: reply.status, ...await reply.json() }
  }
  return { run, seen }
}

/** The columns, anywhere in the database, that still hold this account's id. */
async function traces(id) {
  const { rows } = await db.query(`select format('%I.%I', table_schema, table_name) as t, column_name as c
    from information_schema.columns where table_schema in ('public', 'private', 'auth') and data_type = 'uuid'`)
  const found = []
  for (const { t, c } of rows) {
    if (await value(`select count(*)::int from ${t} where "${c}" = $1`, [id])) found.push(`${t}.${c}`)
  }
  return found
}

test('two timers do the work once, and nothing of the account is left', async () => {
  const user = await newPerson()
  await request(user)
  await schedule(user, '-2 days')
  assert.equal(await value('select public.account_deletion_overdue()'), 1)
  assert.ok((await traces(user.id)).length > 2)
  const one = worker()
  assert.equal((await one.run('wrong')).status, 401)
  const answers = await Promise.all([one.run(), one.run()])
  assert.deepEqual(answers.map((a) => a.deleted).sort(), [0, 1])
  assert.deepEqual(one.seen, ['ban', ...DELETION_STEPS])
  assert.deepEqual(await traces(user.id), [])
  assert.equal(await value('select public.account_deletion_overdue()'), 0)
})

test('a run that stops half way is taken up again, and the person cannot act meanwhile', async () => {
  const user = await newPerson()
  await request(user)
  await schedule(user, '-1 second')
  const half = worker({ failAt: 'mailbox' })
  assert.equal((await half.run()).failed, 1)
  assert.equal(await value('select count(*)::int from auth.sessions where user_id = $1', [user.id]), 0)
  await assert.rejects(request(user))
  await assert.rejects(cancel(user))
  assert.equal((await half.run()).processed, 0) // backing off
  await leaseOver()
  assert.equal((await half.run()).deleted, 1)
  assert.deepEqual(half.seen, ['ban', ...DELETION_STEPS])
  assert.deepEqual(await traces(user.id), [])
})

test('a run that died without a word is claimed again once its 15 minutes are over', async () => {
  const user = await newPerson()
  await request(user)
  await schedule(user, '-1 second')
  assert.equal(await claimed(user), true)
  assert.equal(await claimed(user), false)
  assert.equal(await value(`select (next_retry_at - now()) between interval '14 minutes' and interval '15 minutes'
    from private.account_deletions where owner_id = $1`, [user.id]), true)
  await leaseOver()
  assert.equal(await claimed(user), true)
  await forget()
})

import { pullDeletion } from '../supabase/functions/delete-account/lib.ts'
import { DeletionTimer } from '../server/alerts/alerts.mjs'

function pullWorker() {
  const work = []
  const handler = createDeleteAccountHandler({
    workerSecrets: [SECRET],
    pull: body => pullDeletion(body, {
      rpc: (name, args = {}) => value('select public.' + name + '(' +
        Object.keys(args).map((key, i) => key + ' => $' + (i + 1)).join(',') + ')', Object.values(args)),
      ban: async owner => { work.push(['ban', owner]) },
      removeBucketFolder: async (bucket, owner) => { work.push([bucket, owner]) },
    }),
  })
  const send = (body, token = SECRET) => handler(new Request('https://local.invalid', {
    method: 'POST', headers: { Authorization: 'Bearer ' + token }, body: JSON.stringify(body),
  }))
  const take = async () => (await (await send({ action: 'run_due' })).json()).job
  return { handler, work, send, take }
}

test('reports cannot select accounts, skip, replay, cross leases or run after expiry', async () => {
  const person = await newPerson()
  await request(person)
  const { send, take, work } = pullWorker()
  assert.equal(await take(), null)
  await schedule(person, '-1 minute')
  assert.equal((await send({ action: 'run_due', ownerId: person.id })).status, 400)
  const jobs = (await Promise.all([take(), take()])).filter(Boolean)
  assert.equal(jobs.length, 1)
  const first = { action: 'report', claim: jobs[0].claim, step: 'ownership', ok: true }
  assert.equal((await send(first, 'wrong')).status, 401)
  assert.equal((await send({ ...first, ownerId: crypto.randomUUID() })).status, 400)
  for (const step of ['ban', 'storage']) assert.equal((await send({ ...first, step })).status, 400)
  assert.equal((await send({ ...first, step: 'push_tokens' })).status, 409)
  assert.deepEqual(work, [])
  assert.equal((await (await send(first)).json()).step, 'matrix_account')
  assert.equal((await send(first)).status, 409)
  assert.deepEqual(work, [['ban', person.id]])
  await leaseOver()
  const late = { ...first, step: 'matrix_account' }
  assert.equal((await send(late)).status, 409)
  const next = await take()
  assert.notEqual(next.claim, first.claim)
  assert.equal((await send(first)).status, 409)
  assert.equal((await send(late)).status, 409)
  assert.equal(await value('select count(*)::int from auth.users where id=$1', [person.id]), 1)
  await forget()
})

test('two alerts timers, a failed mailbox, then a full new claim before final removal', async () => {
  const person = await newPerson()
  await request(person)
  await schedule(person, '-1 day')
  const { handler, work } = pullWorker()
  const privateSecret = crypto.randomUUID()
  const routes = [], reports = []
  let fail = true
  const url = 'https://local.invalid/delete-account'
  const load = async (target, init) => {
    if (target === url) {
      const body = JSON.parse(init.body)
      if (body.action === 'report') reports.push(body)
      return handler(new Request(url, init))
    }
    routes.push([target, init.method, init.headers.Authorization === 'Bearer ' + privateSecret, init.redirect])
    const { hostname, pathname } = new URL(target)
    const id = decodeURIComponent(pathname.split('/').pop())
    if (hostname === 'matrix-guard') return Response.json({ store: 'matrix', mxid: id, ok: true, owned: [], deleted: true })
    if (hostname === 'profile') return Response.json({ store: 'profile', username: id, deleted: true })
    if (hostname === 'mail' && fail) return new Response(null, { status: 503 })
    const store = { mail: 'mailbox', blobs: 'blobs', 'social-media': 'social_media', push: 'push_tokens' }[hostname]
    return Response.json({ store, account: id, deleted: true })
  }
  const timer = () => new DeletionTimer({ url, secret: SECRET, privateSecret, load, say: async () => true }).tick()
  await Promise.all([timer(), timer()])
  assert.deepEqual(work, [['ban', person.id]])
  assert.equal(reports.at(-1).step, 'mailbox')
  assert.equal(reports.at(-1).ok, false)
  assert.equal(await value('select count(*)::int from auth.users where id=$1', [person.id]), 1)
  assert.equal(await value('select count(*)::int from auth.sessions where user_id=$1', [person.id]), 0)
  fail = false
  await leaseOver()
  await timer()
  assert.deepEqual(await traces(person.id), [])
  assert.deepEqual(work.map(([step]) => step), ['ban','ban','content','social-media','avatars','profile-backgrounds'])
  assert.ok(work.every(([,owner]) => owner === person.id))
  assert.equal(new Set(reports.map(r => r.claim)).size, 2)
  for (const report of reports) assert.deepEqual(Object.keys(report).sort(), ['action','claim','ok','step'])
  assert.ok(routes.every(([target,,authenticated,redirect]) => authenticated && redirect === 'error' &&
    /^http:\/\/(matrix-guard|mail|profile|push|social-media|blobs):8080\//.test(target)))
  assert.deepEqual(routes.slice(-7).map(([,method]) => method), ['GET','POST', ...Array(5).fill('DELETE')])
})
