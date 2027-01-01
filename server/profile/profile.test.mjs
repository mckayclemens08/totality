import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test } from 'node:test'
import { Cards, Profiles, accountFrom, cardFrom, escapeHTML, homePage, pageHeaders, privacyPage } from './profile.mjs'

const MCKAY = { name: 'mckay', id: '11111111-2222-4333-8444-555555555555' }
const DANA = { name: 'dana_w', id: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee' }
const PHOTO = `${MCKAY.id}/0f8e2c1a-9b7d-4e6f-a5c4-3b2a19087654.jpg`
const ROWS = {
  [MCKAY.id]: { handle: 'mckay', display_name: 'McKay Clemens', bio: 'Building Totality in Utah.', avatar_key: PHOTO, visibility: 'public' },
  [DANA.id]: { handle: 'dana_w', display_name: 'Dana Whitfield', bio: 'Trail runner.', avatar_key: null, visibility: 'public' },
}
const roots = []
after(async () => { for (const root of roots) await rm(root, { recursive: true, force: true }) })

async function make({ rows = ROWS, signIn } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'profiles-'))
  roots.push(root)
  const tokens = { 'token-mckay': MCKAY, 'token-dana': DANA }
  const profiles = new Profiles({
    checkSignIn: signIn ?? (async (token) => tokens[token] ?? null),
    // Each sign-in reads only its own row, as the database's rules allow.
    readProfile: async (token, account) => (tokens[token] === account ? rows[account.id] ?? null : null),
    cards: new Cards(root),
    readPhoto: async (key) => Buffer.from(`jpeg ${key}`),
  })
  return { profiles, root }
}
const ask = (profiles, method, path, token) => profiles.respond(method, path, token && `Bearer ${token}`)
const text = (reply) => reply.body.toString()

test('a profile has no page until its owner shares it', async () => {
  const { profiles } = await make()
  assert.equal((await ask(profiles, 'GET', '/@mckay')).status, 404)
  assert.deepEqual(JSON.parse(text(await ask(profiles, 'GET', '/profile/mine', 'token-mckay'))), { published: false })
  assert.equal((await ask(profiles, 'POST', '/profile/publish', 'token-mckay')).status, 200)
  const page = await ask(profiles, 'GET', '/@mckay')
  assert.equal(page.status, 200)
  assert.match(text(page), /McKay Clemens/)
  assert.match(text(page), /@mckay/)
  assert.match(text(page), /Building Totality in Utah\./)
  assert.match(text(page), /src="\/@mckay\/photo"/)
  assert.match(text(page), /href="totality:\/\/profile\/mckay"/)
  assert.deepEqual(JSON.parse(text(await ask(profiles, 'GET', '/profile/mine', 'token-mckay'))), { published: true })
})

test('usernames match whatever their case', async () => {
  const { profiles } = await make()
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  assert.equal((await ask(profiles, 'GET', '/@McKay')).status, 200)
})

test('stopping takes the page down', async () => {
  const { profiles } = await make()
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  assert.equal((await ask(profiles, 'POST', '/profile/unpublish', 'token-mckay')).status, 200)
  assert.equal((await ask(profiles, 'GET', '/@mckay')).status, 404)
})

test('two users: each can only publish or remove their own page', async () => {
  const { profiles } = await make()
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  // Dana's sign-in publishes Dana, never McKay, whatever the request looks like.
  await ask(profiles, 'POST', '/profile/publish?username=mckay', 'token-dana')
  assert.match(text(await ask(profiles, 'GET', '/@mckay')), /McKay Clemens/)
  assert.match(text(await ask(profiles, 'GET', '/@dana_w')), /Dana Whitfield/)
  await ask(profiles, 'POST', '/profile/unpublish', 'token-dana')
  assert.equal((await ask(profiles, 'GET', '/@mckay')).status, 200)
  assert.equal((await ask(profiles, 'GET', '/@dana_w')).status, 404)
})

