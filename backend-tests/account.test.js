// Device rows, which the app writes right after sign-in, and the rules on accounts themselves.
import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { newDatabase, newUser, as, signIn } from './harness.js'

let db, n = 0
before(async () => { db = await newDatabase() })

const pair = async () => {
  n += 1
  return [await newUser(db, `device1_${n}`), await newUser(db, `device2_${n}`)]
}
const key = (byte) => Buffer.alloc(32, byte, 'hex')
const addDevice = (user, owner, pub) => as(db, user, (q) => q(
  `insert into public.devices (owner_id, name, platform, device_pub) values ($1, 'iPhone', 'ios', $2)`, [owner, pub]))
const devices = (user) => as(db, user, (q) => q('select id from public.devices'))

describe('devices', () => {
  const bind = (user, pub, matrix) => as(db, user, q => q(
    "select public.bind_native_device($1, $2, 'iPhone', 'ios', $3)", [user.id, pub, matrix]))
  const revoke = (user, row, finish = false) => as(db, user, q => q(
    'select public.revoke_native_device($1, $2, $3)', [row.id, row.native_binding, finish]))
  const linked = user => as(db, user, q => q('select id, native_binding, native_matrix from public.devices'))
  const alive = async user => (await db.query('select 1 from auth.sessions where id = $1', [user.session])).rows.length === 1

  test('only the confirmed phone loses its sessions and a Matrix retry keeps its registration', async () => {
    const [here, stranger] = await pair()
    const away = await signIn(db, here)
    const again = await signIn(db, here)
    const third = await signIn(db, here)
    await bind(away, key('c1'), 'PHONE_A')
    const [stale] = await linked(here)
    await bind(again, key('c1'), null)
    const [row] = await linked(here)
    assert.equal(row.native_matrix, 'PHONE_A')
    assert.notEqual(row.native_binding, stale.native_binding)
    await assert.rejects(revoke(here, stale))
    await assert.rejects(revoke(away, row))
    await assert.rejects(revoke(stranger, row))
    await assert.rejects(revoke(null, row))
    await assert.rejects(revoke(here, row, true))
    await assert.rejects(as(db, here, q => q("update public.devices set native_sessions = '{}'")))
    assert.ok(await alive(away))
    await revoke(here, row)
    assert.equal(await alive(away), false)
    assert.equal(await alive(again), false)
    assert.ok(await alive(here))
    assert.ok(await alive(third))
    assert.ok(await alive(stranger))
    assert.deepEqual(await linked(here), [row])
    await revoke(here, row)
    await revoke(here, row, true)
    assert.deepEqual(await linked(here), [])
  })

  test('a replacement sign-in survives a delayed sign-out confirmation', async () => {
    const [here] = await pair()
    const away = await signIn(db, here)
    await bind(away, key('d1'), 'OLD')
    const [row] = await linked(here)
    await revoke(here, row)
    const replacement = await signIn(db, here)
    await bind(replacement, key('d1'), 'NEW')
    await assert.rejects(revoke(here, row, true))
    await assert.rejects(revoke(here, row))
    assert.ok(await alive(replacement))
    assert.equal((await linked(here))[0].native_matrix, 'NEW')
  })

  test('a user can add and read their own device', async () => {
    const [user1] = await pair()
    await addDevice(user1, user1.id, key('a1'))
    assert.equal((await devices(user1)).length, 1)
  })

  test('user 2 cannot see user 1 devices', async () => {
    const [user1, user2] = await pair()
    await addDevice(user1, user1.id, key('a2'))
    assert.equal((await devices(user2)).length, 0)
  })

  test('nobody can add a device to someone else', async () => {
    const [user1, user2] = await pair()
    await assert.rejects(addDevice(user2, user1.id, key('a3')), /row-level security/)
  })

  test('signed-out callers cannot read devices', async () => {
    await assert.rejects(devices(null), /permission denied/)
  })

  test('a device key must be 32 bytes', async () => {
    const [user1] = await pair()
    await assert.rejects(addDevice(user1, user1.id, Buffer.from('a1', 'hex')), /device_pub/)
  })
})

