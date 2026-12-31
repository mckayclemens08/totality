import { describe, test } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes, randomUUID } from 'node:crypto'
import { mkdtemp, readdir, readFile, writeFile, mkdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Readable } from 'node:stream'
import { ACCOUNT_CAP, DISK_FLOOR, MAX_FILE, MAX_VIDEO, STORY_LIFETIME, STORY_READABLE, MediaGate, MediaStore, articleCovers, mediaAccess, accountFrom, corsHeaders, rememberingSignIns, serve } from './media.mjs'

const GiB = 1024 ** 3
const MCKAY = { name: 'mckayclemens', id: randomUUID() }
const DANA = { name: 'dana_whitfield', id: randomUUID() }
const tokens = new Map([['token-mckay', MCKAY], ['token-dana', DANA]])

const jpeg = (size = 2_000) => Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), randomBytes(size - 4)])
const m4a = (size = 2_000) => Buffer.concat([Buffer.from([0, 0, 0, 0x20]), Buffer.from('ftypM4A '), randomBytes(size - 12)])
const mp4 = (size = 2_000) => Buffer.concat([Buffer.from([0, 0, 0, 0x20]), Buffer.from('ftypisom'), randomBytes(size - 12)])
const sealed = (size = 2_000) => randomBytes(size)

async function newGate({ free = 40 * GiB, checkSignIn, canRead, coverOf, cap, daily, clock } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'totality-media-'))
  const store = new MediaStore(root, { clock })
  const gate = new MediaGate({
    canRead, coverOf, clock,
    checkSignIn: checkSignIn ?? (async (token) => tokens.get(token) ?? null),
    store, diskFree: async () => free, ...(cap && { cap }), ...(daily && { daily }),
  })
  return { root, store, gate }
}

const path = (owner, id) => `/social/media/${owner.id}/${id}`
function call(gate, method, at, { token = 'token-mckay', type, body, length } = {}) {
  const headers = {}
  if (token) headers.authorization = `Bearer ${token}`
  if (type) headers['content-type'] = type
  if (body) headers['content-length'] = String(length ?? body.length)
  return gate.respond({ method, path: at, headers, body: Readable.from(body ? [body] : []) })
}
const put = (gate, owner, id, body, type, token) => call(gate, 'PUT', path(owner, id), { token, type, body })

async function readAll(body) {
  if (Buffer.isBuffer(body)) return body
  const chunks = []
  for await (const chunk of body) chunks.push(chunk)
  return Buffer.concat(chunks)
}

describe('sign-in', () => {
  test('every request needs a Totality sign-in, reading included, so nothing can be hotlinked', async () => {
    const { gate } = await newGate()
    const id = randomUUID()
    assert.equal((await put(gate, MCKAY, id, jpeg(), 'image/jpeg')).status, 201)
    assert.equal((await call(gate, 'GET', path(MCKAY, id), { token: null })).status, 401)
    assert.equal((await call(gate, 'GET', path(MCKAY, id), { token: 'stranger' })).status, 401)
    assert.equal((await call(gate, 'GET', path(MCKAY, id))).status, 200)
  })

  test('a sign-in that cannot be checked is a 503, not a yes', async () => {
    const { gate } = await newGate({ checkSignIn: async () => { throw new Error('down') } })
    assert.equal((await call(gate, 'GET', path(MCKAY, randomUUID()))).status, 503)
  })

  test('only Totality accounts count', () => {
    assert.deepEqual(accountFrom({ email: 'mckayclemens@totality.invalid', id: MCKAY.id }), MCKAY)
    assert.equal(accountFrom({ email: 'someone@gmail.com', id: MCKAY.id }), null)
    assert.equal(accountFrom({ email: 'mckayclemens@totality.invalid', id: 'nope' }), null)
  })

  test('good sign-ins are remembered for a minute, by hash', async () => {
    let asked = 0
    let now = 0
    const token = (aal) => `h.${Buffer.from(JSON.stringify({ aal })).toString('base64url')}.s`
    let twoFactorOn = false
    const check = rememberingSignIns(async (t) => { asked += 1; return t === token('aal1') && twoFactorOn ? null : MCKAY }, { clock: () => now })
    await check(token('aal2')); await check(token('aal2'))
    assert.equal(asked, 1)
    now = 61_000
    await check(token('aal2'))
    assert.equal(asked, 2)
    assert.equal(await check(token('aal1')), MCKAY)
    twoFactorOn = true
    assert.equal(await check(token('aal1')), null, 'a password alone is never remembered')
  })
})

