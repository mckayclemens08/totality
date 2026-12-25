// Articles from a group (docs/group-articles-design.md): the database alone decides who may put a group's page on
// an article, now and at every later change, and a page always has an owner.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { createHmac, randomBytes, randomUUID } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { newDatabase, newUser, as } from './harness.js'

const check = readFileSync(new URL('../scripts/check-schema-invariants.sql', import.meta.url), 'utf8')
const rollback = readFileSync(new URL('../scripts/rollback-group-articles.sql', import.meta.url), 'utf8')
let db, n = 0
before(async () => { db = await newDatabase() })

// McKay owns Trail Crew, Dana is an admin on its list, Priya is in the group and not on the list.
const people = async () => {
  n += 1
  const [mckay, dana, priya] = [await newUser(db, `mckay_g${n}`), await newUser(db, `dana_g${n}`), await newUser(db, `priya_g${n}`)]
  const page = await create(mckay)
  await may(mckay, page, dana)
  return { mckay, dana, priya, page }
}
const q = (u, sql, params = []) => as(db, u, (run) => run(sql, params))
// As a phone makes one: a keyed hash of the group's room. The key never leaves the room.
const bind = (room = '!crew:totality', key = randomBytes(32)) => createHmac('sha256', key).update(room).digest('hex')
const create = (u, name = 'Trail Crew', binding = bind()) => q(u, 'select public.group_page_create($1, $2) as id', [name, binding]).then((r) => r[0].id)
const offer = (u, page, person, binding = bind()) => q(u, 'select public.group_page_offer($1, $2, $3)', [page, person?.handle ?? null, binding])
// With the binding the server has now, unless a test says which one the phone checked.
const accept = async (u, page, binding) => q(u, 'select public.group_page_accept($1, $2)', [page, binding
  ?? (await db.query('select coalesce(next_binding, binding) as b from public.group_pages where id = $1', [page])).rows[0]?.b])
const close = async (u, page, binding) => (await q(u, 'select public.group_page_close($1, $2) as done', [page, binding ?? await bindingOf(page)]))[0].done
const may = (u, page, person, on = true) => q(u, 'select public.group_page_set_publisher($1, $2, $3)', [page, person.handle, on])
const publish = (u, page, title = 'Nine miles above the fog') => q(u,
  `insert into public.social_posts (title, body, tags, article_subtitle, group_page_id)
   values ($1, 'We left the trailhead at six.', '{hiking}', 'A ridge walk', $2) returning *`, [title, page]).then((r) => r[0])
const edit = (u, post, body = 'We left at seven.') => q(u,
  'update public.social_posts set body = $2 where id = $1 returning body', [post.id, body])
const read = (u, post) => q(u, 'select * from public.public_article($1, $2)', [post.handle, post.id]).then((r) => r[0])
const live = async (post) => (await db.query('select article_unpublished_at is null as up from public.social_posts where id = $1', [post.id])).rows[0].up
const pageOf = async (post) => (await db.query('select group_page_id as id from public.social_posts where id = $1', [post.id])).rows[0].id
const list = (u, page) => q(u, 'select handle from public.group_page_people($1)', [page]).then((r) => r.map((x) => x.handle))
const status = (u, page) => q(u, 'select * from public.group_page_status($1)', [[page]]).then((r) => r[0])
const bindingOf = async (page) => (await db.query('select binding from public.group_pages where id = $1', [page])).rows[0].binding
const articles = (u, page) => q(u, 'select title, handle from public.group_page_articles($1)', [page])
const refused = /group page: not a publisher/

