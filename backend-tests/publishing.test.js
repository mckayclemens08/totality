// Publishing (docs/publishing-spec.md): signed-out visitors read only published pages and public forms,
// through three functions; answers reach only the form's publisher; nothing else opens to anon.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { newDatabase, newUser, as } from './harness.js'

const check = readFileSync(new URL('../scripts/check-schema-invariants.sql', import.meta.url), 'utf8')
let db, n = 0
before(async () => { db = await newDatabase() })

const pair = async () => { n += 1; return [await newUser(db, `ana_p${n}`), await newUser(db, `eli_p${n}`)] }
const q = (u, sql, params = []) => as(db, u, (run) => run(sql, params))
const publish = (u, slug, doc = randomUUID()) => q(u,
  `insert into public.published_pages (doc_id, slug, title, group_name, body) values ($1, $2, 'Field notes', 'Kiln club', 'The first firing is Saturday.')`,
  [doc, slug]).then(() => doc)
const question = (id, required = false) => ({ id, name: 'Name', kind: 'text', required, options: [] })
const submitFrom = (ip, slug, answers) => as(db, null, async (run) => {
  await run(`select set_config('request.headers', $1, true)`, [JSON.stringify({ 'x-forwarded-for': `${ip}, 10.0.0.1` })])
  return (await run('select public.public_form_submit($1, $2) as r', [slug, JSON.stringify(answers)]))[0].r
})
const openForm = (u, slug, questions, form = randomUUID()) => q(u,
  `insert into public.public_forms (form_id, slug, title, group_name, questions) values ($1, $2, 'Sign up', 'Kiln club', $3)`,
  [form, slug, JSON.stringify(questions)]).then(() => form)
const submit = (slug, answers, trap = '') =>
  q(null, 'select public.public_form_submit($1, $2, $3) as r', [slug, JSON.stringify(answers), trap]).then((r) => r[0].r)