describe('reading', () => {
  test('a reader with access can read a file by its path, served as its type', async () => {
    const { gate } = await newGate({ canRead: async () => true })
    const id = randomUUID()
    const photo = jpeg()
    await put(gate, MCKAY, id, photo, 'image/jpeg')
    const answer = await call(gate, 'GET', path(MCKAY, id), { token: 'token-dana' })
    assert.equal(answer.status, 200)
    assert.equal(answer.headers['Content-Type'], 'image/jpeg')
    assert.match(answer.headers['Cache-Control'], /^private/)
    assert.deepEqual(await readAll(answer.body), photo)
  })

  test('sealed and audio files keep their types', async () => {
    const { gate } = await newGate()
    const a = randomUUID()
    const b = randomUUID()
    await put(gate, MCKAY, a, m4a(), 'audio/mp4')
    await put(gate, MCKAY, b, sealed(), 'application/octet-stream')
    assert.equal((await call(gate, 'GET', path(MCKAY, a))).headers['Content-Type'], 'audio/mp4')
    assert.equal((await call(gate, 'GET', path(MCKAY, b))).headers['Content-Type'], 'application/octet-stream')
  })

  test('a missing file is a 404, and bad paths never reach the disk', async () => {
    const { gate } = await newGate()
    assert.equal((await call(gate, 'GET', path(MCKAY, randomUUID()))).status, 404)
    for (const bad of ['/social/media/../etc/passwd', `/social/media/${MCKAY.id}/..`, `/social/media/x/${randomUUID()}`, '/social/media', '/blobs/list']) {
      assert.equal((await call(gate, 'GET', bad)).status, 404, bad)
    }
  })
})

