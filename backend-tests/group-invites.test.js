import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes, randomUUID } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { newDatabase, newUser, as } from './harness.js'

const check = readFileSync(new URL('../scripts/check-schema-invariants.sql', import.meta.url), 'utf8')

let db, n = 0
before(async () => { db = await newDatabase() })

const makeGroupUsers = async () => {
  n += 1
  const creator = await newUser(db, `grp_own_${n}`)
  const admin2 = await newUser(db, `grp_adm_${n}`)
  const applicant1 = await newUser(db, `grp_app1_${n}`)
  const applicant2 = await newUser(db, `grp_app2_${n}`)
  for (const u of [creator, admin2, applicant1, applicant2]) {
    u.devicePub = randomBytes(32)
    await as(db, u, (q) => q(
      `insert into public.devices (owner_id, name, platform, device_pub) values ($1, 'iPhone', 'ios', $2)`,
      [u.id, u.devicePub],
    ))
  }
  return { creator, admin2, applicant1, applicant2 }
}

const asService = async (sql, params = []) => {
  await db.exec('set role service_role')
  try {
    return (await db.query(sql, params)).rows
  } finally {
    await db.exec('reset role')
  }
}

const createLink = async (creator, overrides = {}) => {
  const linkId = overrides.linkId ?? randomUUID()
  const digest = overrides.digest ?? randomBytes(32)
  const roomId = overrides.roomId ?? `!grp${++n}:totality.test`
  const expiresAt = overrides.expiresAt ?? new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString()
  const rows = await asService(
    `select * from public.group_invite_create(
      $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16
    )`,
    [
      linkId,
      creator.id,
      overrides.digestVersion ?? 1,
      digest,
      roomId,
      overrides.creatorMxid ?? `@${creator.handle}:totality.test`,
      overrides.role ?? 'member',
      overrides.maxUses ?? 1,
      expiresAt,
      overrides.authorityGeneration ?? 1,
      overrides.redemptionPub ?? randomBytes(32),
      overrides.creatorDevicePub ?? creator.devicePub,
      overrides.sealedPreview ?? randomBytes(32),
      overrides.previewNonce ?? randomBytes(12),
      overrides.creatorSignature ?? randomBytes(64),
      1,
    ],
  )
  return { link: rows[0], digest, roomId }
}

const redeemLink = async (applicant, digest, overrides = {}) => {
  const rows = await asService(
    `select * from public.group_invite_redeem(
      $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11
    )`,
    [
      applicant.id,
      overrides.digestVersion ?? 1,
      digest,
      overrides.requestId ?? randomUUID(),
      overrides.devicePub ?? applicant.devicePub,
      overrides.authHash ?? randomBytes(32),
      overrides.challenge ?? `challenge-${randomUUID()}`,
      overrides.proofDeadline ?? new Date(Date.now() + 120_000).toISOString(),
      overrides.redemptionProof ?? randomBytes(64),
      overrides.deviceProof ?? randomBytes(64),
      overrides.receipt ?? `receipt-${randomUUID()}`,
    ],
  )
  return rows[0]
}

