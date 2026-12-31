// Public groups: the database alone decides who may list a group, what an outsider sees, and that off means gone.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { createHmac, randomBytes } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { newDatabase, newUser, as } from './harness.js'

const check = readFileSync(new URL('../scripts/check-schema-invariants.sql', import.meta.url), 'utf8')
let db, n = 0
before(async () => { db = await newDatabase() })

const q = (u, sql, params = []) => as(db, u, (run) => run(sql, params))
const bind = () => createHmac('sha256', randomBytes(32)).update('!crew:totality').digest('hex')
const jpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]).toString('base64')
const link = `https://invite.usetotality.com/g#${'a'.repeat(43)}.${'b'.repeat(43)}.${'c'.repeat(43)}`
const people = async () => {
  n += 1
  const [owner, admin, outsider] = [await newUser(db, `own_l${n}`), await newUser(db, `adm_l${n}`), await newUser(db, `out_l${n}`)]
  return { owner, admin, outsider, name: `Trail Crew ${n}x` }
}
const page = async (u, name, binding = bind()) =>
  ({ id: (await q(u, 'select public.group_listing_page($1, $2) as id', [name, binding]))[0].id, binding })
const set = (u, p, count = 12, extra = {}) => q(u,
  'select public.group_listing_set($1, $2, $3, $4, $5, $6, $7, $8, $9)',
  [p.id, p.binding, 'Weekend hikes', count, extra.picture ?? null, !('picture' in extra), extra.link ?? null, !('link' in extra), extra.updateOnly ?? false])
const remove = (u, p) => q(u, 'select public.group_listing_remove($1)', [p.id])
const search = (u, words) => q(u, 'select * from public.group_listing_search($1)', [words])
const rows = async (table, id) => (await db.query(`select * from public.${table} where ${table === 'group_pages' ? 'id' : 'page_id'} = $1`, [id])).rows