test('publishing and status need a sign-in', async () => {
  const { profiles, root } = await make()
  for (const [method, path] of [['POST', '/profile/publish'], ['POST', '/profile/unpublish'], ['GET', '/profile/mine']]) {
    assert.equal((await ask(profiles, method, path)).status, 401)
    assert.equal((await ask(profiles, method, path, 'token-nobody')).status, 401)
    assert.equal((await profiles.respond(method, path, 'Basic token-mckay')).status, 401)
  }
  assert.deepEqual(await readdir(root), [])
})

test('a sign-in that cannot be checked publishes nothing', async () => {
  const { profiles, root } = await make({ signIn: async () => { throw new Error('down') } })
  assert.equal((await ask(profiles, 'POST', '/profile/publish', 'token-mckay')).status, 503)
  assert.deepEqual(await readdir(root), [])
})

test('the wrong methods are refused', async () => {
  const { profiles } = await make()
  assert.equal((await ask(profiles, 'GET', '/profile/publish', 'token-mckay')).status, 405)
  assert.equal((await ask(profiles, 'POST', '/@mckay', 'token-mckay')).status, 405)
  assert.equal((await ask(profiles, 'GET', '/profile/other', 'token-mckay')).status, 404)
})

test('only the name, photo, and bio are kept', () => {
  const card = cardFrom({ ...ROWS[MCKAY.id], mxid: '@mckay:usetotality.com', id: MCKAY.id }, MCKAY)
  assert.deepEqual(Object.keys(card).sort(), ['bio', 'name', 'photo'])
})

test('a photo outside the owner folder is dropped', () => {
  for (const key of [`${DANA.id}/0f8e2c1a-9b7d-4e6f-a5c4-3b2a19087654.jpg`, `${MCKAY.id}/../x.jpg`,
    `${MCKAY.id}/0f8e2c1a-9b7d-4e6f-a5c4-3b2a19087654.jpg?x`, 'https://elsewhere.example/a.jpg']) {
    assert.equal(cardFrom({ ...ROWS[MCKAY.id], avatar_key: key }, MCKAY).photo, null, key)
  }
})

test('a profile that is not public gets no page', async () => {
  for (const visibility of ['contacts', 'private', undefined]) {
    assert.equal(cardFrom({ ...ROWS[MCKAY.id], visibility }, MCKAY), null, String(visibility))
  }
  const { profiles, root } = await make({ rows: { [MCKAY.id]: { ...ROWS[MCKAY.id], visibility: 'contacts' } } })
  assert.equal((await ask(profiles, 'POST', '/profile/publish', 'token-mckay')).status, 409)
  assert.deepEqual(await readdir(root), [])
})

test('a row for another username is refused', () => {
  assert.equal(cardFrom(ROWS[DANA.id], MCKAY), null)
  assert.equal(cardFrom(null, MCKAY), null)
})

test('long text is cut to the database limits', () => {
  const card = cardFrom({ handle: 'mckay', display_name: 'N'.repeat(80), bio: 'B'.repeat(400), visibility: 'public' }, MCKAY)
  assert.equal(card.name.length, 50)
  assert.equal(card.bio.length, 160)
})

test('everything a person typed is escaped', async () => {
  const rows = { [MCKAY.id]: { handle: 'mckay', display_name: '<script>alert(1)</script>', bio: '"><img src=x onerror=alert(1)>', visibility: 'public' } }
  const { profiles } = await make({ rows })
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  const page = text(await ask(profiles, 'GET', '/@mckay'))
  assert.doesNotMatch(page, /<script/)
  assert.doesNotMatch(page, /<img src=x/)
  assert.match(page, /&lt;script&gt;/)
  assert.equal(escapeHTML(`<&>"'`), '&lt;&amp;&gt;&quot;&#39;')
})