describe('schema, roles, grants, and RLS', () => {
  test('public schema invariants still pass with zero findings', async () => {
    assert.deepEqual((await db.query(check)).rows, [])
  })

  test('private tables exist with owner_id, private-only visibility, timestamps, RLS, and role-scoped policies', async () => {
    const tables = (await db.query(`
      select c.relname, c.relrowsecurity, pg_get_userbyid(c.relowner) as owner
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'private' and c.relname in ('group_invite_links', 'group_join_requests')
      order by c.relname
    `)).rows
    assert.equal(tables.length, 2)
    for (const t of tables) {
      assert.equal(t.relrowsecurity, true, `${t.relname} must have RLS enabled`)
      assert.notEqual(t.owner, 'group_invite_routine', `${t.relname} owner must be distinct from routine owner`)
    }

    const roleRows = (await db.query(`
      select rolcanlogin, rolbypassrls from pg_roles where rolname = 'group_invite_routine'
    `)).rows
    assert.deepEqual(roleRows, [{ rolcanlogin: false, rolbypassrls: false }])

    const policies = (await db.query(`
      select c.relname, p.polname, p.polcmd, array_agg(r.rolname order by r.rolname) as roles
      from pg_policy p
      join pg_class c on c.oid = p.polrelid
      join pg_namespace n on n.oid = c.relnamespace
      join pg_roles r on r.oid = any(p.polroles)
      where n.nspname = 'private' and c.relname in ('group_invite_links', 'group_join_requests')
      group by c.relname, p.polname, p.polcmd
      order by c.relname, p.polname
    `)).rows
    assert.ok(policies.some((p) => p.relname === 'group_invite_links' && p.polcmd === 'r' && p.roles.includes('group_invite_routine')))
    assert.ok(policies.some((p) => p.relname === 'group_invite_links' && p.polcmd === 'a' && p.roles.includes('group_invite_routine')))
    assert.ok(policies.some((p) => p.relname === 'group_invite_links' && p.polcmd === 'w' && p.roles.includes('group_invite_routine')))
    assert.ok(policies.some((p) => p.relname === 'group_invite_links' && p.polcmd === 'd' && p.roles.includes('group_invite_routine')))
    assert.ok(policies.some((p) => p.relname === 'group_join_requests' && p.polcmd === 'a' && p.roles.includes('group_invite_routine')))
    assert.ok(policies.some((p) => p.relname === 'group_join_requests' && p.polcmd === 'w' && p.roles.includes('group_invite_routine')))
  })

  test('direct table access and RPC execution are denied to anon, authenticated, and direct service_role table queries', async () => {
    const { creator } = await makeGroupUsers()

    for (const role of ['public', 'anon', 'authenticated', 'service_role']) {
      for (const tbl of ['private.group_invite_links', 'private.group_join_requests']) {
        for (const priv of ['SELECT', 'INSERT', 'UPDATE', 'DELETE']) {
          const { rows } = await db.query(
            `select has_table_privilege($1, $2, $3) as allowed`,
            [role, tbl, priv],
          )
          assert.equal(rows[0].allowed, false, `${role} must not have ${priv} on ${tbl}`)
        }
      }
    }

    // service_role cannot select directly from private tables.
    await assert.rejects(asService('select * from private.group_invite_links'), /permission denied/)
    await assert.rejects(asService('select * from private.group_join_requests'), /permission denied/)

    // anon and authenticated cannot query private tables or execute any group_invite_* RPC.
    for (const u of [null, creator]) {
      await assert.rejects(as(db, u, (q) => q('select * from private.group_invite_links')), /permission denied/)
      await assert.rejects(as(db, u, (q) => q('select * from private.group_join_requests')), /permission denied/)
      await assert.rejects(as(db, u, (q) => q('select * from public.group_invite_status($1)', [creator.id])), /permission denied/)
      await assert.rejects(as(db, u, (q) => q('select * from public.group_invite_cleanup()')), /permission denied/)
    }

    const rpcs = (await db.query(`
      select p.proname,
             has_function_privilege('anon', p.oid, 'EXECUTE') as anon_exec,
             has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth_exec,
             has_function_privilege('service_role', p.oid, 'EXECUTE') as svc_exec,
             pg_get_userbyid(p.proowner) as owner
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and p.proname like 'group_invite_%'
      order by p.proname
    `)).rows
    assert.equal(rpcs.length, 10)
    for (const fn of rpcs) {
      assert.equal(fn.anon_exec, false, `${fn.proname} closed to anon`)
      assert.equal(fn.auth_exec, false, `${fn.proname} closed to authenticated`)
      assert.equal(fn.svc_exec, true, `${fn.proname} granted to service_role`)
      assert.equal(fn.owner, 'group_invite_routine', `${fn.proname} owned by routine role`)
    }
  })
})

