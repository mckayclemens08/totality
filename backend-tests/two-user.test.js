import { test, before, describe } from 'node:test'
import assert from 'node:assert/strict'
import { newDatabase, newUser, as, addObject, SERVER_NAME } from './harness.js'

let db, n = 0
before(async () => { db = await newDatabase() })

const trio = async () => {
  n += 1
  return [await newUser(db, `user1_${n}`), await newUser(db, `user2_${n}`), await newUser(db, `user3_${n}`)]
}
const canSee = async (user, objectId) =>
  (await as(db, user, (q) => q('select id from public.content_objects where id = $1', [objectId]))).length === 1
const canFetchBlob = async (user, name) =>
  (await as(db, user, (q) => q('select id from storage.objects where name = $1', [name]))).length === 1
const invite = (user, fields = {}) => as(db, user, async (q) =>
  (await q(`insert into public.invites (owner_id, email, expires_at)
            values ($1, $2, coalesce($3::timestamptz, now() + interval '14 days')) returning code`,
    [user.id, fields.email ?? null, fields.expires_at ?? null]))[0].code)
const redeem = (user, code) => as(db, user, (q) => q('select * from public.redeem_invite($1)', [code]))
const connect = async (a, b) => {
  await redeem(b, await invite(a))
  await as(db, a, (q) => q('update public.contacts set can_see_private_posts = true where peer_id = $1', [b.id]))
}
const share = (owner, object, grantee) => as(db, owner, (q) => q(
  `insert into public.content_shares (owner_id, object_id, grantee_id, wrapped_key) values ($1, $2, $3, '\\x00')`,
  [owner.id, object.id, grantee.id]))

describe('brief §6 two-user test', () => {
  test('user 2 cannot select user 1 private rows', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    assert.equal(await canSee(u1, o.id), true)
    assert.equal(await canSee(u2, o.id), false)
  })

  test('user 2 cannot fetch user 1 storage object', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    assert.equal(await canFetchBlob(u1, o.storage_key), true)
    assert.equal(await canFetchBlob(u2, o.storage_key), false)
  })

  test('user 2 can redeem an invite and both become contacts', async () => {
    const [u1, u2] = await trio()
    await redeem(u2, await invite(u1))
    for (const [a, b] of [[u1, u2], [u2, u1]]) {
      const rows = await as(db, a, (q) => q('select peer_id, state, key_verified_at from public.contacts'))
      assert.deepEqual(rows, [{ peer_id: b.id, state: 'accepted', key_verified_at: null }])
    }
  })

  test('a shared object opens for user 2 and not for user 3', async () => {
    const [u1, u2, u3] = await trio()
    const o = await addObject(db, u1)
    await share(u1, o, u2)
    assert.equal(await canSee(u2, o.id), true)
    assert.equal(await canFetchBlob(u2, o.storage_key), true)
    assert.equal(await canSee(u3, o.id), false)
    assert.equal(await canFetchBlob(u3, o.storage_key), false)
  })

  test('a shared object gives user 2 no write access', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    await share(u1, o, u2)
    const changed = await as(db, u2, (q) => q(
      `update public.content_objects set visibility = 'contacts' where id = $1 returning id`, [o.id]))
    assert.equal(changed.length, 0)
  })

  test('contacts content needs the owner to allow it', async () => {
    const [u1, u2] = await trio()
    await redeem(u2, await invite(u1))
    const o = await addObject(db, u1, { visibility: 'contacts' })
    assert.equal(await canSee(u2, o.id), false)
    await as(db, u1, (q) => q('update public.contacts set can_see_private_posts = true where peer_id = $1', [u2.id]))
    assert.equal(await canSee(u2, o.id), true)
  })

  test('a blocked contact loses access to existing and new content', async () => {
    const [u1, u2] = await trio()
    await connect(u1, u2)
    const before = await addObject(db, u1, { visibility: 'contacts' })
    const shared = await addObject(db, u1)
    await share(u1, shared, u2)
    assert.equal(await canSee(u2, before.id), true)
    await as(db, u1, (q) => q('select public.block_contact($1)', [u2.id]))
    const after = await addObject(db, u1, { visibility: 'contacts' })
    for (const o of [before, shared, after]) assert.equal(await canSee(u2, o.id), false)
    assert.equal(await canFetchBlob(u2, shared.storage_key), false)
  })

  test('deleting a share removes access', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    await share(u1, o, u2)
    await as(db, u1, (q) => q('delete from public.content_shares where object_id = $1', [o.id]))
    assert.equal(await canSee(u2, o.id), false)
  })

  test('export holds all of user 1 and none of user 2', async () => {
    const [u1, u2] = await trio()
    const mine = await addObject(db, u1)
    const theirs = await addObject(db, u2)
    await share(u2, theirs, u1)
    const [{ export_my_data: data }] = await as(db, u1, (q) => q('select public.export_my_data()'))
    assert.equal(data.profile.id, u1.id)
    assert.deepEqual(data.content.map((o) => o.id), [mine.id])
  })

  test('deleting an account removes its rows and its shares', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    await share(u1, o, u2)
    await db.query('delete from auth.users where id = $1', [u1.id])
    assert.equal((await db.query('select 1 from public.content_objects where owner_id = $1', [u1.id])).rows.length, 0)
    assert.equal((await db.query('select 1 from public.profiles where id = $1', [u1.id])).rows.length, 0)
    assert.equal((await db.query('select 1 from public.content_shares where object_id = $1', [o.id])).rows.length, 0)
  })
})