test('pages run no scripts and load photos from one place', async () => {
  const { profiles } = await make()
  const reply = await ask(profiles, 'GET', '/@nobody_here')
  const policy = reply.headers['Content-Security-Policy']
  assert.match(policy, /default-src 'none'/)
  assert.doesNotMatch(policy, /script-src/)
  assert.match(policy, /img-src 'self';/)
  assert.deepEqual(reply.headers, pageHeaders("'self'"))
})

test('odd usernames never touch the disk', async () => {
  const { profiles } = await make()
  for (const path of ['/@..', '/@../../etc/passwd', '/@a', '/@%2e%2e', `/@${'x'.repeat(30)}`]) {
    assert.equal((await ask(profiles, 'GET', path)).status, 404, path)
  }
})

test('the account comes from the sign-in email alone', () => {
  assert.deepEqual(accountFrom({ email: 'mckay@totality.invalid', id: MCKAY.id }), MCKAY)
  assert.equal(accountFrom({ email: 'mckay@example.com', id: MCKAY.id }), null)
  assert.equal(accountFrom({ email: 'mckay@totality.invalid', id: 'not-an-id' }), null)
})

test('the homepage and privacy policy are fixed pages anyone can read', async () => {
  const { profiles } = await make()
  for (const path of ['/', '/privacy']) {
    const reply = await ask(profiles, 'GET', path)
    assert.equal(reply.status, 200)
    assert.equal(reply.type, 'text/html; charset=utf-8')
    // No scripts, no pictures, and nothing loaded from anywhere.
    assert.match(reply.headers['Content-Security-Policy'], /default-src 'none'; style-src 'sha256-[^']+'; img-src 'none'/)
    assert.doesNotMatch(text(reply), /<script|<img|noindex/)
    assert.equal((await ask(profiles, 'POST', path)).status, 405)
  }
  assert.match(text(await ask(profiles, 'GET', '/')), /href="\/privacy"/)
  const policy = privacyPage(true)
  // What Google asks a Gmail app to say, and the promises the app's design keeps.
  assert.match(policy, /Limited Use requirements/)
  assert.match(policy, /isn't used for ads/)
  assert.match(policy, /no ads, no analytics, and no tracking/)
  // Public Social posts are readable rows (issue 149), so the policy must never say all content is sealed,
  // and it has to say which posts are public and which are end-to-end encrypted.
  assert.doesNotMatch(policy, /<li>Your content is encrypted/)
  assert.match(policy, /Everyone posts are public/)
  assert.match(policy, /You then have 7 days to cancel/)
  assert.match(policy, /about a week later/)
  assert.match(policy, /doesn't undo what was already sent/)
  assert.match(policy, /it can see what isn't sealed as it passes/)
  assert.match(policy, /iCloud Keychain/)
  assert.doesNotMatch(policy, /can't delete a whole account/)
  assert.match(policy, /Friends and Close-friends posts, and the likes and comments on them, go through Totality's Matrix server in end-to-end encrypted rooms/)
  assert.match(policy, /Reports are stored readable on the server/)
  // Pushes, published pages and public forms are live, and the policy has to say what each one shares.
  assert.doesNotMatch(policy, /doesn't send push notifications/)
  assert.match(policy, /The push never holds the words of a message/)
  assert.match(policy, /a public copy that isn't encrypted/)
  assert.match(policy, /without end-to-end encryption until your phone adds them/)
  assert.doesNotMatch(homePage(), /What you keep in Totality is sealed/)
  // Every open question was answered before the page went out.
  assert.doesNotMatch(policy, /\[OWNER/)
  assert.ok(homePage().includes('Privacy policy'))
  assert.equal((await ask(profiles, 'GET', '/privacy/')).status, 404)
})

test('a password alone is refused once two-factor is on (docs/two-factor-security.md)', () => {
  const token = (claims) => `h.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.s`
  const user = { id: '0f0e0d0c-0b0a-4908-8706-050403020100', email: 'mckayclemens@totality.invalid' }
  const on = { ...user, factors: [{ status: 'verified', factor_type: 'totp' }] }
  assert.ok(accountFrom(user, token({ aal: 'aal1' })), 'off: a password is enough')
  assert.ok(accountFrom({ ...user, factors: [{ status: 'unverified' }] }, token({ aal: 'aal1' })), 'not finished setting up')
  assert.ok(accountFrom(on, token({ aal: 'aal2' })))
  for (const bad of [token({ aal: 'aal1' }), token({}), token(null), 'not-a-token', undefined]) assert.equal(accountFrom(on, bad), null, String(bad))
})

test('admin card deletion removes the published profile card and returns explicit ack (GAP-05)', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'totality-profile-del-'))
  const secret = 'p'.repeat(32)
  const cards = new Cards(dir)
  const profiles = new Profiles({
    checkSignIn: async () => null,
    readProfile: async () => null,
    cards,
    deletionSecret: secret,
  })
  try {
    await cards.write('alice', { name: 'Alice', bio: 'Hiker' })
    assert.equal((await profiles.respond('DELETE', '/profile/admin/cards/alice', 'Bearer wrong')).status, 401)
    const ok = await profiles.respond('DELETE', '/profile/admin/cards/alice', `Bearer ${secret}`)
    assert.equal(ok.status, 200)
    assert.deepEqual(JSON.parse(ok.body.toString('utf8')), { deleted: true, store: 'profile', username: 'alice' })
    assert.equal(await cards.read('alice'), null)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
})

test('after hiding, the very next read says not found, for the page and its photo, whatever was kept', async () => {
  const { profiles } = await make()
  const read = (path, etag) => profiles.respond('GET', path, undefined, etag)
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  const kept = {}
  for (const path of ['/@mckay', '/@mckay/photo']) {
    const first = await read(path)
    assert.equal(first.status, 200)
    assert.equal(first.cache, 'no-cache', 'kept only if it asks again each time')
    kept[path] = first.headers.ETag
    const again = await read(path, `W/${kept[path]}`)
    assert.equal(again.status, 304)
    assert.equal(again.body.length, 0)
  }
  await ask(profiles, 'POST', '/profile/unpublish', 'token-mckay')
  for (const [path, etag] of Object.entries(kept)) {
    for (const asked of [undefined, etag]) {
      const gone = await read(path, asked)
      assert.equal(gone.status, 404)
      assert.equal(gone.cache, 'no-store')
      assert.doesNotMatch(text(gone), /McKay|jpeg/)
    }
  }
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  assert.equal((await read('/@mckay', kept['/@mckay'])).status, 304, 'shared again, unchanged')
})

test('a photo that is gone or cannot be fetched is never kept', async () => {
  const { profiles } = await make()
  await ask(profiles, 'POST', '/profile/publish', 'token-mckay')
  profiles.readPhoto = async () => null
  assert.equal((await profiles.respond('GET', '/@mckay/photo')).status, 404)
  profiles.readPhoto = async () => { throw new Error('away') }
  const busy = await profiles.respond('GET', '/@mckay/photo')
  assert.equal(busy.status, 503)
  assert.equal(busy.cache, 'no-store')
  assert.equal((await profiles.respond('GET', '/@nobody_here/photo')).status, 404)
})

test('the privacy policy does not speak for what Cloudflare records about mail', () => {
  const policy = privacyPage()
  assert.match(policy, /Totality keeps no log of it\. Cloudflare can keep its own record of who sent mail to whom and when\./)
  assert.doesNotMatch(policy, /Neither step keeps a log/)
})

test('one switch releases public listings and deletion together', async () => {
  const { profiles } = await make()
  for (const phrase of ['Public groups', 'public group listings', '7 days to cancel', 'Deleting your account']) {
    assert.ok(!text(await ask(profiles, 'GET', '/privacy')).includes(phrase))
    assert.ok(privacyPage(true).includes(phrase))
  }
  profiles.live = true
  assert.equal(text(await ask(profiles, 'GET', '/privacy')), privacyPage(true))
})