describe('invite link lifecycle, idempotency, last-use contention, fencing, and cleanup', () => {
  test('create enforces registered device key, role, max_uses, and expiry', async () => {
    const { creator } = await makeGroupUsers()
    await assert.rejects(createLink(creator, { creatorDevicePub: randomBytes(32) }), /unregistered_device_key/)
    await assert.rejects(createLink(creator, { role: 'guest' }), /invalid_role/)
    await assert.rejects(createLink(creator, { maxUses: 2 }), /invalid_max_uses/)
    await assert.rejects(createLink(creator, { expiresAt: new Date(Date.now() + 31 * 86400_000).toISOString() }), /invalid_expiry/)
    const { link } = await createLink(creator, { maxUses: 5 })
    assert.equal(link.uses_count, 0)
    assert.equal(link.max_uses, 5)
  })

  test('idempotent redeem returns the same request and receipt without spending a second use, and last use blocks others', async () => {
    const { creator, applicant1, applicant2 } = await makeGroupUsers()
    const { link, digest } = await createLink(creator, { maxUses: 1 })

    // Creator cannot redeem own link.
    await assert.rejects(redeemLink(creator, digest), /link_unusable/)

    // First applicant takes the sole use.
    const first = await redeemLink(applicant1, digest, { receipt: 'receipt-first-applicant-0001' })
    assert.equal(first.is_retry, false)
    assert.equal(first.uses_count, 1)
    assert.equal(first.max_uses, 1)

    // Retry by the same applicant succeeds idempotently with the same request ID and receipt.
    const retry = await redeemLink(applicant1, digest, {
      requestId: randomUUID(),
      receipt: 'receipt-should-not-replace',
    })
    assert.equal(retry.is_retry, true)
    assert.equal(retry.request_id, first.request_id)
    assert.equal(retry.receipt, 'receipt-first-applicant-0001')
    assert.equal(retry.uses_count, 1)

    // A second applicant cannot take a use and lookup hides the exhausted link from them.
    await assert.rejects(redeemLink(applicant2, digest), /link_unusable/)
    const lookupOther = await asService(
      'select * from public.group_invite_lookup($1, $2, $3)',
      [applicant2.id, 1, digest],
    )
    assert.deepEqual(lookupOther, [])

    // The existing applicant can still inspect lookup/status.
    const lookupSame = await asService(
      'select * from public.group_invite_lookup($1, $2, $3)',
      [applicant1.id, 1, digest],
    )
    assert.equal(lookupSame.length, 1)
    assert.equal(lookupSame[0].my_request_id, first.request_id)

    const [{ uses_count }] = (await db.query(
      'select uses_count from private.group_invite_links where id = $1',
      [link.id],
    )).rows
    assert.equal(uses_count, 1)
  })

  test('revoke requires creator or authorized admin, cancels pending work, and never refunds uses', async () => {
    const { creator, admin2, applicant1, applicant2 } = await makeGroupUsers()
    const { link, digest } = await createLink(creator, { maxUses: 5 })
    await redeemLink(applicant1, digest)

    await assert.rejects(
      asService('select * from public.group_invite_revoke($1, $2, $3)', [admin2.id, link.id, false]),
      /not_authorized/,
    )

    const [revoked] = await asService(
      'select * from public.group_invite_revoke($1, $2, $3)',
      [admin2.id, link.id, true],
    )
    assert.equal(revoked.cancelled_requests, 1)

    await assert.rejects(redeemLink(applicant2, digest), /link_unusable/)
    assert.deepEqual(
      await asService('select * from public.group_invite_lookup($1, $2, $3)', [applicant2.id, 1, digest]),
      [],
    )

    const [{ uses_count }] = (await db.query(
      'select uses_count from private.group_invite_links where id = $1',
      [link.id],
    )).rows
    assert.equal(uses_count, 1)
  })

  test('a link can be for a newer room, whose address names no server, but not for anything else', async () => {
    const { creator } = await makeGroupUsers()
    const roomId = '!' + 'Ab3_-'.repeat(8) + 'xyz'
    const { link } = await createLink(creator, { roomId })
    assert.equal(link.group_room_id, roomId)
    for (const bad of ['!short', '!two words:totality.test', 'Ab3_-:totality.test', roomId + 'x']) {
      await assert.rejects(createLink(creator, { roomId: bad }), /group_room_id_check|invalid/, bad)
    }
  })

  test('admin claim uses lease and monotonic generation fencing, and applicants see only their own status', async () => {
    const { creator, admin2, applicant1, applicant2 } = await makeGroupUsers()
    const { link, digest, roomId } = await createLink(creator, { maxUses: 5 })
    const req1 = await redeemLink(applicant1, digest)
    const req2 = await redeemLink(applicant2, digest)

    // Status is strictly scoped to each applicant.
    const status1 = await asService('select * from public.group_invite_status($1, $2)', [applicant1.id, req1.request_id])
    const crossStatus = await asService('select * from public.group_invite_status($1, $2)', [applicant2.id, req1.request_id])
    assert.equal(status1.length, 1)
    assert.deepEqual(crossStatus, [])

    // First admin claims pending work -> generation 1.
    const claimed1 = await asService('select * from public.group_invite_claim($1, $2, $3)', [creator.id, roomId, 60])
    assert.equal(claimed1.length, 2)
    assert.equal(Number(claimed1[0].lease_generation), 1)
    assert.equal(claimed1[0].group_room_id, roomId)
    assert.equal(claimed1[0].creator_id, creator.id)

    // Second admin cannot claim while lease is unexpired.
    const claimedEarly = await asService('select * from public.group_invite_claim($1, $2, $3)', [admin2.id, roomId, 60])
    assert.equal(claimedEarly.length, 0)

    // Simulate lease expiry on req1; admin2 reclaims req1 with generation 2.
    await db.query(
      `update private.group_join_requests set lease_deadline = clock_timestamp() - interval '1 second' where id = $1`,
      [req1.request_id],
    )
    const reclaimed = await asService('select * from public.group_invite_claim($1, $2, $3)', [admin2.id, roomId, 60])
    assert.equal(reclaimed.length, 1)
    assert.equal(reclaimed[0].request_id, req1.request_id)
    assert.equal(Number(reclaimed[0].lease_generation), 2)

    // Stale admin1 (generation 1) is fenced out from recording invite or completion.
    await assert.rejects(
      asService('select * from public.group_invite_complete($1, $2, $3, $4, $5, $6)', [
        creator.id, req1.request_id, 1, 'completed', '$ev1:totality.test', null,
      ]),
      /stale_lease/,
    )

    // Current holder admin2 (generation 2) records invited -> completed.
    const [invited] = await asService('select * from public.group_invite_complete($1, $2, $3, $4, $5, $6)', [
      admin2.id, req1.request_id, 2, 'invited', '$ev1:totality.test', 'tok_1',
    ])
    assert.equal(invited.status, 'invited')
    assert.equal(invited.group_invite_event_id, '$ev1:totality.test')

    const [completed] = await asService('select * from public.group_invite_complete($1, $2, $3, $4, $5, $6)', [
      admin2.id, req1.request_id, 2, 'completed', null, 'tok_2',
    ])
    assert.equal(completed.status, 'completed')
    assert.ok(completed.closed_at)

    // Terminal outcomes never change.
    await assert.rejects(
      asService('select * from public.group_invite_complete($1, $2, $3, $4, $5, $6)', [
        admin2.id, req1.request_id, 2, 'cancelled', null, null,
      ]),
      /terminal_outcome/,
    )

    // Cancelling req2 closes it without refunding uses_count.
    const [cancelled] = await asService('select * from public.group_invite_complete($1, $2, $3, $4, $5, $6)', [
      creator.id, req2.request_id, 1, 'cancelled', null, null,
    ])
    assert.equal(cancelled.status, 'cancelled')
    const [{ uses_count }] = (await db.query(
      'select uses_count from private.group_invite_links where id = $1',
      [link.id],
    )).rows
    assert.equal(uses_count, 2)
  })

  test('cleanup keeps closed requests for 7 days and deletes closed requests and inactive links afterward', async () => {
    const { creator, applicant1 } = await makeGroupUsers()
    const { link, digest } = await createLink(creator, { maxUses: 1 })
    const req = await redeemLink(applicant1, digest)
    await asService('select * from public.group_invite_revoke($1, $2, $3)', [creator.id, link.id, false])

    // Freshly closed (< 7 days) is retained.
    const [early] = await asService('select * from public.group_invite_cleanup()')
    assert.equal(early.deleted_requests, 0)
    assert.equal(early.deleted_links, 0)

    // Age closed_at past 7 days while link is still recently revoked -> request deleted, link kept.
    await db.exec('alter table private.group_join_requests disable trigger guard_group_join_requests_immutable')
    try {
      await db.query(
        `update private.group_join_requests set closed_at = clock_timestamp() - interval '8 days' where id = $1`,
        [req.request_id],
      )
    } finally {
      await db.exec('alter table private.group_join_requests enable trigger guard_group_join_requests_immutable')
    }
    const [mid] = await asService('select * from public.group_invite_cleanup()')
    assert.equal(mid.deleted_requests, 1)
    assert.equal(mid.deleted_links, 0)

    // Age revoked_at past 7 days with zero remaining requests -> link purged.
    await db.exec('alter table private.group_invite_links disable trigger guard_group_invite_links_immutable')
    try {
      await db.query(
        `update private.group_invite_links set revoked_at = clock_timestamp() - interval '8 days' where id = $1`,
        [link.id],
      )
    } finally {
      await db.exec('alter table private.group_invite_links enable trigger guard_group_invite_links_immutable')
    }
    const [late] = await asService('select * from public.group_invite_cleanup()')
    assert.equal(late.deleted_links, 1)
  })
})