describe('invites', () => {
  test('an invite works once', async () => {
    const [u1, u2, u3] = await trio()
    const code = await invite(u1)
    await redeem(u2, code)
    await assert.rejects(redeem(u3, code), /invite is not valid/)
  })
  test('an expired invite is refused', async () => {
    const [u1, u2] = await trio()
    await assert.rejects(redeem(u2, await invite(u1, { expires_at: '2020-01-01' })), /invite is not valid/)
  })
  test('a pre-addressed invite only works for that email', async () => {
    const [u1, u2, u3] = await trio()
    const code = await invite(u1, { email: u2.email.toUpperCase() })
    await assert.rejects(redeem(u3, code), /invite is not valid/)
    await redeem(u2, code)
  })
  test('you cannot redeem your own invite', async () => {
    const [u1] = await trio()
    await assert.rejects(redeem(u1, await invite(u1)), /your own invite/)
  })
  test('nobody can read another user\'s invite codes', async () => {
    const [u1, u2] = await trio()
    await invite(u1)
    assert.equal((await as(db, u2, (q) => q('select * from public.invites where owner_id = $1', [u1.id]))).length, 0)
  })
  test('an invite cannot undo a block', async () => {
    const [u1, u2] = await trio()
    await as(db, u1, (q) => q('select public.block_contact($1)', [u2.id]))
    await redeem(u2, await invite(u1))
    const rows = await as(db, u1, (q) => q('select state from public.contacts where peer_id = $1', [u2.id]))
    assert.deepEqual(rows, [{ state: 'blocked' }])
  })
})

