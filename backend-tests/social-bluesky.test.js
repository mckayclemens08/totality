import { test, before, after } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { newDatabase, newUser, as } from './harness.js'

let db
before(async () => { db = await newDatabase() })
after(async () => { await db?.close() })

const ciphertext = "decode(repeat('a5', 425), 'hex')"
const lists = [['social_bluesky_saves', 2000], ['social_bluesky_hidden', 5000]]

for (const [table, cap] of lists) {
  test(`${table} keeps sealed rows owner-only and makes duplicates idempotent`, async () => {
    const owner = await newUser(db)
    const other = await newUser(db)
    const digest = randomUUID()
    const insert = `insert into public.${table} (owner_id, digest, ciphertext) values ($1, $2, ${ciphertext})`
    const read = `select digest, octet_length(ciphertext) as size, visibility from public.${table}`

    await as(db, owner, (q) => q(insert, [owner.id, digest]))
    await as(db, owner, (q) => q(insert + ' on conflict (owner_id, digest) do nothing', [owner.id, digest]))
    await assert.rejects(as(db, other, (q) => q(insert, [owner.id, randomUUID()])), /row-level security/i)
    await assert.rejects(as(db, null, (q) => q(read)), /permission denied/i)
    assert.deepEqual(await as(db, other, (q) => q(read)), [])
    await as(db, other, (q) => q(`delete from public.${table} where digest = $1`, [digest]))
    assert.deepEqual(await as(db, owner, (q) => q(read)), [{ digest, size: 425, visibility: 'private' }])
    await assert.rejects(as(db, owner, (q) => q(`update public.${table} set ciphertext = ${ciphertext}`)), /permission denied/i)
    await as(db, owner, (q) => q(`delete from public.${table} where digest = $1`, [digest]))
    assert.deepEqual(await as(db, owner, (q) => q(read)), [])
  })

  test(`${table} enforces the ${cap}-row cap on bulk inserts and frees space after deletion`, async () => {
    const owner = await newUser(db)
    const insert = `insert into public.${table} (digest, ciphertext)
      select gen_random_uuid(), ${ciphertext} from generate_series(1, $1::integer)`
    const count = async () => (await as(db, owner, (q) => q(`select count(*)::int as count from public.${table}`)))[0].count
    await assert.rejects(as(db, owner, (q) => q(insert, [cap + 1])), /check constraint/i)
    assert.equal(await count(), 0)
    await as(db, owner, (q) => q(insert, [cap]))
    await assert.rejects(as(db, owner, (q) => q(insert, [1])), /check constraint/i)
    assert.equal(await count(), cap)

    await as(db, owner, (q) => q(`insert into public.${table} (digest, ciphertext)
      select digest, ciphertext from public.${table} limit 1 on conflict (owner_id, digest) do nothing`))
    await as(db, owner, (q) => q(`delete from public.${table} where id = (select id from public.${table} limit 1)`))
    await as(db, owner, (q) => q(insert, [1]))
    assert.equal(await count(), cap)
    await db.query('delete from auth.users where id = $1', [owner.id])
    assert.deepEqual((await db.query('select owner_id from private.social_bluesky_counts where owner_id = $1', [owner.id])).rows, [])
  })
}
