// Publishing as a group without the right to: the database refuses, whatever the screen still shows.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { createHmac, randomBytes } from 'node:crypto'
import { copyFileSync, mkdtempSync, readdirSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { newDatabase, newUser, as } from './harness.js'

// The database as it is before public groups, so the newest migration can arrive under an app that's already in use.
const all = new URL('../supabase/migrations/', import.meta.url)
const listings = '20261231000001_group_listings.sql'
const older = mkdtempSync(`${tmpdir()}/totality-older-`) + '/'
for (const f of readdirSync(all)) if (f < listings) copyFileSync(new URL(f, all), older + f)

let db, n = 0
const q = (u, sql, params = []) => as(db, u, (run) => run(sql, params))
const bind = () => createHmac('sha256', randomBytes(32)).update('!crew:totality').digest('hex')
const create = async (u, binding = bind()) =>
  ({ id: (await q(u, 'select public.group_page_create($1, $2) as id', [`Trail Crew ${n}`, binding]))[0].id, binding })
const may = (u, page, person, on = true) => q(u, 'select public.group_page_set_publisher($1, $2, $3)', [page.id, person.handle, on])
const publish = (u, page, title = 'Nine miles above the fog') => q(u,
  `insert into public.social_posts (title, body, tags, article_subtitle, group_page_id)
   values ($1, 'We left at six.', '{hiking}', 'A ridge walk', $2) returning *`, [title, page.id]).then((r) => r[0])
const unpublish = (u, post) => q(u, 'select public.social_unpublish_article($1)', [post.id])
const republish = (u, post) => q(u, 'update public.social_posts set article_unpublished_at = null where id = $1 returning id', [post.id])
const takeDown = (u, page, post) => q(u, 'select public.group_page_take_down($1, $2)', [page.id, post.id])
const turnOff = (u, page) => q(u, 'select public.group_page_turn_off($1)', [page.id])
const close = async (u, page) => (await q(u, 'select public.group_page_close($1, $2) as done', [page.id, page.binding]))[0].done
const up = async (post) => (await db.query('select article_unpublished_at is null as up from public.social_posts where id = $1', [post.id])).rows[0].up
const crew = async () => {
  n += 1
  const [mckay, dana, priya] = [await newUser(db, `mck_o${n}`), await newUser(db, `dan_o${n}`), await newUser(db, `pri_o${n}`)]
  const page = await create(mckay)
  await may(mckay, page, dana)
  return { mckay, dana, priya, page }
}

let carried
before(async () => {
  process.env.TOTALITY_MIGRATIONS_DIR = older
  db = await newDatabase()
  carried = await crew()
  carried.post = await publish(carried.dana, carried.page)
  await db.exec(readFileSync(new URL(listings, all), 'utf8'))
})

describe('the older app, with public groups already on the server', () => {
  test('a page made before keeps working, and so does a new one, through every call that app makes', async () => {
    for (const { mckay, dana, priya, page } of [carried, await crew()]) {
      const post = await publish(dana, page)
      assert.equal((await q(dana, 'select * from public.group_page_status($1)', [[page.id]]))[0].may_publish, true)
      assert.equal((await q(mckay, 'select handle from public.group_page_people($1)', [page.id]))[0].handle, dana.handle)
      await q(mckay, 'select public.group_page_rename($1, $2)', [page.id, 'Ridge Crew'])
      await q(dana, 'update public.social_posts set body = $2 where id = $1', [post.id, 'We left at seven.'])
      await takeDown(mckay, page, post)
      assert.equal(await up(post), false)
      const second = await publish(dana, page, 'Route notes')
      await unpublish(dana, second)
      assert.equal(await up(second), false)
      await q(mckay, 'select public.group_page_offer($1, $2, $3)', [page.id, priya.handle, page.binding])
      await q(priya, 'select public.group_page_accept($1, $2)', [page.id, page.binding])
      await turnOff(priya, page)
      assert.equal(await up(post), false)
      const again = await create(priya)
      await publish(priya, again)
      assert.equal(await close(priya, again), true)
    }
    assert.equal(await up(carried.post), false)
  })
})

describe('publishing as a group without the right', () => {
  test('someone taken off the list puts nothing up or back, and takes nothing down', async () => {
    const { mckay, dana, page } = await crew()
    const danas = await publish(dana, page)
    const mckays = await publish(mckay, page, 'Route notes')
    await unpublish(dana, danas)
    await may(mckay, page, dana, false)
    await assert.rejects(publish(dana, page), /not a publisher/)
    // Nobody at all may put a taken-down article back.
    await assert.rejects(republish(dana, danas), /permission denied/)
    await assert.rejects(takeDown(dana, page, mckays), /not a publisher/)
    await assert.rejects(turnOff(dana, page), /not the owner/)
    await assert.rejects(close(dana, page), /not a publisher/)
    await assert.rejects(may(dana, page, dana), /not the owner/)
    assert.equal(await up(danas), false)
    assert.equal(await up(mckays), true)
  })

  test('someone never on it can’t either, and can’t take another’s article down as its writer would', async () => {
    const { mckay, priya, page } = await crew()
    const post = await publish(mckay, page)
    await assert.rejects(takeDown(priya, page, post), /not a publisher/)
    await assert.rejects(turnOff(priya, page), /not the owner/)
    await assert.rejects(close(priya, page), /not a publisher/)
    await unpublish(priya, post).catch(() => {})
    assert.equal(await up(post), true)
  })
})