describe('contact requests', () => {
  test('a request needs accepting', async () => {
    const [u1, u2] = await trio()
    await as(db, u1, (q) => q('select public.request_contact($1)', [u2.id]))
    assert.deepEqual(await as(db, u2, (q) => q('select state from public.contacts')), [{ state: 'pending_in' }])
    await as(db, u2, (q) => q('select public.accept_contact($1)', [u1.id]))
    assert.deepEqual(await as(db, u1, (q) => q('select state from public.contacts')), [{ state: 'accepted' }])
  })
  test('the sender cannot accept their own request', async () => {
    const [u1, u2] = await trio()
    await as(db, u1, (q) => q('select public.request_contact($1)', [u2.id]))
    await assert.rejects(as(db, u1, (q) => q('select public.accept_contact($1)', [u2.id])), /no pending request/)
  })
  test('a blocked sender reaches nobody and is not told', async () => {
    const [u1, u2] = await trio()
    await as(db, u1, (q) => q('select public.block_contact($1)', [u2.id]))
    const [row] = await as(db, u2, (q) => q('select state from public.request_contact($1)', [u1.id]))
    assert.equal(row.state, 'pending_out')
    assert.deepEqual(await as(db, u1, (q) => q('select state from public.contacts')), [{ state: 'blocked' }])
  })
  test('blocking someone stops their shares, old and new, without telling them', async () => {
    const [u1, u2] = await trio()
    const oldShare = await addObject(db, u2)
    await share(u2, oldShare, u1)
    await as(db, u1, (q) => q('select public.block_contact($1)', [u2.id]))
    const newShare = await addObject(db, u2)
    await share(u2, newShare, u1)
    for (const o of [oldShare, newShare]) {
      assert.equal(await canSee(u1, o.id), false)
      assert.equal(await canFetchBlob(u1, o.storage_key), false)
    }
    assert.deepEqual(await as(db, u1, (q) => q('select id from public.content_shares')), [])
    assert.equal((await as(db, u2, (q) => q('select id from public.content_shares'))).length, 1)
  })

  test('a blocked user cannot call a function that reveals the block', async () => {
    const names = (await db.query(`
      select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public' and has_function_privilege('authenticated', p.oid, 'EXECUTE')
      order by 1`)).rows.map((r) => r.proname)
    // The social_* functions hide a block both ways; social.test.js checks each against a block.
    // The message_* functions answer 'unknown' across a block; message-requests.test.js checks it.
    // The browser_* and *_browser(s) functions touch only the caller's own browsers, never anyone else's.
    // article_subscription and public_article answer only for authors the caller can see (social_can_see,
    // public accounts only); article_mail reads through social_posts' row-level security; social_unpublish_article
    // touches only the caller's own articles.
    // save_home_layout touches only the caller's own account_home_layouts row via owner_id = auth.uid().
    // social_set_blocked changes only the caller's own block and returns nothing in every case (social.test.js).
    // Article reads honor blocks or return only already-public content. Post submission is author-scoped.
    // submit_hike_time writes only the caller's own time; hike_board and flag_hike_time hide blocks both ways
    // and show contacts times only to approved followers (hike-boards.test.js).
    // public_page, public_form and public_form_submit serve only what was published to everyone, signed out too;
    // published_page_for_doc, public_form_for_form and unpublish_page_for_doc need a doc's or form's random ID,
    // which only its group's members know, and name no person but the publisher of a public page (publishing.test.js).
    // group_page_* change a page only for its owner, or for the one person its owner named; naming someone across a
    // block answers as if they weren't there; articles are listed as that reader could see them, except to people who
    // may take them down (group-articles.test.js).
    // group_listing_search shows nothing across a block (group-listings.test.js); group_listing_block and
    // group_listing_report answer the same either way; the other group_listing_* and group_page_articles_on act only
    // for the page's own people.
    // two_factor_reset_key and set_two_factor_reset_key touch only the caller's own row (two-factor.test.js).
    assert.deepEqual(names, ['accept_contact', 'article_mail', 'article_subscription', 'block_contact', 'browser_check_in', 'browser_forget',
                             'browser_set_matrix_device', 'claim_handle', 'export_my_data', 'flag_hike_time',
                             'group_listing_block', 'group_listing_page', 'group_listing_remove', 'group_listing_report',
                             'group_listing_search', 'group_listing_set', 'group_listing_status',
                             'group_page_accept', 'group_page_articles', 'group_page_articles_on', 'group_page_close', 'group_page_create', 'group_page_offer', 'group_page_people',
                             'group_page_rename', 'group_page_set_publisher', 'group_page_status', 'group_page_take_down',
                             'group_page_turn_off', 'hike_board',
                             'message_my_reach', 'message_reach', 'message_request_answer', 'message_request_send',
                             'message_requests_accepted', 'message_requests_incoming', 'message_set_reach', 'my_browsers', 'public_article', 'public_form',
                             'public_form_for_form', 'public_form_submit', 'public_page', 'published_page_for_doc',
                             'redeem_invite', 'remove_browser', 'request_contact', 'save_home_layout', 'set_profile_background', 'set_two_factor_reset_key', 'social_activity', 'social_approve_follower',
                             'social_comments_of', 'social_follow', 'social_follow_requests', 'social_following_feed',
                             'social_for_you', 'social_friends', 'social_mark_seen', 'social_my_settings',
                             'social_people', 'social_post', 'social_posts_by', 'social_profile',
                             'social_remove_follower', 'social_report', 'social_repost_stats',
                             'social_reposts_by', 'social_reposts_feed', 'social_saved', 'social_search_people',
                             'social_set_blocked', 'social_set_settings', 'social_stories', 'social_story_viewers', 'social_submit_post', 'social_top_tags',
                             'social_unfollow', 'social_unpublish_article', 'social_view_story', 'submit_hike_time',
                             'two_factor_reset_key', 'unpublish_page_for_doc'])
  })

  // Issue 118: Messages shows the other person's photo and name, read the way the app reads them.
  test('user 2 sees what user 1 made public on their profile, and nothing else', async () => {
    const [u1, u2] = await trio()
    const photo = `${u1.id}/6f1c2b3a-9d8e-4f70-a1b2-c3d4e5f60718.jpg`
    await as(db, u1, (q) => q(`update public.profiles set display_name = 'Ana Ruiz', bio = 'Climbs on Saturdays.',
                                avatar_key = $2 where id = $1`, [u1.id, photo]))
    const secret = await addObject(db, u1)
    const lookUp = (u) => as(db, u, (q) => q(
      'select id, handle, display_name, bio, avatar_key from public.profiles where handle = $1', [u1.handle]))

    const [row] = await lookUp(u2)
    assert.deepEqual(row, { id: u1.id, handle: u1.handle, display_name: 'Ana Ruiz', bio: 'Climbs on Saturdays.', avatar_key: photo })
    assert.equal(await canSee(u2, secret.id), false)
    // User 2 can't change it, or point it at a file of their own.
    await as(db, u2, (q) => q(`update public.profiles set display_name = 'Forged' where id = $1`, [u1.id]))
    assert.equal((await lookUp(u2))[0].display_name, 'Ana Ruiz')

    // Once user 1 makes it contacts-only, user 2, who isn't one, sees no profile at all.
    await as(db, u1, (q) => q(`update public.profiles set visibility = 'contacts' where id = $1`, [u1.id]))
    assert.equal((await lookUp(u2)).length, 0)
    await connect(u1, u2)
    assert.equal((await lookUp(u2)).length, 1)
    await as(db, u1, (q) => q(`update public.profiles set visibility = 'private' where id = $1`, [u1.id]))
    assert.equal((await lookUp(u2)).length, 0)

    // A removed photo comes back as no photo, and the app shows initials.
    await as(db, u1, (q) => q(`update public.profiles set visibility = 'public', avatar_key = null where id = $1`, [u1.id]))
    assert.equal((await lookUp(u2))[0].avatar_key, null)
  })

  // Issue 129: which modules someone took off Home is one sealed record of theirs.
  test('one user\'s home layout never reaches another', async () => {
    const [u1, u2] = await trio()
    const layout = await addObject(db, u1, { kind: 'home_layout', storage_key: null })
    await as(db, u1, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('sealed choices'), layout.id]))
    assert.equal(await canSee(u1, layout.id), true)
    assert.equal(await canSee(u2, layout.id), false)
    // User 2 can't overwrite it, delete it, or claim it.
    await as(db, u2, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('forged'), layout.id]))
    await as(db, u2, (q) => q('delete from public.content_objects where id = $1', [layout.id]))
    const [kept] = await as(db, u1, (q) => q('select meta_cipher from public.content_objects where id = $1', [layout.id]))
    assert.equal(Buffer.from(kept.meta_cipher).toString(), 'sealed choices')
    // Their own layout is theirs alone.
    const theirs = await addObject(db, u2, { kind: 'home_layout', storage_key: null })
    assert.equal(await canSee(u1, theirs.id), false)
  })

  // Issue 203: the places saved in Weather are one sealed record of theirs.
  test('one user\'s weather places never reach another', async () => {
    const [u1, u2] = await trio()
    const places = await addObject(db, u1, { kind: 'weather_places', storage_key: null })
    await as(db, u1, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('sealed places'), places.id]))
    assert.equal(await canSee(u1, places.id), true)
    assert.equal(await canSee(u2, places.id), false)
    // User 2 can't replace it or delete it.
    await as(db, u2, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('forged'), places.id]))
    await as(db, u2, (q) => q('delete from public.content_objects where id = $1', [places.id]))
    const [kept] = await as(db, u1, (q) => q('select meta_cipher from public.content_objects where id = $1', [places.id]))
    assert.equal(Buffer.from(kept.meta_cipher).toString(), 'sealed places')
  })

  // Issue 204: the Clock's cities, presets and stopwatch are one sealed record of theirs.
  test('one user\'s clock record never reaches another', async () => {
    const [u1, u2] = await trio()
    const clock = await addObject(db, u1, { kind: 'clock_items', storage_key: null })
    await as(db, u1, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('sealed clock'), clock.id]))
    assert.equal(await canSee(u1, clock.id), true)
    assert.equal(await canSee(u2, clock.id), false)
    await as(db, u2, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('forged'), clock.id]))
    await as(db, u2, (q) => q('delete from public.content_objects where id = $1', [clock.id]))
    const [kept] = await as(db, u1, (q) => q('select meta_cipher from public.content_objects where id = $1', [clock.id]))
    assert.equal(Buffer.from(kept.meta_cipher).toString(), 'sealed clock')
  })

  // Issue 205: each card in Contacts is a sealed object of its owner's.
  test('one user\'s contact cards never reach another', async () => {
    const [u1, u2] = await trio()
    const card = await addObject(db, u1, { kind: 'contact', storage_key: null })
    await as(db, u1, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('sealed card'), card.id]))
    assert.equal(await canSee(u1, card.id), true)
    assert.equal(await canSee(u2, card.id), false)
    // User 2 can't replace it or delete it.
    await as(db, u2, (q) => q('update public.content_objects set meta_cipher = $1 where id = $2', [Buffer.from('forged'), card.id]))
    await as(db, u2, (q) => q('delete from public.content_objects where id = $1', [card.id]))
    const [kept] = await as(db, u1, (q) => q('select meta_cipher from public.content_objects where id = $1', [card.id]))
    assert.equal(Buffer.from(kept.meta_cipher).toString(), 'sealed card')
  })

  test('a blocked user cannot see public content or the profile', async () => {
    const [u1, u2, u3] = await trio()
    const o = await addObject(db, u1, { visibility: 'public', key_ref: 'plain:' })
    await as(db, u1, (q) => q('select public.block_contact($1)', [u2.id]))
    assert.equal(await canSee(u2, o.id), false)
    assert.equal(await canSee(u3, o.id), true)
    const find = (u) => as(db, u, (q) => q('select id from public.profiles where id = $1', [u1.id]))
    assert.equal((await find(u2)).length, 0)
    assert.equal((await find(u3)).length, 1)
  })
})