describe('writing', () => {
  test('only your own folder can be written to or emptied', async () => {
    const { gate } = await newGate()
    const id = randomUUID()
    assert.equal((await put(gate, MCKAY, id, jpeg(), 'image/jpeg', 'token-dana')).status, 403)
    assert.equal((await put(gate, MCKAY, id, jpeg(), 'image/jpeg')).status, 201)
    assert.equal((await call(gate, 'DELETE', path(MCKAY, id), { token: 'token-dana' })).status, 403)
    assert.equal((await call(gate, 'GET', path(MCKAY, id))).status, 200)
  })

  test('nothing is ever overwritten, even with another type', async () => {
    const { gate } = await newGate()
    const id = randomUUID()
    const first = jpeg()
    await put(gate, MCKAY, id, first, 'image/jpeg')
    assert.equal((await put(gate, MCKAY, id, jpeg(), 'image/jpeg')).status, 409)
    assert.equal((await put(gate, MCKAY, id, sealed(), 'application/octet-stream')).status, 409)
    assert.deepEqual(await readAll((await call(gate, 'GET', path(MCKAY, id))).body), first)
  })

  test('a file has to be what it says it is', async () => {
    const { gate } = await newGate()
    assert.equal((await put(gate, MCKAY, randomUUID(), sealed(), 'image/jpeg')).status, 415)
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'audio/mp4')).status, 415)
    assert.equal((await put(gate, MCKAY, randomUUID(), Buffer.from('<html><script>'), 'text/html')).status, 415)
    assert.equal((await put(gate, MCKAY, randomUUID(), randomBytes(20), 'application/octet-stream')).status, 415)
  })

  test('a refused upload leaves nothing behind', async () => {
    const { gate, root } = await newGate()
    await put(gate, MCKAY, randomUUID(), sealed(), 'image/jpeg')
    assert.deepEqual(await readdir(join(root, 'accounts', MCKAY.id)), [])
  })

  test('files over the limit are refused, by header or by what arrives', async () => {
    const { gate } = await newGate()
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(MAX_FILE + 1), 'image/jpeg')).status, 413)
    const lying = await call(gate, 'PUT', path(MCKAY, randomUUID()), { type: 'image/jpeg', body: jpeg(MAX_FILE + 1), length: 100 })
    assert.equal(lying.status, 413)
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(MAX_FILE), 'image/jpeg')).status, 201)
  })

  test('an upload without a length is refused', async () => {
    const { gate } = await newGate()
    const answer = await gate.respond({
      method: 'PUT', path: path(MCKAY, randomUUID()),
      headers: { authorization: 'Bearer token-mckay', 'content-type': 'image/jpeg' }, body: Readable.from([jpeg()]),
    })
    assert.equal(answer.status, 411)
  })

  test('the account cap and the disk floor both stop uploads', async () => {
    const small = await newGate({ cap: 3_000 })
    assert.equal((await put(small.gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 201)
    assert.equal((await put(small.gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 507)
    assert.equal((await put(small.gate, DANA, randomUUID(), jpeg(), 'image/jpeg', 'token-dana')).status, 201)
    const full = await newGate({ free: DISK_FLOOR + 1_000 })
    assert.equal((await put(full.gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 507)
    assert.ok(ACCOUNT_CAP >= GiB)
  })

  test('there is a daily number of files, which resets the next day', async () => {
    let now = Date.UTC(2026, 10, 25, 12)
    const { gate } = await newGate({ daily: 2, clock: () => now })
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 201)
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 201)
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 429)
    now += 24 * 60 * 60 * 1000
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 201)
  })

  test('removing frees the room and asking twice is harmless', async () => {
    const { gate, store } = await newGate()
    const id = randomUUID()
    await put(gate, MCKAY, id, jpeg(), 'image/jpeg')
    assert.equal(await store.used(MCKAY.id), 2_000)
    assert.equal((await call(gate, 'DELETE', path(MCKAY, id))).status, 204)
    assert.equal((await call(gate, 'DELETE', path(MCKAY, id))).status, 204)
    assert.equal(await store.used(MCKAY.id), 0)
    assert.equal((await call(gate, 'GET', path(MCKAY, id))).status, 404)
  })

  test('only GET, HEAD, PUT and DELETE', async () => {
    const { gate } = await newGate()
    assert.equal((await call(gate, 'POST', path(MCKAY, randomUUID()))).status, 405)
  })

  test('a restart mid-upload leaves nothing once swept', async () => {
    const { store, root } = await newGate()
    await mkdir(join(root, 'accounts', MCKAY.id), { recursive: true })
    await writeFile(join(root, 'accounts', MCKAY.id, `.${randomUUID()}.part`), 'x')
    assert.equal(await store.sweep(), 1)
    assert.deepEqual(await readdir(join(root, 'accounts', MCKAY.id)), [])
  })
})

describe('over HTTP', () => {
  test('a stored file can never run as a page', async () => {
    const { gate } = await newGate({ canRead: async () => true })
    const server = serve(gate, 0, '127.0.0.1', ['https://app.usetotality.com'])
    await new Promise((resolve) => server.once('listening', resolve))
    const base = `http://127.0.0.1:${server.address().port}`
    try {
      const id = randomUUID()
      const photo = jpeg()
      const sent = await fetch(`${base}${path(MCKAY, id)}`, {
        method: 'PUT', headers: { authorization: 'Bearer token-mckay', 'content-type': 'image/jpeg' }, body: photo,
      })
      assert.equal(sent.status, 201)
      const got = await fetch(`${base}${path(MCKAY, id)}`, { headers: { authorization: 'Bearer token-dana' } })
      assert.equal(got.status, 200)
      assert.equal(got.headers.get('x-content-type-options'), 'nosniff')
      assert.match(got.headers.get('content-security-policy'), /sandbox/)
      assert.equal(got.headers.get('cross-origin-resource-policy'), 'same-site')
      assert.deepEqual(Buffer.from(await got.arrayBuffer()), photo)
      const unsigned = await fetch(`${base}${path(MCKAY, id)}`)
      assert.equal(unsigned.status, 401)
    } finally {
      server.close()
    }
  })

  test('only Totality websites get browser access', () => {
    assert.deepEqual(corsHeaders('https://evil.example', ['https://app.usetotality.com']), {})
    assert.equal(corsHeaders('https://app.usetotality.com', ['https://app.usetotality.com'])['Access-Control-Allow-Origin'], 'https://app.usetotality.com')
  })
})

