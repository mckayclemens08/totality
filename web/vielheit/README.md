# vielheit.org

The company site for Vielheit, which makes Totality. The product's own site is `web/public`.

- Static files in `site/`, with no build step or dependencies. Fonts (Geist, Geist Serif, OFL) are self-hosted.
- Strict CSP in `site/_headers`: no inline code, no third-party scripts, analytics or trackers.
- `npm test` checks the CSP rules and that nothing loads from another origin.
- Deploy (free, static assets only): `npx -y wrangler@4 deploy`, run from this folder. It also manages the DNS for vielheit.org and www.
- `engine.js` draws the statue from `statue.bin.gz` (a baked mesh), and `main.js` turns it into dots. It is the one file the page fetches, so the CSP has `connect-src 'self'`.
- The statue is Spartacus by Denis Foyatier, 1830, Louvre. The scan is by Benjamin Bardou, CC BY 4.0: the credit in the footer must stay.
