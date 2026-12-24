// usetotality.com: scroll-driven scenes. No network, no HTML parsing, and nothing is stored.
(() => {
  'use strict';
  const RM = matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (RM) document.documentElement.classList.add('rm');
  const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
  const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
  const lerp = (a, b, t) => a + (b - a) * t;
  const ease = t => t < .5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
  const ramp = (p, a, b) => clamp((p - a) / (b - a));
  const prog = el => { const r = el.getBoundingClientRect(), run = r.height - innerHeight; return run > 0 ? clamp(-r.top / run) : (r.top < 0 ? 1 : 0); };
  const near = el => { const r = el.getBoundingClientRect(); return r.bottom > -innerHeight * .5 && r.top < innerHeight * 1.5; };
  const put = (el, transform, opacity) => { el.style.transform = transform; if (opacity !== undefined) el.style.opacity = String(opacity); };

  /* June 2026, which starts on a Monday */
  const days = $('#days');
  const cell = (text, cls) => { const s = document.createElement('span'); s.textContent = text; if (cls) s.className = cls; days.append(s); };
  for (const d of 'SMTWTFS') cell(d, 'h');
  cell('');
  for (let d = 1; d <= 30; d++) cell(String(d), d === 12 ? 'd' : '');

  /* Hero: the word sinks behind the phone as it stands up, and the glass drifts at its own depth */
  const heroS = $('#hero'), word = $('#word'), sun = $('#hsun'), copy = $('#hcopy'), hphone = $('#hphone'), hin = $('#hphone-in'), bits = $$('.bit');
  let mx = 0, my = 0, tx = 0, ty = 0;
  function hero() {
    const y = scrollY, k = clamp(y / (innerHeight * .9));
    mx += (tx - mx) * .08; my += (ty - my) * .08;
    put(word, `translate3d(${mx * -16}px, ${y * .46}px, 0) scale(${1 - k * .1})`, 1 - k * .85);
    put(sun, `translate3d(${mx * -8}px, ${y * .62}px, 0)`);
    put(copy, `translate3d(0, ${y * -.12}px, 0)`, 1 - clamp(k * 1.7));
    put(hphone, `translate3d(${mx * 12}px, ${y * -.16}px, 0)`);
    put(hin, `rotateX(${lerp(24, 0, ease(k))}deg) rotateY(${mx * -7}deg) scale(${lerp(1, 1.06, k)})`);
    bits.forEach(b => { const d = +b.dataset.d; put(b, `translate3d(${mx * 34 * d}px, ${my * 24 * d - y * d * .8}px, 0) rotate(${mx * d * 2}deg)`); });
  }

  /* Seal: the sentence turns to ciphertext and drifts off */
  const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  const sent = $('#sentence'), cap1 = $('#cap1'), cap2 = $('#cap2'), plain = sent.textContent, chars = [];
  sent.textContent = '';
  let h = 2166136261;
  plain.split(' ').forEach((w, wi, all) => {
    const ws = document.createElement('span'); ws.className = 'wrd'; ws.setAttribute('aria-hidden', 'true');
    for (const ch of w) {
      h = Math.imul(h ^ ch.charCodeAt(0), 16777619);
      const s = document.createElement('span'); s.className = 'c'; s.textContent = ch;
      chars.push({ el: s, p: ch, x: B64[(h >>> 9) & 63], r: ((h >>> 3) & 255) / 255, r2: ((h >>> 17) & 255) / 255, on: false });
      ws.append(s);
    }
    sent.append(ws); if (wi < all.length - 1) sent.append(' ');
  });
  function seal(p) {
    const q = ramp(p, .14, .6), drift = RM ? 0 : ramp(p, .55, .95);
    chars.forEach((c, i) => {
      const at = i / chars.length * .85 + c.r * .15, on = q > at;
      if (on !== c.on) { c.on = on; c.el.textContent = on ? c.x : c.p; c.el.classList.toggle('x', on); }
      if (RM) return;
      const pop = on ? (1 - clamp((q - at) * 6)) * -12 : 0;
      put(c.el, `translate3d(${drift * (c.r2 - .5) * 70}px, ${pop - drift * (40 + c.r * 150)}px, 0)`, 1 - drift * (.25 + c.r * .45));
    });
    if (RM) return;
    cap1.style.opacity = String(1 - ramp(p, .1, .22));
    const c = ramp(p, .58, .72); put(cap2, `translate3d(0, ${(1 - c) * 40}px, 0)`, c);
  }

  /* The flight: the camera moves forward and the phones stay where they are */
  const stops = $$('.stop').map(el => ({ el, phone: $('.phone', el), say: $('.say', el), side: +el.dataset.side }));
  const GAP = 1500, way = $('#way');
  function fly(p) {
    if (RM) return;
    const small = innerWidth <= 820, cam = lerp(-.62, stops.length - 1, p);
    stops.forEach((s, i) => {
      const d = i - cam;                       // 0 is level with the reader, 1 is one stop ahead
      const shown = d > -.6 && d < 2.1;
      s.el.style.visibility = shown ? 'visible' : 'hidden';
      if (!shown) return;
      // It slows down as it arrives, so there's time to look at it.
      const z = d > 0 ? -GAP * Math.pow(d, 1.5) : GAP * .62 * Math.pow(-d / .6, 2.1);
      const fog = d > 0 ? clamp(1.5 - d * 1.65) : clamp(1 - ramp(-d, .3, .56));
      const x = small ? s.side * 14 : s.side * innerWidth * .2, away = s.side * Math.max(0, -d) * innerWidth * .22;
      put(s.phone, `translate3d(${x + away}px, ${small ? -innerHeight * .09 : d * 40}px, ${z}px) rotateY(${s.side * (small ? -5 : -13) * (.45 + clamp(Math.abs(d)))}deg)`, fog);
      const t = clamp(1.15 - Math.abs(d) * (d < 0 ? 3.6 : 2.4));
      const tx2 = small ? '-50%' : `calc(${s.side > 0 ? '-100%' : '0%'} + ${-s.side * innerWidth * .02}px)`;
      put(s.say, `translate3d(${tx2}, calc(${small ? innerHeight * .24 + 'px' : '-50%'} + ${d * innerHeight * .32}px), 40px)`, t);
      if (s.phone.contains(way)) way.style.strokeDashoffset = String(clamp(d * 1.6 + .1));
    });
  }
  if (!RM) way.style.strokeDasharray = '1';

  /* One plan: a message becomes an event, then a tile */
  const morph = $('#morph'), layers = $$('.m'), says = $$('.swap p');
  function once(p) {
    if (RM) return;
    const a = ease(ramp(p, .22, .42)), b = ease(ramp(p, .6, .8)), w = Math.min(innerWidth - 44, 520);
    const size = [[Math.min(w, 420), 92, 46], [w, 172, 34], [Math.min(w, 270), 270, 44]];
    const at = i => lerp(lerp(size[0][i], size[1][i], a), size[2][i], b);
    morph.style.width = at(0) + 'px'; morph.style.height = at(1) + 'px'; morph.style.borderRadius = at(2) + 'px';
    morph.style.transform = `translate3d(${lerp(lerp(-innerWidth * .1, 0, a), innerWidth * .06, b)}px, ${lerp(30, 0, a)}px, 0) rotate(${lerp(lerp(-3, 0, a), 2, b)}deg) scale(${1 + b * .12})`;
    const show = [1 - ramp(a, .1, .5), ramp(a, .5, .9) * (1 - ramp(b, .1, .5)), ramp(b, .5, .9)];
    const talk = [1 - ramp(a, .2, .5), ramp(a, .5, .85) * (1 - ramp(b, .2, .5)), ramp(b, .5, .85)];
    layers.forEach((l, i) => { l.style.opacity = String(show[i]); });
    says.forEach((s, i) => put(s, `translate3d(0, ${(1 - talk[i]) * (i ? 30 : -30)}px, 0)`, talk[i]));
  }

  /* Ask: nothing is on, you turn on what you like, and it still stops before it sends */
  const sws = $$('.sw'), card = $('#askcard'), ask1 = $('#ask1'), ask2 = $('#ask2');
  function ask(p) {
    if (RM) { sws[0].classList.add('yes'); return; }
    sws.forEach((s, i) => s.classList.toggle('yes', i < 2 && p > .2 + i * .12));
    const c = ease(ramp(p, .5, .7));
    sws.forEach((s, i) => put(s, `translate3d(0, ${c * (i - 1) * -30}px, 0) scale(${1 - c * .12})`, 1 - c));
    put(card, `translate3d(0, calc(-50% + ${(1 - c) * 160}px), 0) scale(${.92 + c * .08})`, c);
    put(ask1, `translate3d(0, ${-30 * ramp(p, .48, .58)}px, 0)`, 1 - ramp(p, .48, .58));
    put(ask2, `translate3d(0, ${30 * (1 - ramp(p, .58, .68))}px, 0)`, ramp(p, .58, .68));
  }

  /* The eclipse carries the whole page between the app's two looks (values from Tokens.swift) */
  const KEYS = ['--bg', '--glow', '--shade', '--surface', '--edge', '--cast', '--fg', '--muted', '--on', '--hl', '--hls'];
  const LOOKS = [
    ['#ECECED', '#FBFBFC', '#E2E2E5', '#FAFAFA', [255, 255, 255, .95], [0, 0, 0, .08], '#111111', '#55555A', '#FFFFFF', '#DCDCDF', '#C6C6CB'],
    ['#0E0E0F', '#2A2A2E', '#070708', '#1B1B1D', [255, 255, 255, 0], [0, 0, 0, .18], '#F5F5F5', '#B3B3B8', '#111111', '#2C2C30', '#3E3E44']
  ];
  const rgba = v => typeof v === 'string' ? [1, 3, 5].map(i => parseInt(v.slice(i, i + 2), 16)).concat(1) : v;
  const mix = (a, b, t) => { const A = rgba(a), B = rgba(b); return `rgba(${A.map((v, i) => i < 3 ? Math.round(lerp(v, B[i], t)) : +lerp(v, B[i], t).toFixed(3)).join(',')})`; };
  const prefers = matchMedia('(prefers-color-scheme: dark)');
  let dark = -1;
  function paint(d) {
    if (d === dark) return; dark = d;
    const body = document.body, still = d === 0 || d === 1;
    if (still) { KEYS.forEach(k => body.style.removeProperty(k)); body.dataset.skin = d ? 'dark' : 'light'; return; }
    // The backdrop fades. Everything on it changes in one step, where black and white read equally well, so words
    // never turn into the grey behind them.
    KEYS.forEach((k, j) => body.style.setProperty(k, mix(LOOKS[0][j], LOOKS[1][j], j < 3 ? d : d < .535 ? 0 : 1)));
  }
  const eclS = $('#eclipse'), corona = $('#corona'), disc = $('#disc'), moon = $('#moon'), e1 = $('#ecl1'), e2 = $('#ecl2'), e3 = $('#ecl3'), noneS = $('#none');
  function eclipse(p) {
    const base = prefers.matches ? 1 : 0;
    if (RM) { paint(base); put(moon, `translate3d(${base ? 0 : 34}%, ${base ? 0 : -22}%, 0)`); corona.style.opacity = String(base); return; }
    // How much of the sun is covered. Someone whose phone is dark starts at totality and sees it end.
    const run = ramp(p, .1, .66), cover = base ? 1 - run : run;
    const off = 1 - cover, size = disc.offsetWidth;
    put(moon, `translate3d(${off * size * 1.35}px, ${off * size * -.62}px, 0)`);
    const total = ramp(cover, .9, 1);
    put(corona, `scale(${.9 + total * .1}) rotate(${p * 24}deg)`, total);
    const light = clamp(1 - ramp(cover, .55, .97)), night = ramp(cover, .9, 1);
    const [first, second] = base ? [night, light] : [light, night];
    e1.textContent = base ? 'Dark.' : 'Light.'; e2.textContent = base ? 'Light.' : 'Dark.';
    put(e1, `translate3d(${(1 - first) * -60}px, 0, 0)`, first);
    put(e2, `translate3d(${(1 - second) * 60}px, 0, 0)`, second);
    e3.style.opacity = String(ramp(p, .74, .84));
    // Most of the darkness comes in the last moments, as it does outside. The page comes back at the sign-up lines.
    const turned = base ? 1 - ramp(cover, .5, 1) : ramp(cover, .5, 1);
    const back = clamp((innerHeight - noneS.getBoundingClientRect().top) / (innerHeight * .9));
    const swung = +(turned * turned * (1 - back)).toFixed(3);
    paint(base ? 1 - swung : swung);
  }

  /* Listen: scroll reads the paragraph, word by word */
  const para = $('#para'), words = [], ptext = para.textContent.trim();
  para.textContent = '';
  (ptext.match(/[^.]+\.\s*/g) || [ptext]).forEach(sx => {
    const s = document.createElement('span'); s.className = 's';
    sx.trim().split(/\s+/).forEach((w, i, all) => { const ws = document.createElement('span'); ws.className = 'w'; ws.textContent = w; s.append(ws); if (i < all.length - 1) s.append(' '); words.push([ws, s]); });
    para.append(s, ' ');
  });
  let last = -2;
  function listen(p) {
    const q = RM ? .28 : ramp(p, .1, .9), at = q <= 0 ? -1 : Math.min(words.length - 1, Math.floor(q * words.length));
    if (at === last) return; last = at;
    words.forEach(([w], i) => { w.classList.toggle('now', i === at); w.classList.toggle('ahead', !RM && at >= 0 && i > at); });
    $$('.s', para).forEach(s => s.classList.remove('on'));
    if (at >= 0) words[at][1].classList.add('on');
  }

  /* Giant lines slide against each other */
  const bands = ['#rest', '#none'].map(id => ({ el: $(id), lines: $$(id + ' .line') })), closeS = $('#close'), ringed = $('#ringed');
  function slide() {
    if (RM) return;
    for (const { el, lines } of bands) {
      if (!near(el)) continue;
      const r = el.getBoundingClientRect(), p = clamp((innerHeight - r.top) / (innerHeight + r.height));
      lines.forEach(l => { const d = +l.dataset.x; put(l, `translate3d(${(d > 0 ? -42 : -3) + p * d * 38}%, 0, 0)`); });
    }
    if (near(closeS)) put(ringed, `translate3d(0, ${closeS.getBoundingClientRect().top * .5}px, 0)`);
  }

  /* One frame loop for everything */
  const sealS = $('#seal'), flyS = $('#fly'), onceS = $('#once'), askS = $('#ask'), listenS = $('#listen');
  let queued = false;
  function frame() {
    queued = false;
    if (!RM && near(heroS)) hero();
    if (RM || near(sealS)) seal(RM ? .42 : prog(sealS));
    if (near(flyS)) fly(prog(flyS));
    if (near(onceS)) once(prog(onceS));
    if (RM || near(askS)) ask(prog(askS));
    eclipse(prog(eclS));
    if (RM || near(listenS)) listen(prog(listenS));
    slide();
    if (!RM && scrollY < innerHeight && Math.abs(tx - mx) + Math.abs(ty - my) > .002) queue();
  }
  const queue = () => { if (!queued) { queued = true; requestAnimationFrame(frame); } };
  addEventListener('scroll', queue, { passive: true });
  if (!RM) addEventListener('pointermove', e => { if (e.pointerType !== 'mouse') return; tx = e.clientX / innerWidth * 2 - 1; ty = e.clientY / innerHeight * 2 - 1; queue(); }, { passive: true });
  addEventListener('resize', queue);
  prefers.addEventListener('change', queue);
  frame();
})();
