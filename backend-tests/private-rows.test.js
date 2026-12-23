// The tables no other suite signs two people in for: push tokens, the notification list, article
// subscriptions and reports of hiking times. Each row belongs to one person and nobody else can read, change,
// delete or plant one.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { newDatabase, newUser, as } from './harness.js'

let db, n = 0
before(async () => { db = await newDatabase() })

const pair = async () => {
  n += 1
  return [await newUser(db, `mira_p${n}`), await newUser(db, `sam_p${n}`)]
}
const rpc = (u, sql, params = []) => as(db, u, (q) => q(sql, params))
const count = async (u, table) => (await rpc(u, `select 1 from public.${table}`)).length

describe('rows only their owner can reach', () => {
  test('push tokens', async () => {
    const [mira, sam] = await pair()
    const { rows: [mine] } = await db.query(
      `insert into public.devices (owner_id, name, platform, device_pub) values ($1, 'iPhone', 'ios', decode(repeat('01', 32), 'hex')) returning id`, [mira.id])
    await rpc(mira, 'insert into public.push_tokens (owner_id, device_id, apns_token) values ($1, $2, $3)', [mira.id, mine.id, 'a'.repeat(64)])
    assert.equal(await count(mira, 'push_tokens'), 1)
    assert.equal(await count(sam, 'push_tokens'), 0)
    await rpc(sam, 'delete from public.push_tokens')
    assert.equal(await count(mira, 'push_tokens'), 1)
    await assert.rejects(rpc(sam, 'insert into public.push_tokens (owner_id, device_id, apns_token) values ($1, $2, $3)', [mira.id, mine.id, 'b'.repeat(64)]))
    await assert.rejects(rpc(null, 'select 1 from public.push_tokens'))
  })

  test('notifications', async () => {
    const [mira, sam] = await pair()
    await db.query(`insert into public.notifications (owner_id, module) values ($1, 'tasks')`, [mira.id])
    assert.equal(await count(mira, 'notifications'), 1)
    assert.equal(await count(sam, 'notifications'), 0)
    await rpc(sam, 'update public.notifications set read_at = now()')
    await rpc(sam, 'delete from public.notifications')
    assert.deepEqual(await rpc(mira, 'select read_at from public.notifications'), [{ read_at: null }])
    await assert.rejects(rpc(sam, `insert into public.notifications (owner_id, module) values ($1, 'mail')`, [mira.id]))
    await assert.rejects(rpc(null, 'select 1 from public.notifications'))
  })

  test('article subscriptions stay with the subscriber and end with a block', async () => {
    const [mira, sam] = await pair()
    const subscribe = (u, handle, on = null) => rpc(u, 'select public.article_subscription($1, $2) as on', [handle, on])
    assert.deepEqual(await subscribe(sam, mira.handle, true), [{ on: true }])
    assert.deepEqual(await subscribe(sam, mira.handle), [{ on: true }])
    // The writer can't see who subscribed, or remove them.
    assert.equal(await count(mira, 'article_subscriptions'), 0)
    await rpc(mira, 'delete from public.article_subscriptions')
    assert.equal(await count(sam, 'article_subscriptions'), 1)
    await assert.rejects(rpc(mira, 'insert into public.article_subscriptions (owner_id, author_id) values ($1, $2)', [sam.id, mira.id]))
    assert.deepEqual(await subscribe(sam, mira.handle, false), [{ on: false }])
    assert.equal(await count(sam, 'article_subscriptions'), 0)

    await rpc(mira, 'select public.block_contact($1)', [sam.id])
    assert.deepEqual(await subscribe(sam, mira.handle, true), [{ on: false }])
    assert.equal(await count(sam, 'article_subscriptions'), 0)
    await assert.rejects(subscribe(null, mira.handle, true))
  })

  test('nobody learns who reported a hiking time', async () => {
    const [mira, sam] = await pair()
    const now = new Date()
    const season = `${now.getUTCFullYear()}-Q${Math.floor(now.getUTCMonth() / 3) + 1}`
    await rpc(mira, `insert into public.hike_ranked_settings (owner_id, visibility, enabled) values ($1, 'public', true)`, [mira.id])
    const [{ submit_hike_time: time }] = await rpc(mira, 'select public.submit_hike_time($1, $2, $3, $4, $5)', ['osm:way/9', season, 1800, 2000, 400])
    const flag = (u) => rpc(u, 'select public.flag_hike_time($1, $2)', [time, 'speed'])
    await assert.rejects(flag(sam), /no such time/, 'not before others can see it')
    await db.query(`update public.hike_board_times set visible_after = now() - interval '1 day'`)
    await flag(sam)
    await assert.rejects(flag(mira), /no such time/, 'not your own')
    assert.equal(await count(sam, 'hike_board_flags'), 1)
    assert.equal(await count(mira, 'hike_board_flags'), 0)
    await rpc(mira, 'delete from public.hike_board_flags')
    assert.equal(await count(sam, 'hike_board_flags'), 1)
    await assert.rejects(rpc(mira, `insert into public.hike_board_flags (owner_id, time_id, reason) values ($1, $2, 'other')`, [sam.id, time]))
    await assert.rejects(flag(null))
  })
})
