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

  /* December 2026 begins on Tuesday */
  const days = $('#days');
  const cell = (text, cls) => { const s = document.createElement('span'); s.textContent = text; if (cls) s.className = cls; days.append(s); };
  for (const d of 'SMTWTFS') cell(d, 'h');
  cell(''); cell('');
  const busy = [3, 9, 16, 22, 24, 25, 27, 30];
  for (let d = 1; d <= 31; d++) cell(String(d), d === 25 ? 'd busy' : busy.includes(d) ? 'busy' : '');

  /* Hero: the word clears the phone as it stands up, and the glass drifts at its own depth */
  const heroS = $('#hero'), word = $('#word'), sun = $('.sun'), ridges = $$('.hero .ridge'), nav = $('.nav'), hphone = $('#hphone'), hin = $('#hphone-in'), bits = $$('.bit');
  let mx = 0, my = 0, tx = 0, ty = 0;
  function hero() {
    const y = Math.max(0, scrollY), k = clamp(y / (innerHeight * .9));
    mx += (tx - mx) * .08; my += (ty - my) * .08;
    const fade = clamp(y / Math.min(90, innerWidth * .08));
    put(word, `translate3d(${mx * -8}px, ${y * .18}px, 0) scale(${1 - fade * .06})`, 1 - fade);
    put(sun, `translate3d(${mx * -8}px, ${Math.min(y, 380) * .35}px, 0)`);
    ridges.forEach((ridge, i) => put(ridge, `translate3d(0, ${Math.min(y, 380) * (.21 - i * .07)}px, 0)`));
    // Take the fixed controls out of the letters' path, then bring them back.
    put(nav, `translate3d(0, ${-Math.min(y, 100) * (1 - ramp(y, 120, 260))}px, 0)`);
    put(hphone, `translate3d(${mx * 6}px, ${y * -.12}px, 0)`);
    put(hin, `rotateX(${lerp(16, 0, ease(k))}deg) rotateY(${mx * -5}deg) scale(${lerp(1, 1.035, k)})`);
    bits.forEach(b => {
      const d = +b.dataset.d;
      put(b, `translate3d(${mx * 10 * d}px, ${my * 8 * d - y * d * .55}px, 0) rotate(${mx * d * 2}deg)`);
    });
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
  const GAP = 1500;
  function fly(p) {
    if (RM) return;
    const small = innerWidth <= 820 && innerHeight > 460, cam = lerp(-.62, stops.length - 1, p);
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
    });
  }

  /* One plan: a message becomes an event, then a tile */
  const morph = $('#morph'), layers = $$('.m'), says = $$('.swap p');
  function once(p) {
    if (RM) return;
    const a = ease(ramp(p, .22, .42)), b = ease(ramp(p, .6, .8));
    const shift = Math.min(innerWidth * .04, 80);
    put(morph, `translate3d(${shift * (a + b - 1)}px, ${30 * (1 - a)}px, 0) rotate(${-3 + 3 * a + 2 * b}deg)`);
    const show = [1 - a, a * (1 - b), b];
    const talk = [1 - ramp(a, .2, .5), ramp(a, .5, .85) * (1 - ramp(b, .2, .5)), ramp(b, .5, .85)];
    layers.forEach((l, i) => { put(l, `scale(${.84 + .16 * show[i]})`, show[i]); });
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
  const prefers = matchMedia('(prefers-color-scheme: dark)');
  const nightSky = $('.night');
  function paint(d) {
    const skin = d >= .5 ? 'dark' : 'light';
    if (document.body.dataset.skin !== skin) document.body.dataset.skin = skin;
    nightSky.style.opacity = String(d);
  }
  const eclS = $('#eclipse'), corona = $('#corona'), moon = $('#moon'), e1 = $('#ecl1'), e2 = $('#ecl2'), e3 = $('#ecl3'), noneS = $('#none');
  function eclipse(p) {
    const base = prefers.matches ? 1 : 0;
    if (RM) { paint(base); put(moon, `translate3d(${base ? 0 : 34}%, ${base ? 0 : -22}%, 0)`); corona.style.opacity = String(base); return; }
    // How much of the sun is covered. Someone whose phone is dark starts at totality and sees it end.
    const run = ramp(p, .1, .66), cover = base ? 1 - run : run;
    const off = 1 - cover;
    put(moon, `translate3d(${off * 135}%, ${off * -62}%, 0)`);
    const total = ramp(cover, .9, 1);
    put(corona, `scale(${.9 + total * .1}) rotate(${p * 24}deg)`, total);
    const light = clamp(1 - ramp(cover, .55, .97)), night = ramp(cover, .9, 1);
    const [first, second] = base ? [night, light] : [light, night];
    if (e1.textContent !== (base ? 'Dark.' : 'Light.')) {
      e1.textContent = base ? 'Dark.' : 'Light.';
      e2.textContent = base ? 'Light.' : 'Dark.';
    }
    put(e1, `translate3d(${(1 - first) * -60}px, 0, 0)`, first);
    put(e2, `translate3d(${(1 - second) * 60}px, 0, 0)`, second);
    e3.style.opacity = String(ramp(p, .74, .84));
    // Most of the darkness comes in the last moments, as it does outside. The page comes back at the sign-up lines.
    const turned = base ? 1 - ramp(cover, .5, 1) : ramp(cover, .5, 1);
    const back = clamp((innerHeight - noneS.getBoundingClientRect().top) / (innerHeight * .9));
    const swung = turned * turned * (1 - back);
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
    else if (!RM) nav.style.transform = '';
    if (RM || near(sealS)) seal(RM ? 0 : prog(sealS));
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