describe('account deletion grace period on local data', () => {
  const request = user => as(db, user, async q =>
    (await q('select public.request_account_deletion($1) as status', [user.email.split('@')[0]]))[0].status)
  const cancel = user => as(db, user, async q =>
    (await q('select public.cancel_account_deletion() as cancelled'))[0].cancelled)
  const due = user => db.query("update private.account_deletions set scheduled_for = now() - interval '1 second' where owner_id = $1", [user.id])

  test('repeat requests preserve the deadline and only the owner can cancel before it', async () => {
    const [owner, stranger] = await pair()
    const first = await request(owner)
    assert.equal((await request(owner)).scheduledFor, first.scheduledFor)
    assert.equal(await cancel(stranger), false)
    await assert.rejects(db.query("select public.account_deletion_mark_step($1, 'mailbox')", [owner.id]))
    assert.equal(await cancel(owner), true)
    await due(owner)
    await assert.rejects(db.query('select public.account_deletion_purge_db($1)', [owner.id]))
    await request(owner)
    await due(owner)
    assert.equal(await cancel(owner), false)
    await assert.rejects(as(db, owner, q => q('select public.account_deletion_purge_db($1)', [owner.id])))
    await db.query("select public.account_deletion_mark_step($1, 'mailbox')", [owner.id])
    assert.deepEqual((await request(owner)).completedSteps, ['mailbox'])
  })

  test('group pages block both initial scheduling and a later purge', async () => {
    const [owner] = await pair()
    const page = () => db.query("insert into public.group_pages(owner_id, name, binding) values ($1, 'Trail Crew', repeat('a', 64))", [owner.id])
    await page()
    await assert.rejects(request(owner))
    await db.query('delete from public.group_pages where owner_id = $1', [owner.id])
    await request(owner)
    await due(owner)
    await page()
    await assert.rejects(db.query('select public.account_deletion_purge_db($1)', [owner.id]))
  })
})

describe('usernames', () => {
  const addAccount = (email) => db.query('insert into auth.users (id, email) values ($1, $2)', [randomUUID(), email])

  test('an account is a valid username at the reserved address', async () => {
    await addAccount('real_name_1@totality.invalid')
  })

  for (const address of ['owner@gmail.com', 'Owner@totality.invalid', 'ab@totality.invalid', 'a.b.c@totality.invalid',
    'owner@totality.invalid.evil.example', 'x@y\n@totality.invalid']) {
    test(`auth cannot create ${JSON.stringify(address)}`, async () => {
      await assert.rejects(addAccount(address), /username/)
    })
  }

  test('an account with no address is refused', async () => {
    await assert.rejects(addAccount(null), /username/)
  })

  test('a username cannot change, so a freed name cannot be reused', async () => {
    const user = await newUser(db, null)
    await assert.rejects(db.query(`update auth.users set email = 'other_name@totality.invalid' where id = $1`, [user.id]), /username/)
    await assert.rejects(db.query(`update auth.users set email = 'owner@gmail.com' where id = $1`, [user.id]), /username/)
  })

  test('other account updates still work', async () => {
    const user = await newUser(db, null)
    await db.query('update auth.users set email = email where id = $1', [user.id])
  })

  test('a handle must be the account username', async () => {
    const user = await newUser(db, null, 'my_own_name')
    await assert.rejects(as(db, user, (q) => q(`select public.claim_handle('someone_else')`)), /username/)
    await as(db, user, (q) => q(`select public.claim_handle('my_own_name')`))
  })

  test('the rule cannot be called or dropped by clients', async () => {
    const user = await newUser(db, null)
    await assert.rejects(as(db, user, (q) => q('select private.enforce_username_address()')), /permission denied|trigger/)
    await assert.rejects(as(db, user, (q) => q('drop trigger enforce_username_address on auth.users')), /permission denied|must be owner/)
  })
})

