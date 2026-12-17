// "Fastest up" boards (PR 392): a time shows only as its owner chose, a day late, never across a block,
// and the server refuses implausible or stale times.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { newDatabase, newUser, as } from './harness.js'

let db, n = 0
before(async () => { db = await newDatabase() })

const trio = async () => {
  n += 1
  return [await newUser(db, `ana_h${n}`), await newUser(db, `eli_h${n}`), await newUser(db, `kai_h${n}`)]
}
const rpc = (u, sql, params = []) => as(db, u, (q) => q(sql, params))
const season = (d = new Date()) => `${d.getUTCFullYear()}-Q${Math.floor(d.getUTCMonth() / 3) + 1}`
const turnOn = (u, visibility) => rpc(u,
  `insert into public.hike_ranked_settings (owner_id, visibility, enabled) values ($1, $2, true)
   on conflict (owner_id) do update set visibility = excluded.visibility, enabled = true`, [u.id, visibility])
const submit = (u, trail = 'osm:way/123', seconds = 1800, meters = 2000, gain = 400, s = season()) =>
  rpc(u, 'select public.submit_hike_time($1, $2, $3, $4, $5)', [trail, s, seconds, meters, gain])
const board = async (u, trail = 'osm:way/123') =>
  (await rpc(u, 'select handle, seconds, mine from public.hike_board($1, $2, $3)', [trail, season(), 'everyone']))
// Times wait a day before anyone else sees them; tests move that day into the past.
const age = () => db.query(`update public.hike_board_times set visible_after = now() - interval '1 day'`)

describe('hike boards two-user test', () => {
  test('a private time stays with its owner; a public one shows to others a day later', async () => {
    const [ana, eli] = await trio()
    await turnOn(ana, 'private')
    await submit(ana)
    await age()
    assert.deepEqual(await board(eli), [])
    assert.equal((await board(ana)).length, 1)

    await turnOn(ana, 'public')
    assert.equal((await board(eli)).length, 1, 'turning boards public carries existing times with it')

    const [kai] = [(await trio())[2]]
    await turnOn(kai, 'public')
    await submit(kai)
    assert.equal((await board(eli)).some((r) => r.handle === kai.handle), false, 'a new time waits a day')
  })

  test('a block hides times both ways, and the board shows no one\'s rows to anon', async () => {
    const [ana, eli] = await trio()
    await turnOn(ana, 'public')
    await turnOn(eli, 'public')
    await submit(ana, 'osm:way/77')
    await submit(eli, 'osm:way/77')
    await age()
    assert.equal((await board(eli, 'osm:way/77')).length, 2)
    await rpc(ana, 'select public.block_contact($1)', [eli.id])
    assert.deepEqual((await board(eli, 'osm:way/77')).map((r) => r.handle), [eli.handle])
    assert.deepEqual((await board(ana, 'osm:way/77')).map((r) => r.handle), [ana.handle])
    await assert.rejects(rpc(null, 'select * from public.hike_board($1, $2, $3)', ['osm:way/77', season(), 'everyone']))
  })

  test('contacts times need an approved follow', async () => {
    const [ana, eli, kai] = await trio()
    await turnOn(ana, 'contacts')
    await submit(ana, 'osm:way/88')
    await age()
    await db.query('insert into public.social_follows (owner_id, followee_id, approved) values ($1, $2, true), ($1, $3, false)',
      [ana.id, eli.id, kai.id])
    assert.equal((await board(eli, 'osm:way/88')).length, 1)
    assert.deepEqual(await board(kai, 'osm:way/88'), [])
  })

  test('nobody can read or write another person\'s settings or times directly', async () => {
    const [ana, eli] = await trio()
    await turnOn(ana, 'public')
    await submit(ana)
    assert.deepEqual(await rpc(eli, 'select * from public.hike_ranked_settings where owner_id = $1', [ana.id]), [])
    assert.deepEqual(await rpc(eli, 'select id from public.hike_board_times'), [])
    assert.equal((await rpc(ana, 'select id from public.hike_board_times')).length, 1)
    // Owners can't read when a time was sent, only the day it shows; nobody reads owner_id directly.
    await assert.rejects(rpc(ana, 'select created_at from public.hike_board_times'))
    await rpc(eli, 'delete from public.hike_board_times')
    assert.equal((await rpc(ana, 'select id from public.hike_board_times')).length, 1, 'someone else can\'t delete it')
    await assert.rejects(rpc(eli, `insert into public.hike_board_times (owner_id, trail_ref, season, climb_seconds, climb_meters, gain_meters)
      values ($1, 'osm:way/1', $2, 60, 100, 100)`, [eli.id, season()]))
  })

  test('the server refuses implausible, stale and too many times', async () => {
    const [ana] = await trio()
    await assert.rejects(submit(ana), /ranked is off/)
    await turnOn(ana, 'private')
    await assert.rejects(submit(ana, 'osm:way/5', 300, 2000, 400), /unlikely speed/)
    await assert.rejects(submit(ana, 'osm:way/5', 1800, 2000, 400, '2020-Q1'), /wrong season/)
    for (let i = 0; i < 20; i++) await submit(ana, `osm:way/${1000 + i}`)
    await db.query('delete from public.hike_board_times where owner_id = $1', [ana.id])
    await assert.rejects(submit(ana, 'osm:way/9'), /too many times/, 'deleting times doesn\'t reset the daily limit')
  })
})
