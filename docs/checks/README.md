# The four checks: how they run

Your order (2026-12-07, adjusted 2026-12-06): **speed → notifications → security → look and consistency**. One check at a time; the next starts only when the one before is done.

**Full order after the main queue (agreed 2026-12-18):**
1. Crosscheck (spec still to write).
2. Ask Totality fixes, then the retrain (spec still to write).
3. Two-user test ([../two-user-test-plan.md](../two-user-test-plan.md)).
4. Speed.
5. Notifications.
6. Security.
7. Reader redesign.
8. Look and consistency.

| Check | Spec | Your words |
|---|---|---|
| 1. Speed and code quality | [optimization.md](optimization.md) | "make sure everything loads quickly and efficiently, and the code is as good as it can be" |
| 2. Notifications | [notifications.md](notifications.md) | "a comprehensive check of the notification system to determine why it's slow, nonexistent, or deficient" |
| 3. Security | [security.md](security.md) | "scan thoroughly for vulnerabilities" |
| 4. Look and consistency | [ui-uniformity.md](ui-uniformity.md) | "I literally don't want to miss anything: consistency, uniformity, intuitivity, and nice animations"; "A totality is a well structured organic unity, not just an assembly of parts." Part 1 makes every shared capability one function; Part 2 is the screen pass. |

## Rules every check follows

1. **The list is fixed before work starts.** Each spec says what is checked, how, and what counts as passing. I don't add areas during the check. Anything new I notice goes in a "seen in passing" list for you, not into the work.
2. **Every finding is marked** *Necessary* (one line on how it makes the app better) or *Unnecessary: disregard* (one line on why). Disregarded items stay listed and are never built.
3. **You approve the marked list before anything is built.** The spec sets the scope. The findings list sets the work.
4. **These stop for you, every time:** anything that changes how a screen looks (a mockup first), anything that costs money, anything in a Cloudflare, Supabase, Apple or Google account, a production database push, and any taste call.
5. **Evidence, not guesses.** Every finding cites a file and line, a measurement, or a screenshot. "Looks slow" isn't a finding; "Mail opens in 1.4 s on the phone, the target is 0.5 s" is.
6. **Done means:** every item on the approved list is either merged or listed as blocked with the reason, plus a "not checked" section that is empty or says exactly what's missing and why.
7. Codex reviews each stage and I make the final call (noting why when I overrule it). One build at a time, `-j 2`.

## Earlier work these specs build on

Marked plans from 2026-12-10 live in `.claude/optimization-plan.md`, `.claude/notification-check.md`, `.claude/security-sweep-plan.md` and `.claude/ui-sweep.md`. Much of them was merged on 2026-12-12 (PRs 325–332) and since. Each spec lists what is done, what's left, and what's new since then: Groups, invite links, the notification extension, the activity inbox, Hiking "Fastest up", and the website command bar.
