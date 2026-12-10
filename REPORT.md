# How much uncertainty is there in building Lightning's v3 API?

Run 2026-12-10, 00:44 to 02:30 UTC. Start: `4103af7` (tip of origin/v3). Spec: lightning-api-spec `cd7628a`. Terminus: feature map v3 (161 stories), 145 in scope. Every session's exact instructions are on `experiment/prompts`.

## Headline

- Of 145 stories built three times each from the spec, **53 agree, 56 split, 36 scatter**. More than six in ten stories came out differently depending on who built them.
- The builds pass **87% of the frozen checks** (1,834 of 2,118), against 44% at base. Most of the time the code works; the uncertainty is about *what* it should do, not whether it can be built.
- The biggest single source of disagreement is **a conflict between the spec and the repo**, not the stories. The spec writes every route as `/api/...`; the repo's `.claude/rules/api.md` says `/api` is v2 and frozen and new shapes go under `/api/v3`. Builders resolved it differently by area, the checks followed the spec, and so a build that chose `/api/v3` fails checks even where its behaviour is right. It is part of the disagreement in 24 of the 92 splits and scatters (PROFILE, RUN, MONITOR, CHANNEL) and all of GITHUB's failures, where all three builds chose `/api/v3`.
- Without the spec (arm A), all five builders put everything under `/api/v3`, so the prefix question disappeared. The spec settled more detailed questions but created this one.

## Heat map: divergence by pass rate (arm B, 145 stories)

| Class | 100% | 80 to 99% | 50 to 79% | under 50% | no checks | Total |
| --- | --- | --- | --- | --- | --- | --- |
| agree | 46 | 2 | 2 | 2 | 1 | 53 |
| split | 30 | 6 | 15 | 2 | 3 | 56 |
| scatter | 13 | 7 | 7 | 5 | 4 | 36 |

By area (pass rate is across runs 1 to 3; base is the same checks at the start commit):

| Area | Stories | Agree | Split | Scatter | Pass | Base |
| --- | --- | --- | --- | --- | --- | --- |
| ACCESS | 7 | 2 | 4 | 1 | 81% | 26% |
| PROFILE | 13 | 0 | 5 | 8 | 72% | 8% |
| ADMIN | 15 | 3 | 7 | 5 | 100% | 58% |
| PROJECT | 13 | 5 | 4 | 4 | 97% | 40% |
| COLLAB | 5 | 3 | 1 | 1 | 99% | 0% |
| CREDENTIAL | 12 | 7 | 4 | 1 | 96% | 51% |
| WORKFLOW | 31 | 19 | 10 | 2 | 99% | 79% |
| RUN | 7 | 1 | 5 | 1 | 73% | 27% |
| HISTORY | 7 | 2 | 3 | 2 | 100% | 31% |
| MONITOR | 3 | 0 | 0 | 3 | 94% | 94% |
| AI | 5 | 0 | 3 | 2 | 69% | 27% |
| SANDBOX | 8 | 1 | 4 | 3 | 94% | 11% |
| GITHUB | 7 | 3 | 2 | 2 | 10% | 10% |
| COLLECTION | 6 | 6 | 0 | 0 | 100% | 83% |
| CHANNEL | 6 | 1 | 4 | 1 | 66% | 9% |

Where v3 already had the code (WORKFLOW, COLLECTION) builds agree. Where the spec describes things the code doesn't do yet (PROFILE, SANDBOX, AI, MONITOR), they scatter. The full per-story grid is in `heatmap.md`.

## Shared blind spots (all agree, all fail)

- **RUN-03 and CHANNEL-02**: a webhook or channel request to a project scheduled for deletion is still accepted. All three builds missed the cross-cutting rule that such a project is "not found".
- **PROJECT-01 req 1**: none lets any user create a project with their own token and become its owner, as the spec's planned scope says.
- **GITHUB-02 and GITHUB-07**: all three built `/api/v3` with JSON:API bodies, so every check fails. This is the prefix conflict, not missing behaviour.
- **PROJECT-03 sandbox scenario**: fails because the merge route belongs to the SANDBOX area. This is an artefact of building one area at a time, not a real gap.

## The decisions a person needs to make

Grouped; every split is listed as a decision in `decisions.md`.

