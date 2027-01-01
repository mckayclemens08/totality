// Tells the owner when a service stops answering, or when something looks like an attack (decision B8).
//
// It asks each service's own health check once a minute, over the private network, and reads the counts
// the push gateway and the Matrix guard keep. Those counts hold no names, addresses, tokens or rooms, so
// an alert can't either. It sends a push through the push service and an email through the mail Worker.
//
// Alerts are off until ALERT_EMAIL or ALERT_USERNAME is set in the server's .env, which is the only place
// either one is kept.
//
// It's also the timer for account deletion: once an hour it asks the delete-account function to remove the
// accounts whose seven days are over, if ACCOUNT_DELETION_CRON_SECRET is set (README.md). The database
// decides who is due; reports send no identity and alerts carry only counts.
//
// It logs nothing. The mail Worker also checks the server from outside, because this can't
// say anything while the whole machine is off.

import { readFile, statfs } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'

const MINUTE = 60_000
/** Checks in a row a service has to miss before anyone is told, so one slow answer isn't an outage. */
export const MISSES = 3
/** How long one problem stays quiet after it has been reported. */
export const QUIET = 60 * MINUTE
/** The most alerts in a day, whatever goes wrong. "Back up" notes count. */
export const MOST_A_DAY = 30

export const SERVICES = {
  // Asked through the guard, because no other container may reach the Matrix server itself.
  Messages: 'http://matrix-guard:8080/_matrix/client/versions',
  'Message guard': 'http://matrix-guard:8080/guard/health',
  Search: 'http://gateway:8080/web/health',
  Mail: 'http://mail:8080/mail/health',
  Profiles: 'http://profile:8080/profile/health',
  'File storage': 'http://blobs:8080/blobs/health',
  'Social media files': 'http://social-media:8080/social/media/health',
  Push: 'http://push:8080/push/health',
}

/** Counts that should stay near zero, and how many in ten minutes is worth saying something about. */
export const SIGNS = [
  { service: 'Push', count: (health) => health?.matrix?.forged, most: 5, title: 'Forged push requests' },
  { service: 'Message guard', count: (health) => health?.limited, most: 200, title: 'Many requests over the invite limit' },
  { service: 'Message guard', count: (health) => health?.refused, most: 500, title: 'Many refused message requests' },
]
const WINDOW = 10 * MINUTE

/** How full the disk gets before the owner is told. It has to fall under DISK_CLEAR to count as over, so a
 *  disk sitting at the line doesn't send a pair of notes every few minutes. */
export const DISK_FULL = 80
export const DISK_CLEAR = 78

/** Percent of the disk in use, counted as `df` does, or undefined when it can't be measured. Every store
 *  is on the one disk that holds the backup status. This is the disk's room, not anyone's own limit. */
export async function diskUsed(path = '/backup-status', stat = statfs) {
  try {
    const disk = await stat(path)
    const used = disk.blocks - disk.bfree
    return Math.ceil(used * 100 / (used + disk.bavail))
  } catch {
    return undefined
  }
}

async function backupStatus() {
  try {
    return JSON.parse(await readFile('/backup-status/status.json', 'utf8')) ?? {}
  } catch (error) {
    return error.code === 'ENOENT' ? undefined : {}
  }
}

export class Watch {
  /** `check(url)` returns the health answer (an object, or null for plain text) and throws when a service
   *  isn't well. `tell({ title, body })` returns true once at least one way of sending worked. */
  constructor({ services = SERVICES, signs = SIGNS, check, tell, clock = Date.now, backup = backupStatus, disk = diskUsed }) {
    Object.assign(this, { services, signs, check, tell, clock, backup, disk })
    this.down = new Map()
    this.told = new Map()
    // Counts that were reported and haven't come down yet.
    this.high = new Set()
    this.seen = new Map()
    this.day = { start: 0, count: 0 }
  }