describe('articles from a group', () => {
  test('the schema check still passes', async () => {
    assert.deepEqual((await db.query(check)).rows, [])
  })

  test('the owner and people on the list publish; the byline has the group and the writer everywhere', async () => {
    const { mckay, dana, priya, page } = await people()
    const byOwner = await publish(mckay, page)
    const byDana = await publish(dana, page, 'Lost Lake in two days')
    assert.equal(byDana.owner_id, dana.id)

    const signedOut = await read(null, { id: byDana.id, handle: dana.handle })
    assert.equal(signedOut.group_name, 'Trail Crew')
    assert.equal(signedOut.handle, dana.handle)
    assert.equal(await read(null, { id: byDana.id, handle: mckay.handle }), undefined, 'the address stays the writer’s')

    await q(priya, 'select public.social_follow($1)', [dana.handle])
    const rows = {
      forYou: await q(priya, 'select * from public.social_for_you(60, null)'),
      following: await q(priya, 'select * from public.social_following_feed()'),
      profile: await q(priya, 'select * from public.social_posts_by($1)', [dana.handle]),
      one: await q(priya, 'select * from public.social_post($1)', [byDana.id]),
    }
    for (const [where, found] of Object.entries(rows)) {
      const row = found.find((r) => r.id === byDana.id)
      assert.equal(row.group_name, 'Trail Crew', where)
      assert.equal(row.handle, dana.handle, where)
    }
    await q(priya, 'insert into public.social_reposts (post_id) values ($1)', [byDana.id])
    assert.equal((await q(priya, 'select post from public.social_reposts_feed()'))[0].post.group_name, 'Trail Crew')
    assert.equal(await live(byOwner), true)
  })

  test('Mail says which group an article came from', async () => {
    const { dana, priya, page } = await people()
    await q(priya, 'select public.article_subscription($1, true)', [dana.handle])
    await publish(dana, page)
    await publish(dana, null, 'My own')
    const mail = await q(priya, 'select title, handle, group_name from public.article_mail()')
    assert.deepEqual(mail.map((m) => [m.title, m.group_name]).sort(), [['My own', null], ['Nine miles above the fog', 'Trail Crew']])
  })

  test('nobody else can put the page on an article, however they ask', async () => {
    const { mckay, dana, priya, page } = await people()
    await assert.rejects(publish(priya, page), refused)
    await assert.rejects(publish(dana, randomUUID()), refused)
    await assert.rejects(publish(null, page))
    // By editing an article already up, one's own or a group's.
    const own = await publish(priya, null)
    await assert.rejects(q(priya, 'update public.social_posts set group_page_id = $2 where id = $1', [own.id, page]), /permission denied/)
    const danas = await publish(dana, page)
    await assert.rejects(q(dana, 'update public.social_posts set group_page_id = null where id = $1', [danas.id]), /permission denied/)
    // Even with the column granted, the rule itself refuses.
    await db.exec('grant update (group_page_id) on public.social_posts to authenticated')
    const other = await create(mckay, 'Book Club')
    await assert.rejects(q(priya, 'update public.social_posts set group_page_id = $2 where id = $1', [own.id, page]), /fixed once published/)
    await assert.rejects(q(mckay, 'update public.social_posts set group_page_id = $2 where id = $1', [(await publish(mckay, null)).id, page]), /fixed once published/)
    await assert.rejects(q(dana, 'update public.social_posts set group_page_id = null where id = $1', [danas.id]), /fixed once published/)
    await assert.rejects(q(mckay, 'update public.social_posts set group_page_id = $2 where id = $1', [(await publish(mckay, page)).id, other]), /fixed once published/)
    await db.exec('revoke update (group_page_id) on public.social_posts from authenticated')
    assert.equal(await pageOf(own), null)
    // As somebody else.
    await assert.rejects(q(priya, `insert into public.social_posts (owner_id, title, body, article_subtitle, group_page_id)
      values ($1, 't', 'b', '', $2)`, [dana.id, page]))
    // Not on an ordinary post.
    await assert.rejects(q(dana, `insert into public.social_posts (body, group_page_id) values ('hi', $1)`, [page]), /social_posts_group_article/)
    await assert.rejects(q(dana, 'update public.social_posts set article_subtitle = null where id = $1', [danas.id]), /social_posts_group_article/)
  })

  test('someone taken off the list publishes and edits nothing more, and can still take their own down', async () => {
    const { mckay, dana, page } = await people()
    const first = await publish(dana, page)
    assert.equal((await edit(dana, first))[0].body, 'We left at seven.')
    await may(mckay, page, dana, false)
    await assert.rejects(publish(dana, page), refused)
    await assert.rejects(edit(dana, first, 'Changed after leaving'), refused)
    await assert.rejects(q(dana, 'update public.social_posts set title = $2 where id = $1', [first.id, 'x']), refused)
    assert.equal(await live(first), true, 'it stays up')
    assert.equal(await pageOf(first), page)
    await assert.rejects(q(dana, 'select public.group_page_take_down($1, $2)', [page, first.id]), refused)
    await q(dana, 'select public.social_unpublish_article($1)', [first.id])
    assert.equal(await live(first), false)
    await publish(dana, null, 'Mine') // their own still goes up
    await may(mckay, page, dana)
    await publish(dana, page)
  })

  test('the owner and people on the list take down any of the group’s articles, and only those', async () => {
    const { mckay, dana, priya, page } = await people()
    const [a, b] = [await publish(mckay, page, 'A'), await publish(dana, page, 'B')]
    const danasOwn = await publish(dana, null, 'Own')
    await assert.rejects(q(priya, 'select public.group_page_take_down($1, $2)', [page, a.id]), refused)
    await assert.rejects(q(null, 'select public.group_page_take_down($1, $2)', [page, a.id]))
    await q(dana, 'select public.group_page_take_down($1, $2)', [page, a.id])
    await q(mckay, 'select public.group_page_take_down($1, $2)', [page, b.id])
    await q(mckay, 'select public.group_page_take_down($1, $2)', [page, danasOwn.id])
    assert.deepEqual([await live(a), await live(b), await live(danasOwn)], [false, false, true])
    assert.equal(await read(null, { id: a.id, handle: mckay.handle }), undefined)
    // Another group's owner has no say here.
    const theirs = await create(priya, 'Studio North')
    await q(priya, 'select public.group_page_take_down($1, $2)', [theirs, danasOwn.id])
    assert.equal(await live(danasOwn), true)
  })

  test('only the owner changes the page', async () => {
    const { mckay, dana, priya, page } = await people()
    for (const u of [dana, priya]) {
      await assert.rejects(may(u, page, priya), /not the owner/)
      await assert.rejects(may(u, page, dana, false), /not the owner/)
      await assert.rejects(q(u, 'select public.group_page_rename($1, $2)', [page, 'Mine now']), /not the owner/)
      await assert.rejects(q(u, 'select public.group_page_turn_off($1)', [page]), /not the owner/)
      await assert.rejects(offer(u, page, u), /not the owner/)
      await assert.rejects(accept(u, page), /not offered/)
      for (const sql of ['update public.group_pages set owner_id = auth.uid()', 'delete from public.group_pages',
                         `insert into public.group_pages (name) values ('Trail Crew')`,
                         'insert into public.group_page_publishers select id, auth.uid(), auth.uid() from public.group_pages',
                         'delete from public.group_page_publishers']) {
        await assert.rejects(q(u, sql), /permission denied/, sql)
      }
    }
    assert.deepEqual(await list(mckay, page), [dana.handle])
  })

  test('only the owner sees who is on the list, and others learn only what they may do', async () => {
    const { mckay, dana, priya, page } = await people()
    assert.deepEqual(await list(dana, page), [])
    assert.deepEqual(await list(priya, page), [])
    assert.deepEqual((await q(dana, 'select publisher_id from public.group_page_publishers')).map((r) => r.publisher_id), [dana.id])
    assert.deepEqual(await q(priya, 'select * from public.group_page_publishers'), [])
    assert.deepEqual(await q(priya, 'select * from public.group_pages'), [])
    const seen = { id: page, name: 'Trail Crew', next_owner: null, offered_to_me: false, offered_binding: null, binding: await bindingOf(page) }
    assert.deepEqual(await status(mckay, page), { ...seen, is_owner: true, may_publish: true })
    assert.deepEqual(await status(dana, page), { ...seen, is_owner: false, may_publish: true })
    assert.deepEqual(await status(priya, page), { ...seen, is_owner: false, may_publish: false })
    assert.equal(await status(priya, randomUUID()), undefined)
    await assert.rejects(q(null, 'select * from public.group_page_status($1)', [[page]]))
  })

  test('renaming reaches every article already up', async () => {
    const { mckay, dana, page } = await people()
    const post = await publish(dana, page)
    await q(mckay, 'select public.group_page_rename($1, $2)', [page, '  Ridge Crew '])
    const now = await read(null, { id: post.id, handle: dana.handle })
    assert.equal(now.group_name, 'Ridge Crew')
    assert.equal(now.edited_at, null, 'the article itself wasn’t edited')
    for (const bad of ['', '   ', 'x'.repeat(81), 'Trail\nCrew']) {
      await assert.rejects(q(mckay, 'select public.group_page_rename($1, $2)', [page, bad]))
      await assert.rejects(create(mckay, bad))
    }
  })

  test('turning off takes everything down, forgets the list, and nothing comes back with a new page', async () => {
    const { mckay, dana, priya, page } = await people()
    const [a, b, own] = [await publish(mckay, page), await publish(dana, page), await publish(dana, null)]
    await q(mckay, 'select public.group_page_turn_off($1)', [page])
    await q(mckay, 'select public.group_page_turn_off($1)', [page]) // safe to repeat
    assert.deepEqual([await live(a), await live(b), await live(own)], [false, false, true])
    assert.equal(await status(mckay, page), undefined)
    assert.equal((await db.query('select 1 from public.group_page_publishers where page_id = $1', [page])).rows.length, 0)
    await assert.rejects(publish(dana, page), refused)
    assert.equal((await q(priya, 'select * from public.social_posts_by($1)', [dana.handle])).length, 1)
    const again = await create(mckay)
    assert.notEqual(again, page)
    assert.deepEqual(await articles(mckay, again), [])
    assert.equal(await live(b), false)
  })

  test('the published list shows what each person could read, and only an ID more to people who may take articles down', async () => {
    const { mckay, dana, priya, page } = await people()
    await publish(mckay, page, 'By McKay')
    const danas = await publish(dana, page, 'By Dana')
    assert.equal((await articles(priya, page)).length, 2)
    await q(dana, 'select public.block_contact($1)', [mckay.id])
    await q(dana, 'select public.block_contact($1)', [priya.id])
    const hidden = { id: danas.id, title: null, handle: null, published_at: null }
    const all = (u) => q(u, 'select * from public.group_page_articles($1)', [page])
    // A block can't keep it up, and doesn't say whose it is or what it's called.
    assert.deepEqual((await all(mckay)).slice(1), [hidden])
    assert.equal((await all(mckay))[0].title, 'By McKay')
    assert.deepEqual((await articles(priya, page)).map((a) => a.title), ['By McKay'])
    await q(mckay, 'select public.group_page_take_down($1, $2)', [page, danas.id])
    await may(mckay, page, dana, false) // a block can't keep someone on the list either
    assert.deepEqual(await list(mckay, page), [])
    await assert.rejects(may(mckay, page, dana), /no such person/)
    await assert.rejects(may(mckay, page, { handle: 'nobody_at_all' }), /no such person/)
  })

  test('a writer who goes private is hidden from everyone on the list who doesn’t follow them', async () => {
    const { mckay, dana, priya, page } = await people()
    await may(mckay, page, priya)
    const post = await publish(dana, page, 'By Dana')
    await q(mckay, 'select public.social_follow($1)', [dana.handle])
    await db.query(`insert into public.social_settings (owner_id, private_account) values ($1, true)
      on conflict (owner_id) do update set private_account = true`, [dana.id])
    const all = (u) => q(u, 'select * from public.group_page_articles($1)', [page])
    assert.deepEqual(await all(priya), [{ id: post.id, title: null, handle: null, published_at: null }])
    assert.equal((await all(mckay))[0].title, 'By Dana', 'they followed Dana before')
    assert.equal((await all(dana))[0].title, 'By Dana')
    const stranger = await newUser(db, `lee_g${n}`)
    assert.deepEqual(await all(stranger), [], 'someone who can’t take it down gets no ID either')
    await q(priya, 'select public.group_page_take_down($1, $2)', [page, post.id])
    assert.equal(await live(post), false)
  })

  test('handing over: only the person named can take it, and it is never without an owner', async () => {
    const { mckay, dana, priya, page } = await people()
    const post = await publish(mckay, page)
    await offer(mckay, page, dana)
    assert.equal((await status(mckay, page)).next_owner, dana.handle)
    assert.deepEqual([(await status(dana, page)).offered_to_me, (await status(dana, page)).next_owner], [true, null])
    await assert.rejects(accept(priya, page), /not offered/)
    assert.equal((await status(mckay, page)).is_owner, true, 'still theirs until it is taken')
    // Called off: the offer is gone.
    await offer(mckay, page, null)
    await assert.rejects(accept(dana, page), /not offered/)

    await offer(mckay, page, dana)
    await offer(mckay, page, dana)
    await accept(dana, page)
    await accept(dana, page) // safe to repeat
    assert.equal((await status(dana, page)).is_owner, true)
    assert.deepEqual(await list(dana, page), [mckay.handle], 'the owner before is on the list, the new one isn’t')
    await assert.rejects(q(mckay, 'select public.group_page_rename($1, $2)', [page, 'Mine']), /not the owner/)
    assert.equal(await live(post), true)
    await may(dana, page, mckay, false)
    await assert.rejects(edit(mckay, post), refused)
    await assert.rejects(offer(mckay, page, mckay), /not the owner/)
  })

  test('which group a page belongs to is its owner’s word alone, and only an accepted offer moves it', async () => {
    const { mckay, dana, priya, page } = await people()
    const [first, next] = [await bindingOf(page), bind('!crew2:totality')]
    for (const bad of [null, '', '!crew:totality', first.toUpperCase(), first.slice(1)]) {
      await assert.rejects(create(mckay, 'Trail Crew', bad), undefined, String(bad))
      await assert.rejects(offer(mckay, page, dana, bad), undefined, String(bad))
    }
    for (const u of [dana, priya]) {
      await assert.rejects(q(u, 'update public.group_pages set binding = $1', [next]), /permission denied/)
      await assert.rejects(offer(u, page, u, next), /not the owner/)
    }
    // Being told a page's ID gives no way to it, and no offer means nothing to accept.
    await assert.rejects(accept(dana, page), /not offered/)
    await offer(mckay, page, dana, next)
    assert.deepEqual([(await status(dana, page)).binding, (await status(dana, page)).offered_binding], [first, next])
    assert.equal((await status(mckay, page)).offered_binding, next)
    assert.equal((await status(priya, page)).offered_binding, null)
    await accept(dana, page)
    const now = await status(dana, page)
    assert.deepEqual([now.binding, now.offered_binding, now.next_owner], [next, null, null])
  })

  test('accepting takes only the offer the phone checked, and no more pages than an account may have', async () => {
    const { mckay, dana, page } = await people()
    const [checked, other] = [bind('!crew2:totality'), bind('!skiers:totality')]
    await offer(mckay, page, dana, checked)
    await offer(mckay, page, dana, other) // changed after Dana's phone looked
    for (const wrong of [checked, '']) await assert.rejects(accept(dana, page, wrong), /not offered/)
    await assert.rejects(q(dana, 'select public.group_page_accept($1, null)', [page]), /not offered/)
    assert.equal((await status(mckay, page)).is_owner, true)

    const theirs = []
    for (let i = 0; i < 20; i += 1) theirs.push(await create(dana, `Group ${i}`))
    await assert.rejects(accept(dana, page, other), /too many/)
    assert.equal((await status(mckay, page)).is_owner, true)
    assert.deepEqual(await list(mckay, page), [dana.handle], 'nothing changed')
    await q(dana, 'select public.group_page_turn_off($1)', [theirs[0]])
    await accept(dana, page, other)
    await accept(dana, page, other) // a repeat isn't one more
    assert.equal((await status(dana, page)).binding, other)
    await assert.rejects(accept(dana, page, checked), /not offered/, 'theirs, but not for that group')
  })

  test('closing a page before its group is deleted says yes only when everything is down', async () => {
    const { mckay, dana, priya, page } = await people()
    await may(mckay, page, priya)
    const posts = [await publish(mckay, page), await publish(dana, page), await publish(priya, page)]
    const up = () => Promise.all(posts.map(live))
    // Dana can't read Priya's now.
    await q(priya, 'select public.block_contact($1)', [dana.id])
    // Taken off the list after their phone looked: refused, not an empty list.
    await may(mckay, page, dana, false)
    await assert.rejects(close(dana, page), refused)
    await may(mckay, page, dana)
    // Nor for a group the page isn't for.
    await assert.rejects(close(dana, page, bind()), /moved/)
    await assert.rejects(close(mckay, page, bind()), /moved/)
    assert.deepEqual(await up(), [true, true, true])

    assert.equal(await close(dana, page), true)
    assert.deepEqual(await up(), [false, false, false], 'a private or blocking writer’s too')
    assert.equal((await status(mckay, page)).is_owner, true, 'only its owner’s closing ends the page')
    const binding = await bindingOf(page)
    const more = await publish(dana, page)
    assert.equal(await close(mckay, page, binding), true)
    assert.equal(await live(more), false)
    assert.equal(await status(mckay, page), undefined)
    assert.equal(await close(mckay, page, binding), true, 'already gone')
  })

  test('the owner leaving Totality leaves other people’s articles up as their own', async () => {
    const { mckay, dana, page } = await people()
    const [mine, danas] = [await publish(mckay, page), await publish(dana, page)]
    await db.query('delete from auth.users where id = $1', [mckay.id])
    assert.equal((await db.query('select 1 from public.social_posts where id = $1', [mine.id])).rows.length, 0)
    const now = await read(null, { id: danas.id, handle: dana.handle })
    assert.deepEqual([now.group_name, now.handle, now.edited_at], [null, dana.handle, null])
    await edit(dana, danas) // and it's theirs to change
  })

  test('someone on the list or named next leaving Totality doesn’t disturb the page', async () => {
    const { mckay, dana, priya, page } = await people()
    await offer(mckay, page, priya)
    await db.query('delete from auth.users where id = any ($1)', [[dana.id, priya.id]])
    assert.deepEqual(await list(mckay, page), [])
    const now = await status(mckay, page)
    assert.deepEqual([now.is_owner, now.next_owner], [true, null])
  })

  test('a private account can’t publish as a group', async () => {
    const { dana, page } = await people()
    await db.query(`insert into public.social_settings (owner_id, private_account) values ($1, true)
      on conflict (owner_id) do update set private_account = true`, [dana.id])
    await assert.rejects(publish(dana, page), /private account/)
    await publish(dana, null)
  })

  test('twenty people on a list, twenty pages an account, and sixty posts an hour whichever name they go under', async () => {
    const { mckay, dana, page } = await people()
    const more = []
    for (let i = 0; i < 20; i += 1) more.push(await newUser(db, `adm_${n}_${i}`))
    for (const u of more.slice(0, 19)) await may(mckay, page, u)
    await may(mckay, page, more[18]) // already on it
    await assert.rejects(may(mckay, page, more[19]), /too many/)
    // Taking the page over with a full list still works; the owner before just isn't added.
    await offer(mckay, page, more[19])
    await accept(more[19], page)
    assert.equal((await list(more[19], page)).length, 20)
    for (let i = 0; i < 20; i += 1) await create(mckay, `Group ${i}`)
    await assert.rejects(create(mckay), /too many/)
    for (let i = 0; i < 30; i += 1) { await publish(dana, page); await publish(dana, null) }
    await assert.rejects(publish(dana, page))
  })

  test('an app that knows nothing of groups publishes, edits and reads as before', async () => {
    const { dana, priya, page } = await people()
    const [old] = await q(dana, `insert into public.social_posts (title, body, tags, media, article_subtitle)
      values ('Old app', 'Words', '{}', '[]', '') returning *`)
    assert.equal(old.group_page_id, null)
    await q(dana, `update public.social_posts set title = 'Old app, edited', body = 'Words', tags = '{}', media = '[]', article_subtitle = '' where id = $1`, [old.id])
    // It can also edit the text of a group's article, which stays the group's.
    const group = await publish(dana, page)
    await q(dana, `update public.social_posts set title = 'New title', body = 'Words', tags = '{}', media = '[]', article_subtitle = '' where id = $1`, [group.id])
    assert.equal(await pageOf(group), page)
    const [row] = await q(priya, 'select * from public.social_post($1)', [old.id])
    assert.deepEqual([row.title, row.group_name], ['Old app, edited', null])
  })

  // Needs `grant update (media)` from 20261223000002_article_media_update_grant.sql.
  test('an edit from an old app and a new one goes through, cover and all, with the checks kept', async () => {
    const { mckay, dana, page } = await people()
    const cover = (u) => ({ kind: 'photo', path: `${u.id}/${randomUUID()}`, size: 1000, width: 1200, height: 800, store: 'totality' })
    // Every app sends the cover with each edit, changed or not. Neither sends the group: the new one also leaves alone
    // an article that was taken down.
    const send = (u, id, media, body = 'We left at seven.', more = '') => q(u,
      `update public.social_posts set title = 'Nine miles', article_subtitle = '', body = $3, tags = '{}', media = $2
       where id = $1 ${more} returning media, group_page_id`, [id, JSON.stringify(media), body])
    const upOnly = 'and article_unpublished_at is null'
    for (const post of [await publish(dana, page), await publish(dana, null)]) {
      const now = cover(dana)
      for (const more of ['', upOnly]) {
        for (const media of [[], [now], [now]]) {
          assert.deepEqual(await send(dana, post.id, media, 'We left at seven.', more), [{ media, group_page_id: post.group_page_id }])
        }
      }
      await assert.rejects(send(dana, post.id, [cover(mckay)]), /social_posts_media_valid/, 'somebody else’s file')
      await assert.rejects(send(dana, post.id, [{ ...cover(dana), key: 'k' }]), /social_posts_media_valid/)
      assert.deepEqual(await send(mckay, post.id, []), [], 'not even the page’s owner changes someone’s article')
    }
    // A change to the cover alone is a change to what readers see, so it needs the list too.
    const post = await publish(dana, page)
    await may(mckay, page, dana, false)
    await assert.rejects(q(dana, 'update public.social_posts set media = $2 where id = $1', [post.id, JSON.stringify([cover(dana)])]), refused)
    await assert.rejects(send(dana, post.id, [cover(dana)]), refused)
    await q(mckay, 'select public.group_page_take_down($1, $2)', [page, post.id])
    assert.deepEqual(await send(dana, post.id, [], 'x', upOnly), [], 'nothing to change once it’s down')
  })

  test('the rollback leaves the articles, their writers and the schema check as they were', async () => {
    const fresh = await newDatabase()
    const keep = db
    db = fresh
    try {
      const { dana, priya, page } = await people()
      const post = await publish(dana, page)
      const results = await fresh.exec(rollback)
      assert.deepEqual(results[results.length - 1].rows, [{ result: 'ok' }])
      const now = await read(null, { id: post.id, handle: dana.handle })
      assert.equal(now.title, 'Nine miles above the fog')
      assert.equal('group_name' in now, false)
      assert.equal((await q(priya, 'select * from public.social_for_you(30, null)')).length, 1)
      assert.deepEqual(await q(priya, 'select * from public.article_mail()'), [])
      assert.deepEqual((await fresh.query(check)).rows, [])
    } finally { db = keep }
  })
})
