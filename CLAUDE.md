# Totality — standing instructions (short form)

iPhone super app, with a website planned in place of a Mac app (owner, 2026-11-15: "i think I like that idea better than a mac app"; architecture: `docs/website-architecture-proposal.md`). Owner: McKay Clemens. Full rules, owner quotes and dates: `docs/standing-rules.md`. Read the matching section there before touching auth, keys, mail, Google, the server or the gates. Architecture: `docs/phase-0-architecture-proposal.md`. Contracts: `docs/module-contracts.md`.

## Non-negotiables (each fails review)
1. Every user-data table has `owner_id`, `visibility`, RLS on and a mutation policy. Run `scripts/check-schema-invariants.sql` before adding a table.
2. Private content, filenames and captions included, is encrypted on the device before upload. Outside email is the one exception (see the full rules).
3. Passwords sign you in and do nothing else. They go only to the account server over HTTPS. The app never stores or logs them, and they never unlock or derive a key. Totality sends no sign-in email.
4. No secrets in the repo, ever: not in code, tests, history or comments.
5. Encryption labels must be literally true.
6. The AI starts with access to nothing. Send, post, pay and delete always stop for approval. The one exception is a standing "Always share free/busy with this group" grant (owner, 2026-12-15, Groups D7; see the full rules).
7. Modules never import each other. Cross-module work goes through `ContentRef` and `ModuleRegistry`.
8. Plaid is read-only, and Google scopes are minimal, except Gmail `gmail.modify`, full Drive access for the Reader, and Calendar `calendar.events.owned` (owner, 2026-12-12; see the full rules). For instant Gmail sync the server learns only that a Gmail address got mail, and when. It stores a keyed hash of the address mapped to push tokens, and logs nothing (owner, 2026-11-18: "we can change the rule, i just want instant gmail sync").

Social is native: Totality's own network, not Bluesky or atproto. On federation the owner chose "Native now, maybe later" (2026-11-17, issue 149). Public posts are readable Supabase rows so For You can rank them; Friends and Close-friends posts go through Matrix, end-to-end encrypted.

## Gates
Phases 0 and 1 are both being built, and Phase 2 is open starting with Messages. Phase 4 is closed. A module is done only when:
- its spec is agreed
- **a UI mockup the owner has seen comes before building** (owner, 2026-11-17)
- it builds and the owner has run it on a real device
- its unit tests and the two-user test pass, with its case in `TotalityTests/TwoUserTests`
- its empty, loading and error states were looked at
- anything touching auth, keys or user data had a security review
- it's committed

Never start the next module on a broken one.

## Design
- Mono glass (owner, 2026-12-02): a soft mono diagonal backdrop with faint light bands (`Backdrop`), glass cards with a hairline light edge (light mode only; dark has no edge, owner 2026-12-03) and one soft shadow.
- Geist throughout, Geist Serif for large headings only, Geist Light for big numbers.
- No sunken look anywhere, enforced by `NoSunkenLookTests`.
- The accent is the text colour itself, and text meets WCAG AA.
- Use the tokens in `Sources/TotalityUI/Tokens.swift`, never hard-coded values.
- Real content, never lorem ipsum.
- The visual target is the glass canvas: https://claude.ai/artifact/5J4jfuzhCraxnzM8feQc7E (it supersedes the earlier redesign canvas for look; Social and website canvases still hold for layout).
- Appearance: Light, Dark or Match iPhone (new installs), per device. The owner asked to "get rid of the themes other than light/dark" (2026-12-02), replacing Blush, Sky, Sage, Lilac and Graphite. Both modes meet AA, checked by `TokenTests`. Colours come from `Theme.current` only.
- During the redesign, build testing is internal (owner, 2026-12-02): tests and simulator checks here, no per-PR device check.

## Cost
Stages A and B cost $0. Flag anything that would cost money; don't decide it. The only exceptions are the domain (about $10 a year), Cloudflare Workers Paid ($5 a month) and the Apple Developer Program ($99 a year, for push and TestFlight; owner enrolled 2026-11-18, approved 2026-11-19). Never upgrade Oracle to paid.

## Working
- Work lands through PRs, and `main` is treated as protected. Merge by hand only when every check passes.
- Small conventional commits. Issues hold open decisions and specs.
- Run one build at a time on this machine, with `-j 2`.
- Build with `-quiet` and show only errors (`2>&1 | grep -E "error:|warning: unre|BUILD"`), never the full log.
- For the app at `App/Totality.xcodeproj`, see the "Running the app" and "The server" sections of the full rules.
- **Open decisions: ask, don't guess.**