  async round() {
    await Promise.all(Object.entries(this.services).map(async ([name, url]) => {
      let health
      try {
        health = await this.check(url)
      } catch {
        return this.missed(name)
      }
      await this.answered(name)
      for (const sign of this.signs) if (sign.service === name) await this.read(sign, sign.count(health))
    }))
    await this.checkBackup()
    await this.checkDisk()
  }

  async checkDisk() {
    const used = await this.disk()
    if (!Number.isFinite(used)) return
    // Numbers only. A note that couldn't be sent is tried again next minute.
    const body = `${used}% of the server's disk is used.`
    if (!this.diskFull) {
      if (used >= DISK_FULL) this.diskFull = await this.say('The disk is filling up', body)
    } else if (used < DISK_CLEAR && await this.say('The disk has room again', body)) {
      this.diskFull = false
    }
  }

  async checkBackup() {
    const status = await this.backup()
    // Stay quiet until the first run. After that a missing file matters too.
    if (status === undefined && !this.hadBackup) return
    this.hadBackup = true
    const age = this.clock() - Date.parse(status?.at)
    if (status?.ok === true && age >= 0 && age <= 26 * 60 * MINUTE) {
      if (this.backupTold && await this.say('Backups are back', 'The nightly backup succeeded.')) this.backupTold = false
    } else if (!this.backupTold) {
      this.backupTold = await this.say('Check backups', 'The nightly backup failed or is overdue.')
    }
  }

  async missed(name) {
    const state = this.down.get(name) ?? { misses: 0, since: this.clock(), told: false }
    state.misses += 1
    this.down.set(name, state)
    if (state.misses < MISSES || state.told) return
    // Only a sent alert counts as told, so a failed one is tried again next minute.
    state.told = await this.say(`${name} is down`, `It has not answered since ${when(state.since)}.`)
  }

  async answered(name) {
    const state = this.down.get(name)
    if (!state) return
    if (state.told && !await this.say(`${name} is back`, `It was down for ${howLong(this.clock() - state.since)}.`)) return
    this.down.delete(name)
  }

  async read(sign, value) {
    if (!Number.isFinite(value)) return
    const now = this.clock()
    // A restart starts the service's count again from zero.
    const kept = (this.seen.get(sign.title) ?? []).filter((point) => point.at >= now - WINDOW && point.value <= value)
    kept.push({ at: now, value })
    this.seen.set(sign.title, kept)
    const more = value - kept[0].value
    // One note for each time it rises. It can't say so again until it has come down and gone up anew.
    if (more < sign.most) return void this.high.delete(sign.title)
    if (this.high.has(sign.title) || now - (this.told.get(sign.title) ?? -Infinity) < QUIET) return
    if (!await this.say(sign.title, `${more} in the last ten minutes, at ${sign.service}.`)) return
    this.high.add(sign.title)
    this.told.set(sign.title, now)
  }

  async say(title, body) {
    const now = this.clock()
    if (now - this.day.start >= 24 * 60 * MINUTE) this.day = { start: now, count: 0 }
    // Past the day's limit it counts as said, so nothing piles up to be sent tomorrow.
    if (this.day.count >= MOST_A_DAY) return true
    // Counted before it's sent: two services can fail in the same round.
    const day = this.day
    day.count += 1
    let sent = false
    try {
      sent = Boolean(await this.tell({ title, body }))
    } catch {}
    if (!sent) day.count -= 1
    return sent
  }
}

const when = (at) => `${new Date(at).toISOString().slice(11, 16)} UTC`

function howLong(ms) {
  const minutes = Math.max(1, Math.round(ms / MINUTE))
  if (minutes < 60) return minutes === 1 ? '1 minute' : `${minutes} minutes`
  const hours = Math.round(minutes / 60)
  return hours === 1 ? 'about an hour' : `about ${hours} hours`
}

const HOUR = 60 * MINUTE
const DAY = 24 * HOUR

