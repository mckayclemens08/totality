import { test } from 'node:test'
import assert from 'node:assert/strict'
import { as, newDatabase, newUser } from './harness.js'

test('public articles reach subscribers, respect Social blocks, and disappear when unpublished', async () => {
  const db = await newDatabase()
  try {
    const writer = await newUser(db, 'writer')
    const reader = await newUser(db, 'reader')
    const other = await newUser(db, 'other')
    const inbox = user => as(db, user, q => q('select id, title from public.article_mail()'))
    const web = (handle, id) => as(db, null, q => q('select title from public.public_article($1, $2)', [handle, id]))

    assert.deepEqual(await as(db, reader, q => q("select public.article_subscription('writer', true) as subscribed")), [{ subscribed: true }])
    const [{ id }] = await as(db, writer, q => q(
      "insert into public.social_posts(title, article_subtitle, body) values ('Sundown', 'A field note', repeat('word ', 2400)) returning id"))
    assert.deepEqual(await inbox(reader), [{ id, title: 'Sundown' }])
    assert.deepEqual(await inbox(other), [])
    assert.deepEqual(await inbox(writer), [])
    assert.deepEqual(await web('writer', id), [{ title: 'Sundown' }])
    assert.deepEqual(await web('other', id), [])
    assert.deepEqual(await as(db, reader, q => q('select article_subtitle from public.social_for_you() where id = $1', [id])), [{ article_subtitle: 'A field note' }])
    await assert.rejects(as(db, null, q => q('select * from public.article_mail()')), /permission denied/)
    await assert.rejects(as(db, writer, q => q("insert into public.social_posts(title, body) values ('Post', repeat('word ', 2400))")), /check constraint/)

    await as(db, other, q => q('select public.social_unpublish_article($1)', [id]))
    assert.deepEqual(await inbox(reader), [{ id, title: 'Sundown' }])
    await as(db, writer, q => q("update public.social_posts set title = 'Sundown, edited' where id = $1", [id]))
    assert.deepEqual(await inbox(reader), [{ id, title: 'Sundown, edited' }])
    await as(db, writer, q => q('select public.block_contact($1)', [reader.id]))
    assert.deepEqual(await inbox(reader), [])
    assert.deepEqual(await as(db, reader, q => q('select * from public.social_post($1)', [id])), [])

    await as(db, writer, q => q('select public.social_unpublish_article($1)', [id]))
    assert.deepEqual(await web('writer', id), [])
  } finally {
    await db.close()
  }
})