test('the tunnel carries file paths only, never health', async () => {
  const tunnel = (await readFile(new URL('../cloudflared.yml', import.meta.url))).toString()
  const rules = [...tunnel.matchAll(/^ +path: (\^\/social\/.*)$/gm)].map((match) => new RegExp(match[1]))
  assert.equal(rules.length, 2)
  const [rule, cover] = rules
  assert.match(`/social/covers/mckayclemens/${randomUUID()}`, cover)
  for (const bad of ['/social/covers/health', `/social/covers/../${randomUUID()}`, `/social/covers/mckayclemens/${randomUUID()}/x`, path(MCKAY, randomUUID())]) {
    assert.doesNotMatch(bad, cover)
  }
  assert.match(`/social/media/${randomUUID()}/${randomUUID()}`, rule)
  assert.match(`/social/stories/${randomUUID()}/${randomUUID()}`, rule)
  for (const bad of ['/social/media/health', `/social/media/${randomUUID()}`, `/social/media/${randomUUID()}/${randomUUID()}/x`,
    `/social/media/${randomUUID()}/../${randomUUID()}`, `/social/media/${randomUUID().toUpperCase()}/${randomUUID()}`,
    `/social/other/${randomUUID()}/${randomUUID()}`, '/social/stories/health']) {
    assert.doesNotMatch(bad, rule)
  }
})

describe('video', () => {
  test('a short video can be much bigger than a photo, and is still checked by its first bytes', async () => {
    const { gate } = await newGate()
    const id = randomUUID()
    assert.equal((await put(gate, MCKAY, id, mp4(MAX_FILE + 1_000), 'video/mp4')).status, 201)
    const got = await call(gate, 'GET', path(MCKAY, id))
    assert.equal(got.headers['Content-Type'], 'video/mp4')
    got.body.destroy?.()
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'video/mp4')).status, 415)
  })

  test('a photo still stops at its own limit, and a video at its', async () => {
    const { gate } = await newGate()
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(MAX_FILE + 1), 'image/jpeg')).status, 413)
    assert.equal((await call(gate, 'PUT', path(MCKAY, randomUUID()), { type: 'video/mp4', body: mp4(20), length: MAX_VIDEO + 1 })).status, 413)
  })

  test('a sealed file can be as big as a video', async () => {
    const { gate } = await newGate()
    assert.equal((await put(gate, MCKAY, randomUUID(), sealed(MAX_FILE + 1_000), 'application/octet-stream')).status, 201)
  })
})

