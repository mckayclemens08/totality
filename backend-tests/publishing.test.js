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
    for (let i = 0; i < 29; i += 1) assert.equal(await submitFrom(`192.0.2.${i + 1}`, slug, { [id]: `P${i}` }), 'sent')
    assert.equal(await submit(slug, { [id]: 'Late' }), 'busy', 'at most 30 a minute per form')
    await q(ana, 'delete from public.public_form_responses where form_id = $1', [form])
    assert.equal((await q(ana, 'select count(*)::int as c from public.public_form_responses')).at(0).c, 0)
  })

  test('typed answers follow the published controls', async () => {
    const [ana] = await pair()
    const slug = `typed-${n}/form`
    const fields = ['select', 'number', 'date', 'checkbox', 'select'].map(kind => ({ ...question(randomUUID()), kind }))
    fields[0].options = [' Red ', 'Blue']
    await openForm(ana, slug, fields)
    const [color, count, day, box, free] = fields.map(f => f.id)
    for (const [id, value] of [[color, 'Green'], [count, 'NaN'], [count, '1e9999'], [day, '2025-02-29'],
                               [day, 'today'], [box, 'false'], [box, 'yes']]) {
      assert.equal(await submit(slug, { [id]: value }), 'invalid', value)
    }
    assert.equal(await submit(slug, { [color]: 'Red', [count]: '-.5e+2', [day]: '2024-02-29',
      [box]: 'true', [free]: 'Other' }), 'sent')
    assert.equal(await submit(slug, {}), 'sent')
  })

  test('missing addresses share a per-form limit and submissions lock before counting', async () => {
    const [ana] = await pair()
    const slug = `unknown-${n}/form`
    const field = question(randomUUID())
    await openForm(ana, slug, [field])
    await openForm(ana, slug + 'b', [field])
    for (let i = 0; i < 5; i++) assert.equal(await submit(slug, {}), 'sent')
    assert.equal(await submit(slug, {}), 'busy')
    assert.equal(await submit(slug + 'b', {}), 'sent')
    const { rows } = await db.query("select prosrc from pg_proc where proname = 'public_form_submit'")
    assert.match(rows[0].prosrc, /from public.public_forms .*for update;[\s\S]*count\(\*\)[\s\S]*insert into public.public_form_responses/i)
  })

  test('sender hashes require the private installation key', async () => {
    const [ana] = await pair()
    const slug = `keyed-${n}/form`
    const form = await openForm(ana, slug, [question(randomUUID())])
    assert.equal(await submitFrom('192.0.2.5', slug, {}), 'sent')
    for (const user of [null, ana]) await assert.rejects(q(user, 'select secret from private.public_form_sender_key'))
    const { rows } = await db.query(`select sender = extensions.hmac(convert_to(form_id::text || '|192.0.2.5', 'UTF8'),
      secret, 'sha256') as keyed from private.public_form_senders cross join private.public_form_sender_key where form_id = $1`, [form])
    assert.deepEqual(rows, [{ keyed: true }])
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

describe('the bot check on public forms', () => {
  const pass = () => randomUUID().replaceAll('-', '') + randomUUID().replaceAll('-', '')
  const add = (value) => db.query('select public.public_form_pass_add($1)', [value])
  const send = (slug, answers, value) => as(db, null, async (run) =>
    (await run('select public.public_form_submit($1, $2, $3, $4) as r', [slug, JSON.stringify(answers), '', value]))[0].r)

  test('off, it changes nothing; on, each set of answers needs its own fresh pass', async () => {
    const [ana] = await pair()
    const name = randomUUID()
    const slug = `checked-${n}/sign-up`
    await openForm(ana, slug, [question(name, true)])
    assert.equal(await submit(slug, { [name]: 'Eli' }), 'sent')
    await db.query('update private.public_form_check set needed = true')
    try {
      assert.equal(await submit(slug, { [name]: 'Eli' }), 'unchecked')
      assert.equal(await send(slug, { [name]: 'Eli' }, pass()), 'unchecked', 'a made-up pass')
      const mine = pass()
      await add(mine)
      assert.equal(await send(slug, {}, mine), 'invalid')
      assert.equal(await send(slug, { [name]: 'Eli' }, mine), 'sent', 'a mistake didn\'t spend it')
      assert.equal(await send(slug, { [name]: 'Eli' }, mine), 'unchecked', 'it works once')
      const old = pass()
      await add(old)
      await db.query(`update private.public_form_passes set made_at = now() - interval '11 minutes'`)
      assert.equal(await send(slug, { [name]: 'Eli' }, old), 'unchecked', 'it runs out')
    } finally {
      await db.query('update private.public_form_check set needed = false')
    }
  })

  test('nobody but the server can make a pass', async () => {
    const [ana] = await pair()
    await assert.rejects(q(null, 'select public.public_form_pass_add($1)', [pass()]))
    await assert.rejects(q(ana, 'select public.public_form_pass_add($1)', [pass()]))
  })
})

describe('a private doc\'s web page', () => {
  test('publishes with no group name, shows who published it, and gives nobody a new right', async () => {
    const [ana, eli] = await pair()
    const slug = `ana-${n}/packing`, doc = randomUUID()
    await q(ana, `insert into public.published_pages (doc_id, slug, title, group_name, body) values ($1, $2, 'Packing', null, 'Two ropes.')`, [doc, slug])
    const [page] = await q(null, 'select * from public.public_page($1)', [slug])
    assert.equal(page.group_name, null)
    assert.equal(page.handle, ana.handle)
    await assert.rejects(q(null, 'select * from public.published_pages'))
    assert.deepEqual(await q(eli, 'select * from public.published_pages'), [])
    await q(eli, `update public.published_pages set body = 'x' where doc_id = $1`, [doc])
    assert.equal((await q(null, 'select * from public.public_page($1)', [slug]))[0].body, 'Two ropes.')
    await assert.rejects(q(ana, `update public.published_pages set group_name = '' where doc_id = $1`, [doc]), 'the length check stays')
  })
})
