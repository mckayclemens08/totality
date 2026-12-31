import test from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { execFileSync, spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { fileURLToPath } from 'node:url'

const dump = 'PGDMP account data for the test'

function setup(t) {
  const root = mkdtempSync(tmpdir() + '/totality-')
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const nights = root + '/backups/nights'
  const night = nights + '/' + new Date().toISOString().slice(0, 10)
  const mkdir = (name) => mkdirSync(root + '/' + name, { recursive: true })
  const write = (name, value) => writeFileSync(root + '/' + name, value, { mode: 0o700 })
  for (const dir of ['bin', 'backups/status', 'backups/nights', 'backups/matrix/meta']) mkdir(dir)
  for (const dir of ['data/media', 'blobs-data', 'mailboxes', 'social-media-data', 'profiles', 'push-data',
    'matrix-guard-data', 'secrets', 'cloudflared']) {
    mkdir(dir)
    write(dir + '/file', 'abc')
  }
  for (const file of ['.env', 'compose.yml', 'tuwunel.toml', 'cloudflared.yml']) write(file, 'abc')
  write('backups/matrix/meta/9', '')
  mkdir('config')
  const password = randomUUID()
  write('config/db.env', `PGHOST=localhost
PGPORT=5432
PGUSER=reader
PGDATABASE=test
PGPASSWORD=${password}
`)
  write('config/supabase-ca.pem', '')
  execFileSync('openssl', ['req', '-new', '-x509', '-newkey', 'rsa:2048', '-nodes',
    '-subj', '/CN=test', '-days', '1', '-keyout', 'key.pem', '-out', 'config/public.pem'],
    { cwd: root, stdio: 'pipe' })
  write('bin/timeout', '#!/bin/sh\nshift\nexec "$@"\n')
  write('docker.args', '')
  write('bin/docker', `#!/bin/sh
printf '%s\\n' "$@" >> "$TOTALITY_ROOT/docker.args"
if [ "$1" = run ]; then
  case " $* " in *" pg_dump "*) ;; *) exit 2 ;; esac
  [ -n "$PGPASSWORD" ] || exit 1
  printf '%s' '${dump}'
  if [ "$DUMP_FAIL" = yes ]; then
    echo "$PGPASSWORD" >&2
    exit 1
  fi
  exit 0
fi
[ "$*" = 'kill --signal=USR2 totality-tuwunel-1' ] || exit 2
touch "$TOTALITY_ROOT/called"
[ "$NEXT" != fail ] || exit 1
touch "$TOTALITY_ROOT/backups/matrix/meta/$NEXT"
`)
  write('bin/df', '#!/bin/sh\necho "disk 0 0 $FREE 0 /"\n')
  if (process.platform === 'darwin') write('bin/flock', '#!/bin/sh\nexit 0\n')
  function run(options = {}, expected = 0) {
    const result = spawnSync('bash', [fileURLToPath(new URL('./backup.sh', import.meta.url))], {
      env: { PATH: root + '/bin:' + process.env.PATH, TOTALITY_ROOT: root, BACKUP_TIMEOUT: '0',
        BACKUP_SECRETS: root + '/config', FREE: '35000000', NEXT: '10', ...options }, encoding: 'utf8', timeout: 10000,
    })
    const path = root + '/backups/status/status.json'
    const args = readFileSync(root + '/docker.args', 'utf8')
    for (const output of [result.stdout, result.stderr, args]) assert.ok(!output.includes(password))
    for (const name of readdirSync(root + '/backups/status')) {
      assert.ok(!readFileSync(root + '/backups/status/' + name).includes(password))
    }
    const status = JSON.parse(readFileSync(path))
    assert.equal(result.status, expected, JSON.stringify(status))
    assert.equal(result.stdout + result.stderr, '')
    assert.equal(statSync(path).mode & 0o777, 0o644)
    assert.ok(Number.isFinite(Date.parse(status.at)))
    assert.equal(status.ok, expected === 0)
    return status
  }
  return { root, nights, night, run, write, mkdir }
}

test('one complete night links immutable files and copies mutable files', (t) => {
  const { root, night, run } = setup(t)
  const status = run()
  const sealed = readFileSync(night + '/accounts.cms')
  assert.ok(sealed.length > 0)
  assert.ok(!sealed.includes(dump))
  const opened = execFileSync('openssl', ['cms', '-decrypt', '-binary', '-inform', 'DER',
    '-inkey', root + '/key.pem'], { input: sealed })
  assert.deepEqual(opened, Buffer.from(dump))
  assert.deepEqual(status, { ok: true, at: status.at, matrix: 10, files: 15, bytes: 42 + sealed.length })
  assert.equal(readFileSync(night + '/matrix-number', 'utf8'), '10\n')
  for (const path of ['data/media/file', 'blobs-data/file', 'mailboxes/file', 'social-media-data/file']) {
    assert.equal(statSync(root + '/' + path).ino, statSync(night + '/' + path).ino)
  }
  for (const path of ['profiles/file', '.env', 'secrets/file', 'push-data/file']) {
    assert.notEqual(statSync(root + '/' + path).ino, statSync(night + '/' + path).ino)
  }
})

for (const failure of ['dump fails', 'db.env is missing']) {
  test(`the night and Matrix copy survive when ${failure}`, (t) => {
    const { root, night, run } = setup(t)
    if (failure === 'db.env is missing') rmSync(root + '/config/db.env')
    const status = run(failure === 'dump fails' ? { DUMP_FAIL: 'yes' } : {}, 1)
    assert.deepEqual(status, { ok: false, at: status.at, why: 'Account database copy failed' })
    assert.ok(!readdirSync(night).includes('accounts.cms'))
    assert.equal(readFileSync(night + '/profiles/file', 'utf8'), 'abc')
    assert.equal(readFileSync(night + '/matrix-number', 'utf8'), '10\n')
    assert.ok(statSync(root + '/backups/matrix/meta/10').isFile())
  })
}

test('an old number and temporary metadata do not count', (t) => {
  assert.match(setup(t).run({ NEXT: '10.tmp' }, 1).why, /timed out/)
})

test('low space stops before signalling', (t) => {
  const { root, run } = setup(t)
  assert.match(run({ FREE: '100' }, 1).why, /space/)
  assert.ok(!readdirSync(root).includes('called'))
})

test('rotation leaves unrelated directories, files and links alone', (t) => {
  const { root, mkdir, nights, night, run, write } = setup(t)
  const dates = Array.from({ length: 9 }, (_, i) => '2000-01-0' + (i + 1))
  for (const name of [...dates, 'keep', '2000-01-01.partial']) mkdir('backups/nights/' + name)
  symlinkSync(root + '/profiles', nights + '/1990-01-01')
  write('backups/nights/1990-01-02', '')
  run()
  assert.deepEqual(readdirSync(nights).sort(), ['1990-01-01', '1990-01-02', 'keep',
    ...dates.slice(-6), night.slice(-10)].sort())
  assert.equal(readFileSync(root + '/profiles/file', 'utf8'), 'abc')
})

test('a rerun replaces the day only after a successful copy', (t) => {
  const { root, nights, night, run, write } = setup(t)
  run()
  rmSync(root + '/.env')
  assert.equal(run({ NEXT: '11' }, 1).why, 'Snapshot copy failed')
  assert.equal(readFileSync(night + '/.env', 'utf8'), 'abc')
  write('.env', 'new')
  assert.equal(run({ NEXT: '12' }).matrix, 12)
  assert.deepEqual(readdirSync(nights), [night.slice(-10)])
  assert.equal(readFileSync(night + '/.env', 'utf8'), 'new')
})

test('signal failure publishes a short reason', (t) => {
  assert.equal(setup(t).run({ NEXT: 'fail' }, 1).why, 'Matrix signal failed')
})

test('one transient copy failure is retried', (t) => {
  const { write, run } = setup(t)
  write('bin/cp', `#!/bin/sh
if mkdir "$TOTALITY_ROOT/first" 2>/dev/null; then exit 1; fi
exec /bin/cp "$@"
`)
  run()
})

test('verification mounts only scratch copies and rejects restore errors and changed media counts', (t) => {
  const { root, write, run } = setup(t)
  const compose = readFileSync(new URL('../compose.yml', import.meta.url), 'utf8')
  write('compose.yml', compose)
  run()
  // The fixture has no root privileges. Keep the real copy and count operations.
  write('bin/install', `#!/bin/sh
if [ "$1" = -d ]; then mkdir "$8"; else cp "$3" "$4"; fi
`)
  if (process.platform === 'darwin') write('bin/find', `#!/bin/sh
/usr/bin/find "$1" -type f -exec printf . \\;
`)
  write('bin/docker', `#!/bin/bash
set -eu
case "$1" in
  create)
    [[ $* == *"--network none --user 1000:1000"* && $* == *"--restore-backup --maintenance" ]]
    mounts=0
    while (( $# )); do
      if [[ $1 == -v ]]; then
        [[ $2 == "$TOTALITY_ROOT/backups/.verify."* ]]
        case "$2" in
          *:/var/lib/tuwunel) data=\${2%:*}; echo manifest > "$data/CURRENT"; touch "$data/1.sst" ;;
          *:/backups) test -f "\${2%:*}/meta/10" ;;
          *:/etc/tuwunel.toml:ro) test -f "\${2%%:*}" ;;
          *) exit 1 ;;
        esac
        mounts=$((mounts+1))
      fi
      shift
    done
    [[ $mounts == 3 ]]
    echo scratch ;;
  start) test "$2" = scratch ;;
  logs) echo "Restored backup. Opened database. $LOG" ;;
  inspect) echo running:0 ;;
  rm) test "$*" = 'rm -f scratch'; echo removed >> "$TOTALITY_ROOT/cleanup" ;;
  *) exit 1 ;;
esac
`)
  function verify(log, expected) {
    const result = spawnSync('bash', [fileURLToPath(new URL('./verify.sh', import.meta.url))], {
      env: { PATH: root + '/bin:' + process.env.PATH, TOTALITY_ROOT: root, LOG: log },
      encoding: 'utf8', timeout: 5000,
    })
    assert.equal(result.stdout, expected + '\n')
    assert.equal(result.status, expected === 'PASS' ? 0 : 1)
    assert.ok(!readdirSync(root + '/backups').some((name) => name.startsWith('.verify.')))
  }
  verify('', 'PASS')
  verify('ERROR', 'FAIL')
  write('data/media/extra', 'abc')
  verify('', 'FAIL')
  assert.equal(readFileSync(root + '/cleanup', 'utf8'), 'removed\n'.repeat(3))
})

// A restore on made-up data, the way the README copies a night back.
test('a restore with one file missing or changed is reported as failed', (t) => {
  const { root, night, run, write } = setup(t)
  run()
  const restored = root + '/restored'
  const check = () => spawnSync('bash', [fileURLToPath(new URL('./check-restore.sh', import.meta.url)), night, restored],
    { encoding: 'utf8', timeout: 10000 })
  const restore = () => { rmSync(restored, { recursive: true, force: true }); cpSync(night, restored, { recursive: true }) }
  restore()
  assert.equal(check().stdout, 'PASS: 13 files\n')
  for (const path of ['data/media/file', 'mailboxes/file', '.env']) {
    restore()
    rmSync(restored + '/' + path)
    assert.equal(check().stdout, 'FAIL: 13 files, 1 missing, 0 changed\n')
    assert.equal(check().status, 1)
  }
  restore()
  writeFileSync(restored + '/profiles/file', 'abd')
  assert.equal(check().stdout, 'FAIL: 13 files, 0 missing, 1 changed\n')
  // Lost from the night itself, so night and restore agree and only the record can tell.
  restore()
  rmSync(restored + '/push-data/file')
  rmSync(night + '/push-data/file')
  assert.equal(check().status, 1)
  restore()
  rmSync(night + '/manifest')
  assert.match(check().stdout, /^FAIL/)
})

test('the account copy passes only when every table and row came back', (t) => {
  const { root, night, run, write } = setup(t)
  run()
  const live = 'auth.users 2\npublic.notes 3\n'
  write('live.txt', live)
  write('bin/ssh', `#!/bin/sh
for last; do :; done
case "$last" in
  *accounts.cms*) cat "$NIGHT/accounts.cms" ;;
  *pg_restore*) cat >"$TOTALITY_ROOT/opened" ;;
  *psql*) cat >/dev/null; printf '%s' "$COUNTS" ;;
esac
`)
  const check = (counts, extra = { LIVE_COUNTS: root + '/live.txt' }) => spawnSync('bash',
    [fileURLToPath(new URL('./check-accounts.sh', import.meta.url))], {
      env: { PATH: root + '/bin:' + process.env.PATH, HOME: root, TOTALITY_ROOT: root, TOTALITY_SERVER: 'test',
        BACKUP_KEY: root + '/key.pem', NIGHT: night, COUNTS: counts, ...extra }, encoding: 'utf8', timeout: 10000,
    })
  const good = check(live)
  assert.match(good.stdout, /PASS: 2 tables/)
  assert.equal(good.status, 0)
  assert.equal(readFileSync(root + '/opened', 'utf8'), dump)
  for (const [counts, said] of [['auth.users 2\n', '1 missing, 0 with'], ['auth.users 2\npublic.notes 2\n', '0 missing, 1 with'], ['', '2 missing']]) {
    const result = check(counts)
    assert.equal(result.status, 1)
    assert.ok(result.stdout.includes(said), result.stdout)
  }
  assert.match(check(live, {}).stdout, /FAIL: not compared/)
})
