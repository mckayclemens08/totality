import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { as, newDatabase, newUser } from './harness.js'

test('public post retries reuse a post ID for the same author and keep the original content', async () => {
  const db = await newDatabase()
  try {
    const writer = await newUser(db, 'writer')
    const other = await newUser(db, 'other')
    const submission = randomUUID()
    const submit = (user, body) => as(db, user, q => q(
      "select public.social_submit_post($1, null, $2, array[]::text[], '[]'::jsonb) as id",
      [submission, body]))
    const [{ id }] = await submit(writer, 'First attempt')
    assert.deepEqual(await submit(writer, 'Different retry body'), [{ id }])
    const [{ id: otherID }] = await submit(other, 'Another author')
    assert.notEqual(otherID, id)
    assert.deepEqual(await db.query('select body from public.social_posts where id = $1', [id]).then(r => r.rows),
      [{ body: 'First attempt' }])
    await assert.rejects(submit(null, 'Signed out'), /permission denied/)
    await assert.rejects(as(db, writer, q => q(
      "select public.social_submit_post($1, null, '', array[]::text[], '[]'::jsonb)", [randomUUID()])),
    /check constraint/)
    await as(db, writer, q => q("insert into public.social_posts(body) values ('Legacy client')"))
    assert.deepEqual(await db.query('select count(*)::int as count from public.social_posts').then(r => r.rows),
      [{ count: 3 }])
  } finally {
    await db.close()
  }
})