describe('stories', () => {
  async function storyGate(limits = {}) {
    const root = await mkdtemp(join(tmpdir(), 'totality-stories-'))
    const store = new MediaStore(join(root, 'posts'))
    const stories = new MediaStore(join(root, 'stories'), { lifetime: STORY_LIFETIME })
    const gate = new MediaGate({ checkSignIn: async (token) => tokens.get(token) ?? null, store, stories, diskFree: async () => 40 * GiB, ...limits })
    return { gate, store, stories }
  }
  const storyPath = (owner, id) => `/social/stories/${owner.id}/${id}`
  const putStory = (gate, owner, id, body, token = 'token-mckay') => call(gate, 'PUT', storyPath(owner, id), { token, type: 'image/jpeg', body })

  test('a story file is read and written like a post file, on its own shelf', async () => {
    const { gate } = await storyGate({ canRead: async (_, shelf) => shelf === 'stories' })
    const id = randomUUID()
    assert.equal((await putStory(gate, MCKAY, id, jpeg())).status, 201)
    const got = await call(gate, 'GET', storyPath(MCKAY, id), { token: 'token-dana' })
    assert.equal(got.status, 200)
    assert.equal(got.headers['Cache-Control'], 'private, max-age=86400')
    got.body.destroy?.()
    assert.equal((await call(gate, 'GET', path(MCKAY, id))).status, 404)
    assert.equal((await putStory(gate, MCKAY, randomUUID(), jpeg(), 'token-dana')).status, 403)
    assert.equal((await call(gate, 'GET', storyPath(MCKAY, id), { token: null })).status, 401)
  })

  test('a story file reads as gone once its day is up, and the sweep deletes it', async () => {
    const { gate, stories } = await storyGate()
    const id = randomUUID()
    assert.equal((await putStory(gate, MCKAY, id, jpeg())).status, 201)
    const later = Date.now() + STORY_LIFETIME + 1_000
    stories.clock = () => later
    assert.equal((await call(gate, 'GET', storyPath(MCKAY, id))).status, 404)
    assert.equal(await stories.expire(), 1)
    assert.equal(await stories.find(MCKAY.id, id), null)
    assert.equal(await stories.used(MCKAY.id), 0)
  })

  test('from 24 hours on nobody is given a story file, sweep or no sweep, and no copy outlives it', async () => {
    const { gate, stories } = await storyGate({ canRead: async () => true })
    const id = randomUUID()
    const start = Date.now()
    assert.equal((await putStory(gate, MCKAY, id, jpeg())).status, 201)
    const read = async (token) => {
      const reply = await call(gate, 'GET', storyPath(MCKAY, id), { token })
      reply.body?.destroy?.()
      return reply
    }
    stories.clock = () => start + STORY_READABLE - 60_000
    for (const token of ['token-mckay', 'token-dana']) {
      const reply = await read(token)
      assert.equal(reply.status, 200)
      const seconds = Number(/^private, max-age=(\d+)$/.exec(reply.headers['Cache-Control'])[1])
      assert.ok(seconds > 0 && seconds <= 61, String(seconds))
    }
    stories.clock = () => start + STORY_READABLE + 1_000
    for (const token of ['token-mckay', 'token-dana']) assert.equal((await read(token)).status, 404)
    assert.notEqual(await stories.find(MCKAY.id, id), null, 'still on disk until the sweep')
  })

  // The words of a story live in the database, which these tests can't run: hold its rules in place.
  test('the database filters stories by time on every read, with or without the sweep', async () => {
    const folder = new URL('../../supabase/migrations/', import.meta.url)
    const all = (await Promise.all((await readdir(folder)).sort().map((name) => readFile(new URL(name, folder), 'utf8')))).join('\n')
    assert.equal(all.match(/policy social_stories_select\b/g).length, 1)
    assert.match(all, /policy social_stories_select on public\.social_stories for select to authenticated\s+using \(expires_at > now\(\) and/)
    assert.match(all, /where s\.expires_at > now\(\)/)
    assert.match(all, /new\.expires_at := now\(\) \+ case when tg_table_name = 'social_stories' then interval '24 hours'/)
    assert.match(all, /cron\.schedule\('social-expire-stories', '\*\/15 \* \* \* \*'/)
  })

  test('a fresh story file is kept by the sweep, and post files never expire', async () => {
    const { gate, store, stories } = await storyGate()
    const post = randomUUID()
    await putStory(gate, MCKAY, randomUUID(), jpeg())
    await put(gate, MCKAY, post, jpeg(), 'image/jpeg')
    assert.equal(await stories.expire(), 0)
    store.clock = () => Date.now() + 365 * 24 * 60 * 60 * 1000
    assert.equal(await store.expire(), 0)
    assert.notEqual(await store.find(MCKAY.id, post), null)
  })

  test('stories have their own cap and daily count, apart from posts', async () => {
    const { gate } = await storyGate({ storyDaily: 1, storyCap: 3_000 })
    assert.equal((await putStory(gate, MCKAY, randomUUID(), jpeg())).status, 201)
    assert.equal((await putStory(gate, MCKAY, randomUUID(), jpeg())).status, 429)
    assert.equal((await putStory(gate, DANA, randomUUID(), jpeg(4_000), 'token-dana')).status, 507)
    assert.equal((await put(gate, MCKAY, randomUUID(), jpeg(), 'image/jpeg')).status, 201)
  })

  test('without a story shelf, story paths are not found', async () => {
    const { gate } = await newGate()
    assert.equal((await call(gate, 'GET', storyPath(MCKAY, randomUUID()))).status, 404)
  })
})

test('GET and HEAD enforce reader access, expire grants and fail closed without blocking ciphertext', async () => {
  let now = 0, checks = 0
  const id = randomUUID(), other = randomUUID()
  const third = { id: randomUUID() }
  const checkSignIn = async token => token === 'third' ? third : tokens.get(token)
  const { gate } = await newGate({ checkSignIn, clock: () => now, canRead: async (token, shelf, owner, file) => {
    checks++
    if (file !== id) throw new Error()
    return token === 'token-dana' && owner === MCKAY.id && shelf === 'media' && now === 0
  } })
  for (const file of [id, other]) await put(gate, MCKAY, file, jpeg(), 'image/jpeg')
  const read = (method, file) => call(gate, method, path(MCKAY, file), { token: 'token-dana' })
  for (const method of ['GET', 'HEAD']) {
    const answer = await read(method, id)
    assert.equal(answer.status, 200)
    await readAll(answer.body)
  }
  assert.equal(checks, 1)
  assert.equal((await call(gate, 'HEAD', path(MCKAY, id), { token: 'third' })).status, 403)
  assert.equal((await read('GET', other)).status, 503)
  now = 61_000
  for (const method of ['GET', 'HEAD']) {
    assert.equal((await read(method, id)).status, 403)
    assert.equal((await read(method, other)).status, 503)
  }
  const encrypted = randomUUID(), bytes = sealed()
  await put(gate, MCKAY, encrypted, bytes, 'application/octet-stream')
  assert.deepEqual(await readAll((await read('GET', encrypted)).body), bytes)
})

test('PostgREST checks the exact shelf and owner with the reader token', async () => {
  for (const shelf of ['media', 'stories']) {
    const id = randomUUID()
    const check = mediaAccess('https://example.invalid', '', async (url, { headers }) => {
      assert.equal(headers.Authorization, 'Bearer token-dana')
      assert.equal(url.pathname, shelf === 'stories' ? '/rest/v1/social_stories' : '/rest/v1/social_posts')
      assert.equal(url.searchParams.get('owner_id'), 'eq.' + MCKAY.id)
      assert.equal(url.searchParams.get('media'), 'cs.' + JSON.stringify([
        { path: MCKAY.id + '/' + id, store: shelf === 'stories' ? 'stories' : 'totality' },
      ]))
      return Response.json([])
    })
    assert.equal(await check('token-dana', shelf, MCKAY.id, id), false)
  }
})

test('a signed-out reader gets a public article\'s cover and nothing else', async () => {
  const cover = randomUUID(), other = randomUUID(), note = randomUUID(), article = randomUUID()
  const shown = new Map([[`mckayclemens/${article}`, `${MCKAY.id}/${cover}`]])
  let now = Date.now(), asked = 0
  const { gate } = await newGate({
    clock: () => now,
    coverOf: async (handle, id) => { asked += 1; return shown.get(`${handle}/${id}`) ?? null },
  })
  const picture = jpeg()
  await put(gate, MCKAY, cover, picture, 'image/jpeg')
  await put(gate, MCKAY, other, jpeg(), 'image/jpeg')
  await put(gate, MCKAY, note, m4a(), 'audio/mp4')
  const read = (at, method = 'GET') => call(gate, method, at, { token: null })

  const found = await read(`/social/covers/mckayclemens/${article}`)
  assert.equal(found.status, 200)
  assert.equal(found.headers['Content-Type'], 'image/jpeg')
  const parts = []
  for await (const part of found.body) parts.push(part)
  assert.deepEqual(Buffer.concat(parts), picture)

  // The file itself still needs a sign-in, by either route, and an unknown article is just missing.
  assert.equal((await read(path(MCKAY, cover))).status, 401)
  assert.equal((await read(`/social/covers/mckayclemens/${other}`)).status, 404)
  assert.equal((await read('/social/covers/mckayclemens/not-an-article')).status, 404)
  assert.equal((await read(`/social/covers/mckayclemens/${article}`, 'DELETE')).status, 405)

  // A cover that isn't a photo, or a path that isn't one of ours, is never opened.
  for (const odd of [`${MCKAY.id}/${note}`, '../secrets', `${MCKAY.id}/../${cover}`, null, 7]) {
    const id = randomUUID()
    shown.set(`mckayclemens/${id}`, odd)
    assert.equal((await read(`/social/covers/mckayclemens/${id}`)).status, 404)
  }

  // Asked once a minute at most, and an unpublished article's cover goes with it.
  const before = asked
  await read(`/social/covers/mckayclemens/${article}`).then(({ body }) => body.destroy())
  assert.equal(asked, before)
  shown.delete(`mckayclemens/${article}`)
  now += 61_000
  assert.equal((await read(`/social/covers/mckayclemens/${article}`)).status, 404)
})

test('the cover check asks as a signed-out reader and fails closed', async () => {
  const seen = []
  const reply = (body, ok = true) => async (url, options) => { seen.push([String(url), options]); return { ok, json: async () => body } }
  const ask = (body, ok) => articleCovers('https://db.example', 'public-key', reply(body, ok))('mckayclemens', 'an-id')
  assert.equal(await ask([{ cover_path: 'a/b' }]), 'a/b')
  assert.equal(seen[0][0], 'https://db.example/rest/v1/rpc/public_article')
  assert.equal(seen[0][1].headers.Authorization, undefined)
  assert.equal(await ask([]), null)
  assert.equal(await ask([{ cover_path: null }]), null)
  await assert.rejects(ask([], false))
  await assert.rejects(ask({ cover_path: 'a/b' }))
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

test('admin account deletion removes posts and stories folders and returns explicit ack (GAP-05)', async () => {
  const secret = 'm'.repeat(32)
  const root = await mkdtemp(join(tmpdir(), 'totality-media-gone-'))
  const store = new MediaStore(join(root, 'posts'))
  const stories = new MediaStore(join(root, 'stories'), { lifetime: STORY_LIFETIME })
  const gate = new MediaGate({ checkSignIn: async (token) => tokens.get(token) ?? null, store, stories, diskFree: async () => 40 * GiB })
  gate.deletionSecret = secret
  const mediaID = randomUUID()
  const storyID = randomUUID()
  assert.equal((await put(gate, MCKAY, mediaID, jpeg(), 'image/jpeg')).status, 201)
  assert.equal((await call(gate, 'PUT', `/social/stories/${MCKAY.id}/${storyID}`, { token: 'token-mckay', type: 'image/jpeg', body: jpeg() })).status, 201)
  assert.equal((await call(gate, 'DELETE', `/social/media/admin/accounts/${MCKAY.id}`, { token: 'wrong' })).status, 401)
  const ok = await call(gate, 'DELETE', `/social/media/admin/accounts/${MCKAY.id}`, { token: secret })
  assert.equal(ok.status, 200)
  assert.deepEqual(JSON.parse((await readAll(ok.body)).toString('utf8')), { deleted: true, store: 'social_media', account: MCKAY.id })
  assert.equal(await store.find(MCKAY.id, mediaID), null)
  assert.equal(await stories.find(MCKAY.id, storyID), null)
})