/** Fixed Docker destinations only. Require an acknowledgement for exactly this store and identity. */
export async function privateStep(job, secret, load = fetch) {
  if (!secret || secret.length < 32) return false
  const { ownerId: account, mxid, username, step } = job
  if (!account || !mxid || !username) return false
  const routes = new Map([
    ['ownership', ['matrix-guard', '/internal/account-deletion/owned-groups/', 'matrix', 'mxid', mxid, 'GET']],
    ['matrix_account', ['matrix-guard', '/internal/account-deletion/deactivate/', 'matrix', 'mxid', mxid, 'POST']],
    ['sealed_files', ['blobs', '/blobs/admin/accounts/', 'blobs', 'account', account]],
    ['social_media', ['social-media', '/social/media/admin/accounts/', 'social_media', 'account', account]],
    ['mailbox', ['mail', '/mail/admin/mailboxes/', 'mailbox', 'account', account]],
    ['profile_and_photo', ['profile', '/profile/admin/cards/', 'profile', 'username', username.toLowerCase()]],
    ['push_tokens', ['push', '/push/admin/accounts/', 'push_tokens', 'account', account]],
  ])
  if (!routes.has(step)) return false
  const [host, path, store, field, identity, method = 'DELETE'] = routes.get(step)
  try {
    const reply = await load(`http://${host}:8080${path}${encodeURIComponent(identity)}`, {
      method, headers: { Authorization: `Bearer ${secret}` }, redirect: 'error', signal: AbortSignal.timeout(60000),
    })
    if (!reply.ok) return false
    const ack = await reply.json()
    if (ack.store !== store || ack[field] !== identity) return false
    return step === 'ownership'
      ? ack.ok === true && Array.isArray(ack.owned) && ack.owned.length === 0
      : ack.deleted === true
  } catch { return false }
}

/** Calls the account deletion worker once an hour. `say(title, body)` returns true once the owner was told. */
export class DeletionTimer {
  constructor({ url, secret, privateSecret, say, load = fetch, clock = Date.now, wait = 3 * MINUTE }) {
    Object.assign(this, { url, secret, privateSecret, say, load, clock, wait })
    this.started = -Infinity
    this.worked = clock()
    this.overdue = 0
  }

  /** Called every minute. One call at a time; after a failure the next one is an hour on, as usual. */
  async tick() {
    if (this.busy) return
    this.busy = true
    try {
      if (this.clock() - this.started >= HOUR) await this.run()
      await this.report()
    } finally {
      this.busy = false
    }
  }

  async run() {
    this.started = this.clock()
    try {
      const post = async body => {
        const reply = await this.load(this.url, {
          method: 'POST', headers: { Authorization: `Bearer ${this.secret}`, 'Content-Type': 'application/json' },
          body: JSON.stringify(body), redirect: 'error', signal: AbortSignal.timeout(this.wait),
        })
        if (!reply.ok) throw new Error('worker unavailable')
        return reply.json()
      }
      for (let count = 0; count < 25; count++) {
        let { overdue, job } = await post({ action: 'run_due' })
        if (!Number.isInteger(overdue) || overdue < 0) return
        this.overdue = overdue
        if (!job) break
        const { claim, ownerId, mxid, username } = job
        const seen = new Set()
        while (job?.step) {
          if (!claim || job.claim !== claim || job.ownerId !== ownerId || job.mxid !== mxid ||
              job.username !== username || seen.has(job.step) || seen.size >= 7) return
          seen.add(job.step)
          const ok = await privateStep(job, this.privateSecret, this.load)
          job = await post({ action: 'report', claim, step: job.step, ok })
        }
        if (!job?.failed && !job?.deleted) return
      }
      this.worked = this.clock()
    } catch {}
  }

