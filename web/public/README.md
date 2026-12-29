# usetotality.com

The signed-out public site. The signed-in web app is `web/site` at app.usetotality.com.

- Static files in `site/`, no build step and no dependencies. Fonts (Geist, Geist Mono, Geist Serif, OFL) are self-hosted.
- Strict CSP in `site/_headers`: no inline code, no third-party scripts, analytics or trackers.
- `npm test` checks the CSP rules, that nothing loads from another origin, that light and dark meet WCAG AA, and that the colours are the app's own.
- Preview deploy (free Pages project `totality-public`): `npx -y wrangler@4 pages deploy site --project-name totality-public --branch preview`.
- Live at usetotality.com since 2026-11-19 (owner approved). The apex also carries Matrix discovery, mail arrival,
  search, blobs, profiles and /privacy through the server tunnel, so the domain is NOT attached to Pages. Instead the
  Worker in `worker/` runs only on the homepage routes in `worker/wrangler.toml` and serves those files from
  totality-public.pages.dev. Production: `npx -y wrangler@4 pages deploy site --project-name totality-public --branch main`.
  Worker: `cd worker && npx -y wrangler@4 deploy`. A new top-level file needs a route and a PATHS entry.
- The main button reads "Coming soon to iPhone" (`#get` in `site/index.html`). Swap it for a TestFlight link once one exists.

## Homepage artwork and motion

The phone screens are static HTML scaled to a 402-point canvas using container units.
They show Friday, January 15, 2027 with illustrations from the December 26 app mockups. The four
`site/art/ridge-*.svg` paths come from `sky-sun.svg`. CSS draws the sky and sun separately
so each horizon can move independently. The eclipse fades in a night sky and switches
between the same two CSS palettes used for system appearance.

Keep SVGs static, local and under 150 kB combined. Give decorative images empty alt text,
reserve their space in CSS and lazy-load images used only below the hero. The Worker
route covers `/art/*`, but every file also needs an exact entry in `worker/worker.mjs`.
Run `npm test` here after editing. Check both appearances at narrow and wide widths,
with reduced motion on and off. In the still layout all six stops and all three stages
of the invitation should be readable without scrubbing.
