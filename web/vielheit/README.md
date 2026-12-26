# vielheit.org

The company site for Vielheit, which makes Totality. The product's own site is `web/public`.

- Static files in `site/`, with no build step or dependencies. Fonts (Geist, Geist Serif, OFL) are self-hosted.
- Strict CSP in `site/_headers`: no inline code, no third-party scripts, analytics or trackers.
- `npm test` checks the CSP rules and that nothing loads from another origin.
- Deploy (free, static assets only): `npx -y wrangler@4 deploy`, run from this folder. It also manages the DNS for vielheit.org and www.
