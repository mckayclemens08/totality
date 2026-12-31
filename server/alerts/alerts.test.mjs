import assert from 'node:assert/strict'
import test from 'node:test'
import { DISK_CLEAR, DISK_FULL, MISSES, MOST_A_DAY, QUIET, SERVICES, Watch, diskUsed, senders, teller } from './alerts.mjs'

const MINUTE = 60_000

function setUp({ services = { Mail: 'mail' }, signs = [] } = {}) {
  const world = { now: Date.parse('2026-12-22T10:00:00Z'), broken: new Set(), health: {}, told: [], works: true }
  world.watch = new Watch({
    services,
    signs,
    clock: () => world.now,
    backup: async () => world.backup,
    disk: async () => world.disk,
    check: async (url) => {
      if (world.broken.has(url)) throw new Error('down')
      return world.health
    },
    tell: async (alert) => {
      if (world.works) world.told.push(alert)
      return world.works
    },
  })
  world.minutes = async (count) => {
    for (let i = 0; i < count; i += 1) {
      await world.watch.round()
      world.now += MINUTE
    }
  }
  return world
}

test('a service that stops answering is reported once, then once more when it is back', async () => {
  const world = setUp()
  await world.minutes(2)
  world.broken.add('mail')
  await world.minutes(MISSES - 1)
  assert.deepEqual(world.told, [])
  await world.minutes(30)
  assert.deepEqual(world.told, [{ title: 'Mail is down', body: 'It has not answered since 10:02 UTC.' }])
  world.broken.clear()
  await world.minutes(5)
  assert.equal(world.told.length, 2)
  assert.equal(world.told[1].title, 'Mail is back')
  assert.match(world.told[1].body, /32 minutes/)
})

test('one missed check says nothing', async () => {
  const world = setUp()
  world.broken.add('mail')
  await world.minutes(1)
  world.broken.clear()
  await world.minutes(5)
  assert.deepEqual(world.told, [])
})

test('an alert that could not be sent is tried again', async () => {
  const world = setUp()
  world.broken.add('mail')
  world.works = false
  await world.minutes(5)
  world.works = true
  await world.minutes(2)
  assert.equal(world.told.length, 1)
})

test('a jump in a count is reported once an hour, and a restart is not a jump', async () => {
  const sign = { service: 'Mail', count: (health) => health.forged, most: 5, title: 'Forged' }
  const world = setUp({ signs: [sign] })
  world.health = { forged: 400 }
  await world.minutes(3)
  assert.deepEqual(world.told, [])
  world.health = { forged: 0 }
  await world.minutes(2)
  assert.deepEqual(world.told, [])
  world.health = { forged: 6 }
  await world.minutes(1)
  assert.deepEqual(world.told, [{ title: 'Forged', body: '6 in the last ten minutes, at Mail.' }])
  world.health = { forged: 60 }
  await world.minutes(20)
  assert.equal(world.told.length, 1)
  world.now += QUIET
  await world.minutes(1)
  world.health = { forged: 90 }
  await world.minutes(1)
  assert.equal(world.told.length, 2)
})

test('a day has a limit', async () => {
  const world = setUp()
  for (let i = 0; i < 40; i += 1) {
    world.broken.add('mail')
    await world.minutes(MISSES)
    world.broken.clear()
    await world.minutes(1)
  }
  assert.equal(world.told.length, MOST_A_DAY)
})

test('nothing is set up until the server says where alerts go', () => {
  assert.equal(senders({}).length, 0)
  assert.equal(senders({ ALERT_EMAIL: 'owner@example.com' }).length, 0)
  assert.equal(senders({ ALERT_USERNAME: 'owner', ALERT_SECRET: 'short' }).length, 0)
})