  // A note that couldn't be sent is tried again next minute.
  async report() {
    const quiet = this.clock() - this.worked >= DAY
    if (quiet !== Boolean(this.toldQuiet)) {
      const sent = quiet
        ? await this.say('Account deletions are not running', 'The worker has not answered properly for a day.')
        : await this.say('Account deletions are running again', 'The worker answered.')
      if (sent) this.toldQuiet = quiet
    }
    if (this.overdue > 0 !== Boolean(this.toldOverdue)) {
      const sent = this.overdue > 0
        ? await this.say('Account deletions are overdue', `${this.overdue} more than a day past due.`)
        : await this.say('No account deletion is overdue', 'The overdue ones are over.')
      if (sent) this.toldOverdue = this.overdue > 0
    }
  }
}

/** The timer, or nothing when it isn't set up: no secret (or a short one), or no https address. */
export function deletionTimer(env, say, load = fetch) {
  const { SUPABASE_URL, ACCOUNT_DELETION_CRON_SECRET: secret } = env
  if (!secret || secret.length < 32 || !SUPABASE_URL?.startsWith('https://')) return undefined
  return new DeletionTimer({ url: `${SUPABASE_URL.replace(/\/$/, '')}/functions/v1/delete-account`, secret, privateSecret: env.ACCOUNT_DELETION_SECRET, say, load })
}

/** The ways of telling the owner that are set up. Each is tried, and one working is enough. */
export function senders(env, load = fetch) {
  const ways = []
  const { ALERT_EMAIL, ALERT_USERNAME, ALERT_SECRET, MAIL_SEND_URL, MAIL_SEND_SECRET } = env
  const post = async (url, secret, body) => {
    const reply = await load(url, {
      method: 'POST',
      headers: { Authorization: `Bearer ${secret}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(20_000),
    })
    if (!reply.ok) throw new Error('not sent')
  }
  if (ALERT_EMAIL && MAIL_SEND_URL && MAIL_SEND_SECRET) {
    // `security` is a reserved username, so nobody can have this address.
    ways.push(({ title, body }) => post(MAIL_SEND_URL, MAIL_SEND_SECRET, {
      from: 'security@usetotality.com', to: [ALERT_EMAIL], cc: [], bcc: [], subject: `Totality: ${title}`, text: `${title}. ${body}\n`,
    }))
  }
  if (ALERT_USERNAME && ALERT_SECRET && ALERT_SECRET.length >= 32) {
    ways.push(({ title, body }) => post('http://push:8080/push/alert', ALERT_SECRET, { username: ALERT_USERNAME, title, body }))
  }
  return ways
}

export function teller(ways) {
  return async (alert) => (await Promise.allSettled(ways.map((way) => way(alert)))).some((sent) => sent.status === 'fulfilled')
}

export async function checkHealth(url, load = fetch) {
  const reply = await load(url, { signal: AbortSignal.timeout(8_000) })
  if (!reply.ok) throw new Error('not well')
  const text = await reply.text()
  try {
    return JSON.parse(text)
  } catch {
    return null
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const ways = senders(process.env)
  if (process.argv.includes('--test')) {
    // One of each, so the owner can see both arrive: docker compose run --rm alerts node /app/alerts.mjs --test
    const sent = await Promise.allSettled(ways.map((way) => way({ title: 'Test alert', body: 'Alerts are working.' })))
    console.log(`${sent.filter((one) => one.status === 'fulfilled').length} of ${ways.length} ways worked`)
    process.exit(ways.length && sent.every((one) => one.status === 'fulfilled') ? 0 : 1)
  }
  const watch = new Watch({ check: checkHealth, tell: teller(ways) })
  // With nowhere to send, it stays up and does nothing, so the rest of the server isn't held back.
  setInterval(() => { if (ways.length) watch.round().catch(() => {}) }, MINUTE)
  // The timer runs whether or not alerts are set up.
  const deletions = deletionTimer(process.env, (title, body) => watch.say(title, body))
  if (deletions) setInterval(() => { deletions.tick().catch(() => {}) }, MINUTE)
}