describe('public groups', () => {
  test('the schema check still passes', async () => {
    assert.deepEqual((await db.query(check)).rows, [])
  })

  test('an outsider sees exactly the four things, and a link only if one was attached', async () => {
    const { owner, outsider, name } = await people()
    const p = await page(owner, name)
    assert.deepEqual(await search(outsider, name), [], 'a page alone isn’t findable')
    await set(owner, p, 12, { picture: jpeg })
    const [card] = await search(outsider, name)
    assert.deepEqual(Object.keys(card).sort(), ['description', 'id', 'invite_link', 'member_count', 'name', 'picture'])
    assert.equal(card.member_count, 12)
    assert.equal(card.invite_link, null)
    await set(owner, p, 12, { link })
    assert.equal((await search(outsider, name))[0].invite_link, link)
    assert.deepEqual(await q(outsider, 'select * from public.group_listings'), [])
    await assert.rejects(search(null, name))
    await db.query(`update public.group_listings set counted_at = now() - interval '4 days' where page_id = $1`, [p.id])
    assert.equal((await search(outsider, name))[0].member_count, null, 'an old count is left out')
  })

  test('only a Totality invite link can be attached', async () => {
    const { owner, name } = await people()
    const p = await page(owner, name)
    await set(owner, p, 12, { link })
    for (const bad of [link.replace('invite.usetotality.com', 'usetotality.example.com'), link.replace('invite.', 'invite-'), link.replace('/g#', '/x#')]) {
      await assert.rejects(set(owner, p, 12, { link: bad }))
    }
    assert.equal((await rows('group_listings', p.id))[0].invite_link, link)
  })
  test('off means gone', async () => {
    const { owner, outsider, name } = await people()
    const p = await page(owner, name)
    await set(owner, p)
    await remove(owner, p)
    await remove(owner, p)
    assert.deepEqual(await search(outsider, name), [])
    assert.deepEqual(await rows('group_listings', p.id), [])
    assert.deepEqual(await rows('group_pages', p.id), [])
    const q2 = await page(owner, name)
    await set(owner, q2, 3, { updateOnly: true })
    assert.deepEqual(await search(outsider, name), [], 'bringing up to date never lists')
    await set(owner, q2)
    await q(owner, 'select public.group_page_close($1, $2)', [q2.id, q2.binding])
    assert.deepEqual(await rows('group_listings', q2.id), [])
  })

  test('nobody else can list, change or remove it; a publisher can', async () => {
    const { owner, admin, outsider, name } = await people()
    const p = await page(owner, name)
    for (const u of [admin, outsider]) {
      await assert.rejects(set(u, p), /not a publisher/)
      await assert.rejects(remove(u, p), /not a publisher/)
      assert.deepEqual(await q(u, 'select * from public.group_listing_status($1)', [[p.id]]), [])
    }
    await assert.rejects(set(owner, { ...p, binding: bind() }), /moved/)
    await assert.rejects(q(outsider, 'insert into public.group_listings (page_id, owner_id) values ($1, $2)', [p.id, outsider.id]))
    await q(owner, 'select public.group_page_set_publisher($1, $2, true)', [p.id, admin.handle])
    await set(admin, p)
    assert.equal((await search(outsider, name)).length, 1)
  })

  test('articles and listing are separate', async () => {
    const { owner, outsider, name } = await people()
    const binding = bind()
    const id = (await q(owner, 'select public.group_page_create($1, $2) as id', [name, binding]))[0].id
    assert.deepEqual(await search(outsider, name), [], 'made for articles isn’t findable')
    const listing = await page(owner, `${name} two`)
    await set(owner, listing)
    await assert.rejects(q(owner,
      `insert into public.social_posts (title, body, tags, article_subtitle, group_page_id) values ('t', 'b', '{}', 's', $1)`, [listing.id]),
    /not a publisher/)
    await set(owner, { id, binding })
    await assert.rejects(q(outsider, 'select public.group_page_articles_off($1)', [id]), /not the owner/)
    await q(owner, 'select public.group_page_articles_off($1)', [id])
    assert.equal((await rows('group_listings', id)).length, 1, 'Articles off leaves the listing')
    await remove(owner, { id })
    assert.deepEqual(await rows('group_pages', id), [])
    // An app from before public groups forgets the page after this, so nothing may stay behind.
    await q(owner, 'select public.group_page_turn_off($1)', [listing.id])
    assert.deepEqual([await rows('group_pages', listing.id), await rows('group_listings', listing.id)], [[], []])
  })

  test('a block between two people hides the listing, whichever of them made it', async () => {
    for (const byOwner of [true, false]) {
      const { owner, outsider, name } = await people()
      await set(owner, await page(owner, name))
      const [from, to] = byOwner ? [owner, outsider] : [outsider, owner]
      await q(from, 'select public.social_set_blocked($1, true)', [to.handle])
      assert.deepEqual(await search(outsider, name), [])
    }
  })

  test('block, report, and the limits', async () => {
    const { owner, outsider, name } = await people()
    const p = await page(owner, name)
    await set(owner, p)
    await q(outsider, 'select public.group_listing_report($1, $2)', [p.id, 'Spam'])
    assert.equal((await rows('group_listing_reports', p.id))[0].subject_id, owner.id)
    await assert.rejects(q(outsider, 'select * from public.group_listing_reports'))
    await q(outsider, 'select public.group_listing_block($1)', [p.id])
    assert.deepEqual(await search(outsider, name), [])
    assert.deepEqual(await search(outsider, 'Tr'), [], 'two letters find nothing')
    await assert.rejects(async () => { for (let i = 0; i < 25; i++) await search(owner, name) }, /too many/)
  })

  test('a block is undone by the person who made it, and by nobody else', async () => {
    const { owner, admin, outsider, name } = await people()
    const p = await page(owner, name)
    await set(owner, p)
    await q(outsider, 'select public.group_listing_block($1)', [p.id])
    assert.deepEqual(await search(outsider, name), [])
    const blocked = (u) => q(u, 'select * from public.group_listing_blocked()')
    assert.deepEqual(await blocked(outsider), [{ id: p.id, name }])
    assert.deepEqual(await blocked(admin), [])
    await q(admin, 'select public.group_listing_unblock($1)', [p.id])
    assert.equal((await blocked(outsider)).length, 1)
    await q(outsider, 'select public.group_listing_unblock($1)', [p.id])
    assert.deepEqual(await blocked(outsider), [])
    assert.equal((await search(outsider, name)).length, 1)
    await assert.rejects(q(null, 'select public.group_listing_unblock($1)', [p.id]))
    await assert.rejects(q(null, 'select * from public.group_listing_blocked()'))
  })
})