test('it sends an email from the reserved address and a push, and one working is enough', async () => {
  const calls = []
  const load = async (url, options) => {
    calls.push({ url, body: JSON.parse(options.body), auth: options.headers.Authorization })
    return { ok: !url.includes('push') }
  }
  const ways = senders({
    ALERT_EMAIL: 'owner@example.com', MAIL_SEND_URL: 'https://send.example', MAIL_SEND_SECRET: 'mail-secret',
    ALERT_USERNAME: 'owner', ALERT_SECRET: 's'.repeat(32),
  }, load)
  assert.equal(ways.length, 2)
  assert.equal(await teller(ways)({ title: 'Mail is down', body: 'It has not answered.' }), true)
  assert.equal(calls[0].body.from, 'security@usetotality.com')
  assert.deepEqual(calls[0].body.to, ['owner@example.com'])
  assert.equal(calls[1].url, 'http://push:8080/push/alert')
  assert.equal(await teller([])({ title: 'x', body: 'y' }), false)
  assert.equal(Object.keys(SERVICES).length, 8)
})

test('a missing backup matters only after the first run, and recovery is reported once', async () => {
  const world = setUp()
  await world.minutes(3)
  world.backup = { ok: true, at: new Date(world.now).toISOString() }
  await world.minutes(2)
  assert.deepEqual(world.told, [])
  world.backup = undefined
  await world.minutes(3)
  world.backup = { ok: true, at: new Date(world.now).toISOString() }
  await world.minutes(3)
  assert.deepEqual(world.told.map((note) => note.title), ['Check backups', 'Backups are back'])
})

test('a failed backup retries delivery and never forwards details', async () => {
  const world = setUp()
  world.backup = { ok: false, why: 'private detail' }
  world.works = false
  await world.minutes(2)
  world.works = true
  await world.minutes(3)
  assert.equal(world.told.length, 1)
  assert.doesNotMatch(world.told[0].body, /private/)
})

test('a good backup becomes overdue after 26 hours', async () => {
  const world = setUp()
  world.backup = { ok: true, at: new Date(world.now - 26 * 60 * MINUTE).toISOString() }
  await world.minutes(1)
  assert.deepEqual(world.told, [])
  await world.minutes(3)
  assert.equal(world.told.length, 1)
})

test('a full disk is told once, once more when there is room, and again only after that', async () => {
  const world = setUp()
  world.disk = DISK_FULL - 1
  await world.minutes(3)
  assert.deepEqual(world.told, [])
  world.disk = DISK_FULL
  await world.minutes(1)
  assert.deepEqual(world.told, [{ title: 'The disk is filling up', body: "80% of the server's disk is used." }])
  // Higher, unmeasured, or just under the line: nothing more.
  for (const used of [95, undefined, NaN, DISK_FULL - 1, DISK_FULL, DISK_CLEAR]) {
    world.disk = used
    await world.minutes(90)
  }
  assert.equal(world.told.length, 1)
  world.disk = DISK_CLEAR - 1
  await world.minutes(3)
  assert.deepEqual(world.told.map((alert) => alert.title), ['The disk is filling up', 'The disk has room again'])
  world.disk = 90
  await world.minutes(3)
  assert.equal(world.told.length, 3)
})

test('a disk note that could not be sent is tried again', async () => {
  const world = setUp()
  world.disk = 85
  world.works = false
  await world.minutes(2)
  world.works = true
  await world.minutes(2)
  assert.equal(world.told.length, 1)
})

test('a count that stays high is one incident, however long it lasts', async () => {
  const sign = { service: 'Mail', count: (health) => health.forged, most: 5, title: 'Forged' }
  const world = setUp({ signs: [sign] })
  let forged = 0
  for (let minute = 0; minute < 3 * QUIET / MINUTE; minute += 1) {
    world.health = { forged: forged += 2 }
    await world.minutes(1)
  }
  assert.equal(world.told.length, 1)
})

test('disk use is a percentage, or nothing when it cannot be measured', async () => {
  assert.equal(await diskUsed('/x', async () => ({ blocks: 1000, bfree: 250, bavail: 200 })), 79)
  assert.equal(await diskUsed('/x', async () => { throw new Error('no such folder') }), undefined)
})