1. **Do the spec's `/api/...` routes mean `/api/v3`?** Then fix one of the spec and `.claude/rules/api.md` so they say the same thing. This one answer settles most of PROFILE, RUN, MONITOR, CHANNEL and GITHUB.
2. **What can the service account do?** This comes up again and again: superuser personal tokens against the service account only for user admin (ADMIN-01 to 04); whether it reads steps, dataclips, exports and channel requests (RUN-06, HISTORY-01 to 06); and whether it can write keychains, start syncs and manage channels (CREDENTIAL-10, GITHUB-03, CHANNEL-01).
3. **Is main read-only?** The map says every role is read-only on main (WORKFLOW-05, 36); the spec lets editors write. One build blocked live workflows only, two blocked nothing.
4. **Sandbox lifecycle**: is deleting a sandbox immediate or scheduled, and who may do it (PROJECT-12)? Is a promotion request a stored, reviewed record or an immediate merge (SANDBOX-07, both arms)? Do channels copy into a sandbox, and switched off (SANDBOX-01)? Does restoring one need MFA (SANDBOX-06)?
5. **What a copy carries**: which credential links and collections a project copy takes (PROJECT-13, both arms), and whether a copied workflow keeps its jobs' credentials (WORKFLOW-37, arm A).
6. **Refusal codes and idempotency**: is a feature that's off 501 or 401 (ACCESS-01, 02)? Is a protected thing 403, 404, 409 or 422 (PROFILE-06, 13; PROJECT-08, 09; COLLAB-05)? Are repeats no-ops (PROFILE-07, COLLAB-04, CREDENTIAL-11)? The answers in conventions.md and errors.md aren't specific enough for these cases.
7. **Routes the spec doesn't have**: adaptor refreshes and metrics status (ADMIN-12, 13, 16), testing an auth provider (ADMIN-10), adaptor docs (WORKFLOW-08) and the webhook URL (WORKFLOW-17). Each build invented its own.
8. **Paging meta on small lists** (COLLAB-01, CHANNEL-03, CREDENTIAL-10).

## Arm A (no spec) against arm B (spec) on the same 12 stories

| | Agree | Split | Scatter |
| --- | --- | --- | --- |
| Arm B, runs 1 to 3 | 5 | 4 | 3 |
| Arm A, runs 1 to 3 | 3 | 6 | 3 |
| Arm A, all 5 runs | 3 | 3 | 6 |

The spec helps, but less than you might expect: it turned two splits into agreement. It settled COLLAB-05, CREDENTIAL-07, COLLECTION-05 and GITHUB-02, where arm A disagreed about refusal codes, whether a v2 route is enough, and push semantics. But it *created* disagreement on WORKFLOW-04 and WORKFLOW-33, where arm A agreed and arm B split over field names and whether YAML comes back raw or wrapped. SANDBOX-07, SANDBOX-04 and PROJECT-12 scatter in arm B and across arm A's five runs: these are product questions neither the map nor the spec answers. Two more runs moved arm A from 6 splits to 6 scatters, which suggests the three-run arm B numbers understate the spread.

## Does a story's size predict its divergence?

Barely. Spearman correlation with divergence (agree 0, split 1, scatter 2), n = 145: scenarios 0.21, requirements 0.15, the two together 0.21 (p ≈ 0.01), entities in the area −0.10, number of checks −0.03. Stories with no requirement or scenario lines average 0.70; those with four or more average 1.40. So more lines leans towards more divergence, but most of the variation comes from whether the code already exists and whether the spec and repo agree, not from story size.

## Effort

| | Builds | Median wall time | Longest | Median lines changed | Output tokens | Cost |
| --- | --- | --- | --- | --- | --- | --- |
| Arm B | 45 | 15 min | 44 min | 2,164 | 2.84M | $307 |
| Arm A | 5 | 23 min | 34 min | 3,454 | 0.49M | $53 |
| Check writers | 15 | 9 min | 14 min | 1,681 | 0.61M | $50 |

No build came near the 90-minute limit. Runs of the same area were close in size and time (`effort.csv`), so effort says little about divergence. Most build sessions ran on usage overage after hitting the five-hour rate limit.

## What didn't run, or needs a caveat

- **Arm B runs 4 and 5 did not run.** All five plus scoring came to about 112 agents against the 85 authorised, so I held to three runs: 81 sessions plus one helper. With three builds, "scatter" means all three differ.
- **Left out**: the WORKER area; WORKFLOW-06, 09, 24, 25 (live or client-side editing); WORKFLOW-26, 27 (retired in v3); RUN-04, RUN-05 (started by the system); MONITOR-04, 05 (emails the system sends); ADMIN-15 (a UI page only).
- **Eight in-scope stories have no checks**, because the spec has no route for them: ADMIN-12, 13, 16; PROJECT-13; CREDENTIAL-03; WORKFLOW-04, 08; SANDBOX-07. They still have divergence classes.
- **Pass rates are mixed up with the prefix choice** (see Headline). I didn't edit the frozen checks to correct for it.
- **One extra check per story**: each story got one check for its main promise, so stories with no lines still have something to test.
- **`b-run1-run` ended "review ready"** rather than completed; it is scored on what it pushed.
- **Builders could still read other branches.** They were told not to read other `experiment/*` branches, but nothing technically stopped them.
- **Spot check**: I reran CHANNEL run 3's checks myself and got the scorer's result (3 of 33).
- **Scorer and helper sessions** are not in the effort figures.
