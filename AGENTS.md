# Rules for every coding agent (Codex, Gemini, Claude)

This repo's full rules are in `CLAUDE.md` and `docs/standing-rules.md`. They apply to you too: read both
before changing anything. The points below were broken by agents before (audit, 2026-12-02), so they're
repeated here.

## Never
- **Push to `main`.** Work on your own branch, open a PR, and let the owner merge it by hand once every
  check passes. CI doesn't build the iOS app, so do a local Release device build before asking to merge.
- **Apply a database migration from a branch that isn't merged.** `supabase db push` changes the live
  database for every user. Migrations reach the live database only after their PR is merged, and each
  one passes `scripts/check-schema-invariants.sql` with no problems.
- **Weaken a row-level security policy.** Private accounts' posts reach only approved followers
  (`private.social_can_see`). No public function is callable by `anon`.
- **Edit a built file by hand.** `Sources/TotalityReader/Resources/Editor/editor.js`, `book.js` and
  `editor.css` are built from `web/reader-editor/src` (`npm run build`). Change the source, rebuild, and
  copy `dist/` over; CI fails otherwise.
- **Build a feature without a mockup the owner has approved,** or anything the owner said to wait on.
  Check `.claude/next-up.md` if it's there, and ask when unsure.
- **Put a secret in the repo**: not in code, tests, history or comments.
- **Open a public port on the Oracle server or upgrade it to paid.** SSH is the only open port; public
  paths go through `server/cloudflared.yml`. Flag anything that costs money; don't decide it.
- **Upload a TestFlight build from unreviewed code.**

## Always
- Encrypt private content on the device before upload. Modules never import each other.
- The AI starts with access to nothing; send, post, pay and delete stop for approval.
- Run one build at a time on this machine, with `-jobs 2` (`-j 2` for `swift`).
- Small conventional commits. Run the tests for what you changed.