describe('publishing', () => {
  test('the schema check still passes, allowing only the three public functions', async () => {
    assert.deepEqual((await db.query(check)).rows, [])
  })

  test('anon reads a published page by its slug and nothing else; unpublishing removes it', async () => {
    const [ana, eli] = await pair()
    const doc = await publish(ana, `kiln-club-${n}/field-notes`)
    const page = await q(null, 'select * from public.public_page($1)', [`Kiln-Club-${n}/field-notes`])
    assert.equal(page[0].body, 'The first firing is Saturday.')
    assert.equal(page[0].handle, ana.handle, 'readers see who published it')
    await assert.rejects(q(null, 'select * from public.published_pages'))
    await assert.rejects(q(null, 'select * from public.published_page_for_doc($1)', [doc]))
    assert.deepEqual(await q(eli, 'select * from public.published_pages'), [], 'no listing for other accounts')
    const status = await q(eli, 'select slug, mine from public.published_page_for_doc($1)', [doc])
    assert.deepEqual(status, [{ slug: `kiln-club-${n}/field-notes`, mine: false }])
    assert.equal((await q(eli, 'delete from public.published_pages where doc_id = $1 returning id', [doc])).length, 0)
    await q(eli, `update public.published_pages set body = 'x' where doc_id = $1`, [doc])
    assert.equal((await q(null, 'select * from public.public_page($1)', [`kiln-club-${n}/field-notes`]))[0].body,
      'The first firing is Saturday.', 'another account can\'t change the page')
    await q(ana, 'delete from public.published_pages where doc_id = $1', [doc])
    assert.deepEqual(await q(null, 'select * from public.public_page($1)', [`kiln-club-${n}/field-notes`]), [])
  })

  test('a doc can\'t be published twice, and owner_id can\'t be forged', async () => {
    const [ana, eli] = await pair()
    const doc = await publish(ana, `g-${n}/one`)
    await assert.rejects(publish(eli, `g-${n}/two`, doc))
    await assert.rejects(q(eli,
      `insert into public.published_pages (owner_id, doc_id, slug, title, group_name, body) values ($1, $2, $3, 't', 'g', 'b')`,
      [ana.id, randomUUID(), `g-${n}/three`]))
  })

  test('public answers are checked, limited, and readable only by the publisher', async () => {
    const [ana, eli] = await pair()
    const slug = `kiln-club-${n}/sign-up`
    const id = randomUUID()
    const form = await openForm(ana, slug, [question(id, true)])
    assert.equal((await q(null, 'select title from public.public_form($1)', [slug]))[0].title, 'Sign up')
    assert.equal(await submit(slug, { [id]: 'Rosa' }), 'sent')
    assert.equal(await submit(slug, {}), 'invalid', 'a required answer is missing')
    assert.equal(await submit(slug, { [id]: 'Rosa', other: 'x' }), 'invalid', 'only the form\'s questions')
    assert.equal(await submit(slug, { [id]: 5 }), 'invalid')
    assert.equal(await submit(slug, { [id]: 'Bot' }, 'filled'), 'sent', 'a honeypot is accepted quietly')
    assert.equal(await submit('no-such/form', { [id]: 'Rosa' }), 'closed')
    await assert.rejects(q(null, 'select * from public.public_form_responses'))
    await assert.rejects(q(eli, `insert into public.public_form_responses (owner_id, form_id, answers) values ($1, $2, '{}')`, [ana.id, form]))
    assert.deepEqual(await q(eli, 'select * from public.public_form_responses'), [])
    const mine = await q(ana, 'select answers from public.public_form_responses where form_id = $1', [form])
    assert.deepEqual(mine.map((r) => r.answers), [{ [id]: 'Rosa' }])
    assert.equal((await q(ana, 'select waiting from public.public_form_for_form($1)', [form]))[0].waiting, 1)
    assert.equal((await q(eli, 'select waiting from public.public_form_for_form($1)', [form]))[0].waiting, null)

    await q(ana, 'update public.public_forms set accepting = false where form_id = $1', [form])
    assert.equal(await submit(slug, { [id]: 'Rosa' }), 'closed')
    await q(ana, 'update public.public_forms set accepting = true where form_id = $1', [form])
    for (let i = 0; i < 29; i += 1) await submit(slug, { [id]: `P${i}` })
    assert.equal(await submit(slug, { [id]: 'Late' }), 'busy', 'at most 30 a minute per form')
    await q(ana, 'delete from public.public_form_responses where form_id = $1', [form])
    assert.equal((await q(ana, 'select count(*)::int as c from public.public_form_responses')).at(0).c, 0)
  })

  test('one account can publish at most 100 pages', async () => {
    const [ana] = await pair()
    for (let i = 0; i < 100; i += 1) await publish(ana, `spam-${n}/p${i}`)
    await assert.rejects(publish(ana, `spam-${n}/p100`), /too many published pages/)
  })

  test('one sender gets 5 answers per form in 10 minutes; others still get through', async () => {
    const [ana] = await pair()
    const slug = `ip-${n}/form`
    const id = randomUUID()
    await openForm(ana, slug, [question(id, true)])
    for (let i = 0; i < 5; i += 1) assert.equal(await submitFrom('203.0.113.7', slug, { [id]: `A${i}` }), 'sent')
    assert.equal(await submitFrom('203.0.113.7', slug, { [id]: 'A5' }), 'busy')
    assert.equal(await submitFrom('198.51.100.2', slug, { [id]: 'B' }), 'sent')
    await assert.rejects(q(null, 'select * from private.public_form_senders'))
  })

  test('malformed questions are refused, and any member can take a page down', async () => {
    const [ana, eli] = await pair()
    for (const bad of [[{ name: 'x', kind: 'text', required: true, options: [] }],
                       [{ ...question(randomUUID()), required: 'yes' }],
                       [{ ...question(randomUUID()), kind: 'script' }]]) {
      await assert.rejects(openForm(ana, `bad-${n}/f${Math.random().toString(36).slice(2, 7)}`, bad))
    }
    const doc = await publish(eli, `stuck-${n}/page`)
    await q(ana, 'select public.unpublish_page_for_doc($1)', [doc])
    assert.deepEqual(await q(null, 'select * from public.public_page($1)', [`stuck-${n}/page`]), [])
    await assert.rejects(q(null, 'select public.unpublish_page_for_doc($1)', [doc]))
  })
})
