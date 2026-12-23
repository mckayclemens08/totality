import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';

const siteDir = new URL('../site/', import.meta.url);
const read = (file) => readFileSync(new URL(file, siteDir), 'utf8');

const gHtml = read('g.html');
const indexHtml = read('index.html');
const headers = read('_headers');
const aasaRaw = read('.well-known/apple-app-site-association');

test('fallback pages are script-free, style-free, redirect-free, and load nothing', () => {
  for (const [name, html] of [['g.html', gHtml], ['index.html', indexHtml]]) {
    assert.doesNotMatch(html, /<script\b/i, `${name} has no script`);
    assert.doesNotMatch(html, /<style\b/i, `${name} has no style tag`);
    assert.doesNotMatch(html, /\sstyle=/i, `${name} has no inline style`);
    assert.doesNotMatch(html, /\son[a-z]+=/i, `${name} has no event handlers`);
    assert.doesNotMatch(html, /http-equiv\s*=\s*["']?refresh/i, `${name} has no meta refresh`);
    assert.doesNotMatch(html, /https?:\/\//i, `${name} has no external URLs`);
    assert.match(html, /<meta name="referrer" content="no-referrer">/i, `${name} sets no-referrer`);
    assert.match(html, /iPhone with Totality/i, `${name} tells people to open on an iPhone with Totality`);
  }
  assert.equal(existsSync(new URL('_redirects', siteDir)), false, 'no Cloudflare Pages _redirects file');
});

test('headers enforce default-src none, no-store, no-referrer, and AASA content-type', () => {
  const csp = headers.match(/Content-Security-Policy:\s*(.+)/)?.[1] ?? '';
  assert.ok(csp.includes("default-src 'none'"), 'default-src none');
  assert.ok(csp.includes("base-uri 'none'"), 'base-uri none');
  assert.ok(csp.includes("form-action 'none'"), 'form-action none');
  assert.ok(csp.includes("frame-ancestors 'none'"), 'frame-ancestors none');
  assert.doesNotMatch(csp, /script-src|unsafe|https?:|\*/);
  assert.match(headers, /Cache-Control:\s*no-store/);
  assert.match(headers, /Referrer-Policy:\s*no-referrer/);
  assert.match(headers, /X-Content-Type-Options:\s*nosniff/);
  assert.match(headers, /X-Frame-Options:\s*DENY/);
  assert.match(headers, /Strict-Transport-Security:/);
  assert.match(headers, /\/\.well-known\/apple-app-site-association[\s\S]*Content-Type:\s*application\/json/);
});

test('apple-app-site-association maps /g to 27QNV2A3Z7.app.totality.ios', () => {
  const aasa = JSON.parse(aasaRaw);
  const details = aasa?.applinks?.details;
  assert.ok(Array.isArray(details) && details.length === 1);
  assert.deepEqual(details[0].appIDs, ['27QNV2A3Z7.app.totality.ios']);
  assert.deepEqual(details[0].components, [{ '/': '/g' }]);
});

test('the bot check page runs only its own script and Cloudflare Turnstile, and only the website may frame it', () => {
  const rules = headers.slice(headers.indexOf('/check*'));
  const csp = rules.match(/ Content-Security-Policy:\s*(.+)/)[1];
  assert.match(csp, /script-src 'self' https:\/\/challenges\.cloudflare\.com;/);
  assert.match(csp, /frame-ancestors https:\/\/app\.usetotality\.com;/);
  assert.doesNotMatch(csp, /unsafe|\*/);
  const script = read('check.js');
  assert.match(script, /postMessage\(\{ check: message \}, PARENT\)/, 'a pass goes only to the website');
  assert.doesNotMatch(script, /console\.|localStorage|cookie|fetch\(/);
});
