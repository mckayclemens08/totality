# Post-queue step 1: crosscheck

**Goal:** Find where the iPhone app, website and services differ from the Groups designs, approved mockups and main queue.

## What "matching" means (pass targets)

- The right person can start and finish each agreed action on the promised platform.
- The result, audience, permissions, defaults and approval steps match the decision.
- Empty, loading, offline, denied and failed states offer the agreed next step. Retry preserves completed work.
- The screen tells the truth about who sees what, encryption and delivery.
- A later owner decision replaces an older one. Use the approved flows with the real Home components.

## In scope

- Groups setup, membership, channels, Forum, Calendar, Wiki, Docs, search, export, links, voice and handover.
- Databases, forms, publishing, automations, synced blocks, agents, Ask, app-wide tools and ranked Hiking.
- The main queue, marked integrations and recorded mockup approvals. Include the app, extensions, website, migrations, Edge functions and server code.

## Out of scope

- New ideas, implementation, deployments and changes to accounts or data.
- Device and two-user runs, model training, timing, security testing and visual polish. These have later checks.

## Method, step by step

1. Fix the list from the designs, queue and dated approvals. Keep unanswered questions separate.
2. Trace each action from its entry point through storage or delivery to the recipient. Check each platform separately.
3. Compare alternate states, permissions and recovery. A model without a reachable control does not pass.
4. Record the evidence in [crosscheck-findings.md](crosscheck-findings.md). Put unrelated observations in “Seen in passing” and missing evidence in “Not checked”.
5. You approve the marked list before work starts. Recheck each approved change against its original target.

## What counts as a finding

A specific difference with a requirement citation and a code file and line. An old progress note alone proves nothing. Give each difference an ID and one reason. Mark it **Necessary** with one work or owner tag, or **Unnecessary: disregard**. Use `[build]` only when the approved behavior is fully specified. Leave disregarded items alone.

## Done when

- Every target has been compared or listed as unchecked with a reason.
- You have reviewed the findings. Every approved item is merged and rechecked or listed as blocked with the reason.