describe('forgery attempts', () => {
  const refused = /permission denied|violates row-level security|violates check constraint/

  test('anon reads nothing and calls nothing', async () => {
    const [u1] = await trio()
    const o = await addObject(db, u1, { visibility: 'public', key_ref: 'plain:' })
    await assert.rejects(as(db, null, (q) => q('select * from public.content_objects where id = $1', [o.id])), /permission denied/)
    await assert.rejects(as(db, null, (q) => q('select * from public.profiles')), /permission denied/)
    await assert.rejects(as(db, null, (q) => q(`select public.redeem_invite('x')`)), /permission denied/)
    assert.equal((await as(db, null, (q) => q('select id from storage.objects'))).length, 0)
  })
  test('you cannot rewrite your own mxid, did, or handle', async () => {
    const [u1] = await trio()
    for (const set of [`mxid = '@owner:${SERVER_NAME}'`, `did = 'did:plc:x'`, `handle = 'owner'`]) {
      await assert.rejects(as(db, u1, (q) => q(`update public.profiles set ${set} where id = $1`, [u1.id])), refused)
    }
  })
  test('you cannot claim a second handle or insert a profile by hand', async () => {
    const [u1] = await trio()
    await assert.rejects(as(db, u1, (q) => q(`select public.claim_handle($1)`, [u1.handle])), /duplicate key/)
    await assert.rejects(as(db, u1, (q) => q(
      `insert into public.profiles (id, handle, mxid) values ($1, 'forged', '@forged:x')`, [u1.id])), refused)
  })
  test('handles must be lowercase', async () => {
    const u = await newUser(db, null, 'mckay')
    await assert.rejects(as(db, u, (q) => q(`select public.claim_handle('McKay')`)), /check constraint/)
  })
  test('you cannot write a contact row or its state directly', async () => {
    const [u1, u2] = await trio()
    await assert.rejects(as(db, u1, (q) => q(
      `insert into public.contacts (owner_id, peer_id, state) values ($1, $2, 'accepted')`, [u1.id, u2.id])), refused)
    await redeem(u2, await invite(u1))
    await assert.rejects(as(db, u1, (q) => q(`update public.contacts set state = 'pending_in'`)), refused)
  })
  test('marking a key verified needs the key and only touches your own row', async () => {
    const [u1, u2] = await trio()
    await redeem(u2, await invite(u1))
    const key = `'\\x${'ab'.repeat(32)}'`
    await assert.rejects(as(db, u1, (q) => q(`update public.contacts set key_verified_at = now()`)), /check constraint/)
    await as(db, u1, (q) => q(`update public.contacts set key_verified_at = now(), verified_signing_pub = ${key}`))
    const rows = await db.query(`select owner_id from public.contacts where key_verified_at is not null and owner_id in ($1, $2)`, [u1.id, u2.id])
    assert.deepEqual(rows.rows, [{ owner_id: u1.id }])
    const other = await as(db, u1, (q) => q(
      `update public.contacts set key_verified_at = now(), verified_signing_pub = ${key} where owner_id = $1 returning id`, [u2.id]))
    assert.equal(other.length, 0)
  })
  test('you cannot create or move a row into someone else\'s name', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    await assert.rejects(as(db, u1, (q) => q(
      `insert into public.content_objects (owner_id, kind, key_ref) values ($1, 'file', 'crk:x')`, [u2.id])), refused)
    await assert.rejects(as(db, u1, (q) => q(
      `update public.content_objects set owner_id = $1 where id = $2`, [u2.id, o.id])), refused)
  })
  test('you cannot share an object you do not own', async () => {
    const [u1, u2, u3] = await trio()
    const o = await addObject(db, u1)
    await assert.rejects(share(u2, o, u3), refused)
  })
  test('you cannot point a row at someone else\'s blob', async () => {
    const [u1, u2] = await trio()
    const o = await addObject(db, u1)
    await assert.rejects(as(db, u2, (q) => q(
      `insert into public.content_objects (owner_id, kind, key_ref, storage_key) values ($1, 'file', 'crk:x', $2)`,
      [u2.id, `${u1.id}/other`])), refused)
    assert.equal(await canFetchBlob(u2, o.storage_key), false)
  })
  test('you cannot upload into someone else\'s folder', async () => {
    const [u1, u2] = await trio()
    await assert.rejects(as(db, u2, (q) => q(
      `insert into storage.objects (bucket_id, name) values ('content', $1)`, [`${u1.id}/planted`])), refused)
  })
  test('the audit log cannot be written or edited by clients', async () => {
    const [u1] = await trio()
    await assert.rejects(as(db, u1, (q) => q(`insert into public.audit_log (action) values ('x')`)), refused)
    await assert.rejects(as(db, u1, (q) => q(`delete from public.audit_log`)), refused)
    await assert.rejects(as(db, u1, (q) => q(`select public.write_audit('x', '{}')`)), refused)
  })
  test('identity keys cannot be replaced', async () => {
    const [u1] = await trio()
    const zero = `'\\x${'00'.repeat(32)}'`
    const sig = `'\\x${'00'.repeat(64)}'`
    await as(db, u1, (q) => q(`insert into public.identity_keys (user_id, signing_pub, kex_pub, self_sig) values ($1, ${zero}, ${zero}, ${sig})`, [u1.id]))
    await assert.rejects(as(db, u1, (q) => q(`update public.identity_keys set kex_pub = ${zero}`)), refused)
  })
})

