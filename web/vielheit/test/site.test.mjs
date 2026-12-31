import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync } from 'node:fs';
const read = f => readFileSync(new URL('../site/' + f, import.meta.url), 'utf8');
const html = read('index.html'), css = read('styles.css'), js = read('main.js') + read('engine.js') + read('glasses.js'), headers = read('_headers');

test('no inline code or styles, so the strict CSP holds', () => {
  assert.doesNotMatch(html, /<style|\sstyle=|\son\w+=/i);
  assert.doesNotMatch(html, /<script(?![^>]*\ssrc=)/i);
  assert.doesNotMatch(js, /innerHTML|insertAdjacentHTML|\beval\(/);
  assert.match(headers, /connect-src 'self'/);
  assert.doesNotMatch(js, /https?:/);
  assert.equal(js.match(/\bfetch\(/g).length, 1);
  assert.match(headers, /default-src 'none'; script-src 'self'; style-src 'self'/);
});
test('everything loads from this site, and every file exists', () => {
  const loaded = [...html.matchAll(/<(?:script|link rel="(?:stylesheet|icon)")[^>]*?(?:src|href)="([^"]+)"/g)].map(m => m[1])
    .concat([...css.matchAll(/url\(([^)]+)\)/g)].map(m => m[1]));
  assert.ok(loaded.length >= 5);
  for (const f of loaded) {
    assert.match(f, /^\/[^/]/);
    assert.ok(existsSync(new URL('../site' + f, import.meta.url)), f);
  }
});
test('the statue is there and its licence credit stays on the page', () => {
  assert.ok(existsSync(new URL('../site/statue.bin.gz', import.meta.url)));
  for (const t of ['Denis Foyatier', 'Benjamin Bardou', 'CC BY 4.0', 'cropped']) assert.ok(html.includes(t), t);
});
