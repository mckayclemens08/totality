// Checks the public site keeps the strict-CSP rules and the theme contrast rules.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, existsSync, readdirSync } from 'node:fs';

const dir = new URL('../site/', import.meta.url);
const read = f => readFileSync(new URL(f, dir), 'utf8');
const html = read('index.html'), css = read('styles.css'), js = read('main.js') + read('engine.js'), headers = read('_headers');

test('no inline scripts, styles or event handlers', () => {
  for (const m of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/g)) {
    assert.match(m[1], /\bsrc="\/[^"]+"/, 'every script has a same-origin src');
    assert.equal(m[2].trim(), '', 'no inline script body');
  }
  assert.doesNotMatch(html, /<style\b/i);
  assert.doesNotMatch(html, /\sstyle="/i);
  assert.doesNotMatch(html, /\son[a-z]+="/i);
});

test('nothing loads from another origin', () => {
  const refs = [...html.matchAll(/(?:src|href)="([^"]+)"/g)].map(m => m[1]);
  for (const r of refs) {
    if (r.startsWith('/') || r.startsWith('#')) continue;
    assert.equal(r, 'https://app.usetotality.com', `only a plain link to the web app may leave the site: ${r}`);
  }
  for (const tag of html.matchAll(/<(?:script|link|img|iframe)\b[^>]*>/g)) {
    if (/<link\b/.test(tag[0]) && !/rel="(?:stylesheet|icon|preload)"/.test(tag[0])) continue;
    assert.doesNotMatch(tag[0], /https?:\/\//, `no remote resource: ${tag[0]}`);
  }
  assert.doesNotMatch(css, /url\(\s*["']?https?:/);
  assert.doesNotMatch(js, /XMLHttpRequest|WebSocket|sendBeacon|innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|new Function|https?:/);
  // The statue is the only thing the page fetches.
  assert.equal(js.match(/\bfetch\(/g).length, 1);
  assert.match(js, /Marble\(cv,'\/statue\.bin\.gz'\)/);
});

test('fonts are self-hosted', () => {
  for (const f of ['fonts/Geist-Variable.woff2', 'fonts/GeistMono-Variable.woff2', 'fonts/GeistSerif-Regular.ttf', 'fonts/OFL.txt']) assert.ok(existsSync(new URL(f, dir)), f);
});

test('strict headers', () => {
  const csp = headers.match(/Content-Security-Policy: (.+)/)[1];
  for (const d of ["default-src 'none'", "script-src 'self'", "style-src 'self'", "font-src 'self'", "img-src 'self'", "connect-src 'self'", "frame-ancestors 'none'", "object-src 'none'", "require-trusted-types-for 'script'"]) assert.ok(csp.includes(d), d);
  assert.doesNotMatch(csp, /unsafe|\*|https?:/);
  assert.match(headers, /Strict-Transport-Security/);
  assert.match(headers, /X-Content-Type-Options: nosniff/);
});

// WCAG AA: body and muted text 4.5:1 on bg and surface, both on a highlight, and text on a filled button.
const lum = h => { const c = [1, 3, 5].map(i => parseInt(h.slice(i, i + 2), 16) / 255).map(v => v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * c[0] + .7152 * c[1] + .0722 * c[2]; };
const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); };
test('light and dark meet AA', () => {
  const themes = [...css.matchAll(/\[data-skin="(\w+)"\]\{([^}]+)\}/g)];
  assert.deepEqual(themes.map(t => t[1]), ['light', 'dark']);
  for (const [, name, body] of themes) {
    const v = k => body.match(new RegExp(`--${k}:(#[0-9A-Fa-f]{6})`))[1];
    for (const [fg, bg] of [['fg', 'bg'], ['muted', 'bg'], ['muted', 'surface'], ['fg', 'surface'], ['on', 'fg'], ['fg', 'hl'], ['muted', 'hl'], ['fg', 'hls']])
      assert.ok(ratio(v(fg), v(bg)) >= 4.5, `${name}: ${fg} on ${bg} is ${ratio(v(fg), v(bg)).toFixed(2)}`);
  }
});

test('the page works without the statue, and holds still when asked', () => {
  assert.match(js, /\.catch\(\(\)=>\{\}\)/);
  assert.match(js, /if\(M&&alive/);
  assert.match(js, /prefers-reduced-motion:reduce/);
  assert.match(css, /@media\(scripting:none\)/);
});

test('art is local, decorative, static and under 150 kB in total', () => {
  const files = readdirSync(new URL('art/', dir));
  let bytes = 0;
  for (const name of files) {
    const svg = read('art/' + name);
    assert.ok((html + css).includes('/art/' + name), name);
    assert.match(svg, /^<svg [^>]*viewBox=/);
    assert.doesNotMatch(svg, /<(script|style|foreignObject|animate|image)|\s(on\w+|style|href)=|url\((?!#)/i);
    bytes += Buffer.byteLength(svg);
  }
  assert.ok(bytes < 150000, bytes);
  for (const [, name] of (html + css).matchAll(/\/art\/([\w-]+\.svg)/g)) assert.ok(files.includes(name), name);
  for (const [tag] of html.matchAll(/<img [^>]+>/g)) assert.match(tag, /alt=""/);
  const hero = html.split('data-t="1"')[0];
  for (const [tag, src] of html.matchAll(/<img [^>]*src="([^"]+)"[^>]*>/g)) {
    if (!hero.includes(src)) assert.match(tag, /loading="lazy"/);
  }
});

test('every scene is there and the phones use the January examples', () => {
  const scenes = [...html.matchAll(/class="sc[^"]*" data-t="(\d+)"/g)].map(m => +m[1]);
  assert.deepEqual(scenes, [...Array(14).keys()]);
  for (const label of ['Good morning', 'Friday<br>Jan 15', 'January', 'Dana Whitfield', 'Priya Nair', 'Trail Crew', 'Dentist',
    'The Lighthouse Keeper', 'Lake Blanche', 'Coming soon to iPhone', 'We store this. We can\u2019t read it.', 'Musée Saint-Raymond', 'Email with people outside Totality is the exception'])
    assert.ok(html.includes(label), label);
  assert.doesNotMatch(html, /\bAva\b|Ridge loop|Living Mountain|Desert Solitaire|Arctic Dreams|Snow Leopard|Avalanche Essentials|Dec 25|in 1 d/);
});

test('event text meets AA on each tinted surface', () => {
  const amount = Number(css.match(/\.event \{[^}]*var\(--accent\) (\d+)%/)[1]) / 100;
  const palettes = [...css.matchAll(/--pine:(#\w+); --blue:(#\w+); --event:(#\w+)/g)];
  assert.equal(palettes.length, 2);
  for (const [i, [, pine, blue, orange]] of palettes.entries()) {
    const [fg, surface] = i ? ['#f5f5f5', '#1b1b1d'] : ['#111111', '#fafafa'];
    assert.ok(ratio(fg, orange) >= 4.5);
    for (const accent of [pine, blue]) {
      const tint = '#' + [1, 3, 5].map(j => {
        const channel = hex => parseInt(hex.slice(j, j + 2), 16);
        return Math.round(channel(accent) * amount + channel(surface) * (1 - amount)).toString(16).padStart(2, '0');
      }).join('');
      assert.ok(ratio(fg, tint) >= 4.5, fg + ' on ' + tint);
    }
  }
});

test('text on the sky, covers and reader highlights meets AA', () => {
  for (const [ink, background] of [['#ffffff', '#cf2618'], ['#efece3', '#0b0b0b'], ['#0b0b0b', '#e6e5e1'], ['#b9b8b4', '#0b0b0b'], ['#ffffff', '#306895'], ['#ffffff', '#152a40'],
    ['#291e29', '#f1b98a'], ['#111111', '#ffe27a'], ['#f5f5f5', '#6b5712']])
    assert.ok(ratio(ink, background) >= 4.5, ink + ' on ' + background);
});

test('the colours are the app\u2019s own', () => {
  const swift = readFileSync(new URL('../../../Sources/TotalityUI/Tokens.swift', import.meta.url), 'utf8').toUpperCase();
  const skins = [...css.matchAll(/\[data-skin="\w+"\]\{([^}]+)\}/g)];
  for (const [, body] of skins) for (const k of ['bg', 'surface', 'fg', 'muted', 'on', 'hl', 'hls'])
    assert.ok(swift.includes('0X' + body.match(new RegExp(`--${k}:#([0-9A-F]{6})`))[1]), k);
});

test('the black headline on red meets AA for large text', () => {
  assert.match(css, /\.base h1\{justify-self:start;background:var\(--red\);color:var\(--ink\)/);
  assert.ok(ratio('#0b0b0b', '#cf2618') >= 3);
});
