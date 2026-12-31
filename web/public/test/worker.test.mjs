// The homepage Worker serves only the site's own files and never touches the server's paths.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import worker, { ORIGIN, PATHS } from '../worker/worker.mjs';

const calls = [];
globalThis.fetch = async (url, init) => { calls.push([url, init]); return new Response('ok', { status: 200, headers: { 'content-security-policy': "default-src 'none'", 'set-cookie': 'x=1' } }); };

test('serves the site paths from Pages, path only', async () => {
  calls.length = 0;
  const r = await worker.fetch(new Request('https://usetotality.com/main.js?x=1', { headers: { cookie: 'a=b' } }));
  assert.equal(r.status, 200);
  assert.equal(calls[0][0], ORIGIN + '/main.js');
  assert.equal(calls[0][1].headers, undefined);
  assert.equal(r.headers.get('set-cookie'), null);
  assert.ok(r.headers.get('content-security-policy'));
});

test('never proxies the server paths', async () => {
  calls.length = 0;
  for (const p of ['/art/missing.svg', '/art/../privacy', '/art/', '/privacy', '/.well-known/matrix/server', '/mail/arrive', '/web/search', '/@mckay', '/blobs/usage', '/fonts/../mail/arrive', '/index.html']) {
    const r = await worker.fetch(new Request('https://usetotality.com' + p));
    assert.equal(r.status, 404, p);
  }
  assert.equal(calls.length, 0);
});

test('rejects writes', async () => {
  const r = await worker.fetch(new Request('https://usetotality.com/', { method: 'POST', body: 'x' }));
  assert.equal(r.status, 405);
});

test('every site file is allowed', () => {
  for (const p of ['/', '/styles.css', '/main.js', '/engine.js', '/statue.bin.gz', '/favicon.svg', '/fonts/Geist-Variable.woff2', '/fonts/GeistMono-Variable.woff2', '/fonts/GeistSerif-Regular.ttf']) assert.ok(PATHS.has(p), p);
  const config = readFileSync(new URL('../worker/wrangler.toml', import.meta.url), 'utf8');
  for (const p of ['/engine.js', '/statue.bin.gz']) assert.ok(config.includes(`"usetotality.com${p}"`), p);
});

test('the art route proxies only the checked-in SVG files', async () => {
  const config = readFileSync(new URL('../worker/wrangler.toml', import.meta.url), 'utf8');
  assert.ok(config.includes('pattern = "usetotality.com/art/*"'));
  const files = readdirSync(new URL('../site/art/', import.meta.url)).map(f => '/art/' + f);
  assert.deepEqual([...PATHS].filter(p => p.startsWith('/art/')).sort(), files.sort());
  for (const path of files) {
    const response = await worker.fetch(new Request('https://usetotality.com' + path + '?preview'));
    assert.equal(response.status, 200);
    assert.equal(calls.at(-1)[0], ORIGIN + path);
  }
});