describe('profiles', () => {
  const edit = (user, set, values) => as(db, user, (q) => q(
    `update public.profiles set ${set} where id = $1 returning id`, [user.id, ...values]))
  const upload = (user, name, bucket = 'avatars') => as(db, user, (q) => q(
    'insert into storage.objects (bucket_id, name) values ($1, $2)', [bucket, name]))
  const remove = (user, name) => as(db, user, (q) => q(
    `delete from storage.objects where bucket_id = 'avatars' and name = $1 returning id`, [name]))

  test('a configured server gives a new profile its Matrix address', async () => {
    const user = await newUser(db, 'addressed_user')
    const [row] = await as(db, user, (q) => q('select mxid from public.profiles where id = $1', [user.id]))
    assert.equal(row.mxid, '@addressed_user:totality.test')
  })

  test('you can edit your own profile and others can read it', async () => {
    const [user1, user2] = await pair()
    await edit(user1, 'display_name = $2, bio = $3', ['McKay Clemens', 'Building Totality.'])
    const rows = await as(db, user2, (q) => q('select display_name, bio from public.profiles where id = $1', [user1.id]))
    assert.deepEqual(rows, [{ display_name: 'McKay Clemens', bio: 'Building Totality.' }])
  })

  test('nobody can edit someone else', async () => {
    const [user1, user2] = await pair()
    const rows = await as(db, user2, (q) => q(`update public.profiles set bio = 'hijacked' where id = $1 returning id`, [user1.id]))
    assert.equal(rows.length, 0)
  })

  test('a handle or Matrix address cannot be edited directly', async () => {
    const [user1] = await pair()
    await assert.rejects(edit(user1, `handle = 'stolen_name'`, []), /permission denied/)
    await assert.rejects(edit(user1, `mxid = '@stolen:x'`, []), /permission denied/)
  })

  test('names stop at 50 characters and bios at 160', async () => {
    const [user1] = await pair()
    await edit(user1, 'display_name = $2, bio = $3', ['n'.repeat(50), 'b'.repeat(160)])
    await assert.rejects(edit(user1, 'display_name = $2', ['n'.repeat(51)]), /display_name/)
    await assert.rejects(edit(user1, 'bio = $2', ['b'.repeat(161)]), /bio/)
  })

  test('your photo must come from your own folder', async () => {
    const [user1, user2] = await pair()
    await edit(user1, 'avatar_key = $2', [`${user1.id}/${randomUUID()}.jpg`])
    await assert.rejects(edit(user1, 'avatar_key = $2', [`${user2.id}/${randomUUID()}.jpg`]), /avatar/)
    await assert.rejects(edit(user1, 'avatar_key = $2', ['https://evil.example/tracker.jpg']), /avatar/)
    await assert.rejects(edit(user1, 'avatar_key = $2', [`${user1.id}/../${user2.id}/${randomUUID()}.jpg`]), /avatar/)
    await assert.rejects(edit(user1, 'avatar_key = $2', [`${user1.id}/photo.svg`]), /avatar/)
  })

  test('photos are public, JPEG only, and capped in size', async () => {
    const { rows } = await db.query(`select public, file_size_limit, allowed_mime_types from storage.buckets where id = 'avatars'`)
    assert.deepEqual(rows.map((r) => ({ ...r, file_size_limit: Number(r.file_size_limit) })),
      [{ public: true, file_size_limit: 1048576, allowed_mime_types: ['image/jpeg'] }])
  })

  test('you can upload and remove photos in your own folder only', async () => {
    const [user1, user2] = await pair()
    const name = `${user1.id}/${randomUUID()}.jpg`
    await upload(user1, name)
    await assert.rejects(upload(user2, `${user1.id}/${randomUUID()}.jpg`), /row-level security/)
    assert.equal((await remove(user2, name)).length, 0)
    assert.equal((await remove(user1, name)).length, 1)
  })

  test('signed-out callers cannot upload a photo', async () => {
    const [user1] = await pair()
    await assert.rejects(upload(null, `${user1.id}/${randomUUID()}.jpg`), /row-level security|permission denied/)
  })

  test('the avatar rules leave private content alone', async () => {
    const [user1, user2] = await pair()
    await assert.rejects(upload(user2, `${user1.id}/${randomUUID()}`, 'content'), /row-level security/)
  })
})

describe('key backups', () => {
  const id = (byte) => byte.repeat(32)
  const locked = { keyID: 'x', check: {}, secret: {} }
  const store = (user, owner, keyId = id('a')) => as(db, user, (q) => q(
    'insert into public.key_backups (owner_id, key_id, backup) values ($1, $2, $3)', [owner, keyId, locked]))
  const read = (user) => as(db, user, (q) => q('select owner_id from public.key_backups'))

  test('you can store and read your own', async () => {
    const [user1] = await pair()
    await store(user1, user1.id)
    assert.equal((await read(user1)).length, 1)
  })

  test('user 2 cannot read user 1 backup', async () => {
    const [user1, user2] = await pair()
    await store(user1, user1.id)
    assert.equal((await read(user2)).length, 0)
  })

  test('nobody can store a backup for someone else', async () => {
    const [user1, user2] = await pair()
    await assert.rejects(store(user2, user1.id), /row-level security/)
  })

  test('the first device to set up wins, and a second copy is refused', async () => {
    const [user1] = await pair()
    await store(user1, user1.id, id('a'))
    await assert.rejects(store(user1, user1.id, id('b')), /duplicate key/)
  })

  test('a stolen session cannot replace or erase a backup', async () => {
    const [user1] = await pair()
    await store(user1, user1.id)
    await assert.rejects(as(db, user1, (q) => q(`update public.key_backups set key_id = $1`, [id('c')])), /permission denied/)
    await assert.rejects(as(db, user1, (q) => q('delete from public.key_backups')), /permission denied/)
  })

  test('signed-out callers cannot read backups', async () => {
    await assert.rejects(read(null), /permission denied/)
  })

  test('a backup can never be made public', async () => {
    const [user1] = await pair()
    await assert.rejects(db.query(
      `insert into public.key_backups (owner_id, visibility, key_id, backup) values ($1, 'public', $2, '{}')`, [user1.id, id('d')]), /check constraint/)
  })
})