describe('content rules', () => {
  const insert = (u, set) => as(db, u, (q) => q(
    `insert into public.content_objects (owner_id, kind, visibility, key_ref, meta_plain)
     values ($1, 'file', $2, $3, $4)`, [u.id, set.visibility ?? 'private', set.key_ref ?? 'crk:x', set.meta_plain ?? {}]))

  test('private content cannot be stored unencrypted', async () => {
    const [u1] = await trio()
    await assert.rejects(insert(u1, { key_ref: 'plain:' }), /plain_is_public/)
    await assert.rejects(insert(u1, { key_ref: 'plain:', visibility: 'contacts' }), /plain_is_public/)
  })
  test('an unencrypted public object cannot be made private', async () => {
    const [u1] = await trio()
    const o = await addObject(db, u1, { visibility: 'public', key_ref: 'plain:' })
    await assert.rejects(as(db, u1, (q) => q(
      `update public.content_objects set visibility = 'private' where id = $1`, [o.id])), /plain_is_public/)
  })
  test('filenames cannot go in plaintext metadata', async () => {
    const [u1] = await trio()
    await assert.rejects(insert(u1, { meta_plain: { filename: 'tax-return.pdf' } }), /meta_plain_allowlist/)
    await insert(u1, { meta_plain: { mime: 'application/pdf' } })
  })
  test('key references must be a known kind', async () => {
    const [u1] = await trio()
    await assert.rejects(insert(u1, { key_ref: 'server:123' }), /check constraint/)
  })
})

describe('AI permissions', () => {
  test('a new user has no grants', async () => {
    const [u1] = await trio()
    assert.deepEqual(await as(db, u1, (q) => q('select * from public.ai_grants')), [])
  })
  test('grant and revoke are audited, and stay private to the owner', async () => {
    const [u1, u2] = await trio()
    await as(db, u1, async (q) => {
      await q(`insert into public.ai_grants (owner_id, module, scope) values ($1, 'reader', 'read')`, [u1.id])
      await q(`update public.ai_grants set revoked_at = now() where module = 'reader'`)
    })
    const actions = (await as(db, u1, (q) => q(`select action from public.audit_log order by id`))).map((r) => r.action)
    assert.deepEqual(actions, ['ai.grant.insert', 'ai.grant.update'])
    assert.equal((await as(db, u2, (q) => q('select * from public.ai_grants'))).length, 0)
    assert.equal((await as(db, u2, (q) => q('select * from public.audit_log'))).length, 0)
  })
})