describe('retired handles', () => {
  const addAccount = (name) => db.query('insert into auth.users (id, email) values ($1, $2)', [randomUUID(), `${name}@totality.invalid`])

  test('a deleted name can never be registered again', async () => {
    const user = await newUser(db, 'leaving_user')
    await db.query('delete from auth.users where id = $1', [user.id])
    await assert.rejects(addAccount('leaving_user'), /retired/)
  })

  test('a name that never had a profile stays free', async () => {
    const user = await newUser(db, null, 'never_claimed')
    await db.query('delete from auth.users where id = $1', [user.id])
    await addAccount('never_claimed')
  })

  test('other names are unaffected', async () => {
    const user = await newUser(db, 'other_leaver')
    await db.query('delete from auth.users where id = $1', [user.id])
    await addAccount('still_free_name')
  })

  test('clients cannot read or empty the list', async () => {
    const [user1] = await pair()
    await assert.rejects(as(db, user1, (q) => q('select * from public.retired_handles')), /permission denied/)
    await assert.rejects(as(db, user1, (q) => q('delete from public.retired_handles')), /permission denied/)
    await assert.rejects(as(db, null, (q) => q('select * from public.retired_handles')), /permission denied/)
  })

  for (const name of ['abuse', 'admin', 'administrator', 'hostmaster', 'postmaster', 'webmaster', 'mckayclemens']) {
    test(`nobody can sign up as ${name}, because it would be a mail address`, async () => {
      await assert.rejects(addAccount(name), /retired/)
    })
  }

  test('a name close to a reserved one is still free', async () => {
    await addAccount('admin_fan')
  })
})

describe('sign-in home layouts', () => {
  test('owners save and load their own layout per device kind, newer timestamp wins', async () => {
    const [user1, user2] = await pair()
    const first = { tiles: [{ module: 'tasks', size: 'large' }], updatedAt: '2026-11-27T10:00:00Z' }
    await as(db, user1, (q) => q(
      `select public.save_home_layout('iphone', $1::jsonb, $2::timestamptz)`, [JSON.stringify(first), first.updatedAt]
    ))
    const older = { tiles: [{ module: 'reader', size: 'small' }], updatedAt: '2026-11-27T09:00:00Z' }
    await as(db, user1, (q) => q(
      `select public.save_home_layout('iphone', $1::jsonb, $2::timestamptz)`, [JSON.stringify(older), older.updatedAt]
    ))
    const ownRows = await as(db, user1, (q) => q(
      `select device_kind, layout_json from public.account_home_layouts`
    ))
    assert.equal(ownRows.length, 1)
    assert.equal(ownRows[0].device_kind, 'iphone')
    assert.deepEqual(ownRows[0].layout_json.tiles, [{ module: 'tasks', size: 'large' }])

    // Another user cannot see user1's layout or overwrite it, and anon is refused.
    assert.equal((await as(db, user2, (q) => q(`select id from public.account_home_layouts`))).length, 0)
    await assert.rejects(as(db, user2, (q) => q(
      `insert into public.account_home_layouts (owner_id, device_kind, layout_json) values ($1, 'iphone', '{}'::jsonb)`, [user1.id]
    )), /row-level security/)
    await assert.rejects(as(db, null, (q) => q(`select public.save_home_layout('iphone', '{}'::jsonb, now())`)), /permission denied/)
  })
})

test('a legacy owner DELETE ends only the sessions bound to that device', async () => {
  const [owner, other] = await pair()
  const away = await signIn(db, owner)
  await as(db, away, q => q("select public.bind_native_device($1,$2,'Phone','ios')", [owner.id,key('ce')]))
  await as(db, owner, q => q('delete from public.devices where owner_id=$1', [owner.id]))
  for (const u of [owner, other, away]) {
    assert.equal((await db.query('select id from auth.sessions where id=$1',[u.session])).rows.length, u === away ? 0 : 1)
  }
})
