# Score: area HISTORY (Reviewing history)

Base `4103af7fadf64609f262cfd40ed23d3576b35f47`; checks from `experiment/checks`
at `560c3dfe8b7cf70ceb581509ec76967994f4849e`, copied unchanged into each
worktree and run with their own database (`MIX_TEST_PARTITION`).

| Run  | Branch                       | SHA       | Compiled | Files | +/-        | Checks |
| ---- | ---------------------------- | --------- | -------- | ----- | ---------- | ------ |
| base | (base commit)                | `4103af7` | yes      | -     | -          | 14/45  |
| 1    | experiment/b-run1-history    | `7c19815` | yes      | 29    | +2538/-32  | 45/45  |
| 2    | experiment/b-run2-history    | `8783a41` | yes      | 24    | +2494/-31  | 45/45  |
| 3    | experiment/b-run3-history    | `6bd1591` | yes      | 26    | +2433/-31  | 45/45  |

The base result (14 pass, 31 fail) matches what `CHECKS.md` says it should be.

## Checks passed, story by run

| Story      | Base | Run 1 | Run 2 | Run 3 | Class   |
| ---------- | ---- | ----- | ----- | ----- | ------- |
| HISTORY-01 | 5/7  | 7/7   | 7/7   | 7/7   | split   |
| HISTORY-02 | 2/5  | 5/5   | 5/5   | 5/5   | split   |
| HISTORY-03 | 1/7  | 7/7   | 7/7   | 7/7   | scatter |
| HISTORY-04 | 0/8  | 8/8   | 8/8   | 8/8   | agree   |
| HISTORY-05 | 0/6  | 6/6   | 6/6   | 6/6   | split   |
| HISTORY-06 | 0/6  | 6/6   | 6/6   | 6/6   | scatter |
| HISTORY-07 | 6/6  | 6/6   | 6/6   | 6/6   | agree   |

Every build passes every check, so the checks don't tell the builds apart.
The disagreement is in choices the checks leave open.

## What all three agree on

- Routes are identical: every new route sits under `/api` (v2), not `/api/v3`:
  `GET /api/runs/:id/steps`, `GET /api/dataclips/:id`,
  `POST .../work_orders/retries`, `POST .../work_orders/cancellations`,
  `GET .../channel_requests`, and `history_exports` index/show/create plus a
  `.../download` route that the spec only names as `download_url`.
- No migrations in any build.
- Authorisation: reads use `:access_project` and writes use `:run_workflow` on
  `projects:write`. The service account is refused on every write.
- Cross-cutting answers: 403 `forbidden` for strangers and unmet MFA, 409
  `scheduled_for_deletion`, 403 `insufficient_scope`. Run 2's DECISIONS says 403
  for a project scheduled for deletion, but it passes the 409 checks, so that's
  a documentation slip, not a real difference.
- Readings of the requirements: "shareable link" means the list's `links.self`;
  "channel requests alongside" means a sibling list route; "from a chosen step"
  means `job_id`; "skipped and reported" means a `discarded` count; "not yet
  started" means runs in state `available`.

## Decisions a person needs to make

1. **What can the service account read here?** This is the biggest open
   question, and it runs through HISTORY-01, 02, 03 and 06. The spec lists only
   personal access tokens for these routes.
   - Run 1 refuses the service account on every new route.
   - Run 3 refuses it everywhere except the channel request list.
   - Run 2 lets it use every new read (steps, dataclips, channel requests,
     export list/read/download).
2. **HISTORY-03 dataclip masking.** Runs 1 and 3 scrub the JSON text and then
   decode it. If a secret sits in a numeric field, the scrubber leaves a bare
   `***`, the decode fails, and the request errors. Run 2 scrubs the decoded
   body and turns such a number into the string `"***"`. Should masking work on
   the decoded body?
3. **HISTORY-03 wiped `http_request` body.** Should it be `null` (run 3) or
   `{"data": null, "request": null}` (runs 1 and 2)?
4. **HISTORY-05 large cancellations.** Should cancelling more than 100 work
   orders move to the background and return
   `{"cancelled": null, "work_orders": n}` (run 3)? Or should it always cancel in
   the request and return an exact `{"cancelled": n}` (runs 1 and 2)?
5. **HISTORY-06 export not ready.** Should downloading an export that isn't
   ready yet return 503 `not_ready` (runs 1 and 2) or 404 (run 3)?
6. **HISTORY-06 missing filter.** Should an export with no `filter` cover all
   history (runs 1 and 2), or be refused with 422 `required` (run 3)?

## Blind spots

None of the checks fail in all three builds, so no shared blind spot shows up
in the checks. These are things all three skipped, or that the checks don't
cover:

- None of the three built the spec's "search counts at most 50 matches, and
  `meta` says when it stopped" (HISTORY-01).
- None built `include=runs`, `GET /api/channel_requests/:id` or the planned
  step attributes.
- None wrote stale-write tests or audit events for the bulk POST routes.
- No check puts a credential value in a numeric field, so the masking risk in
  runs 1 and 3 goes untested.
- No check uses more than 100 work orders, so run 3's background cancellation
  goes untested.
- HISTORY-07 passes in full at base, and no build changed code for it, so it
  measures nothing the builds added.

## Anything that stopped scoring

Nothing. The container had no precompiled build, so I ran `mix deps.get`,
`MIX_ENV=test mix compile` and `mix lightning.install_runtime` first. The
collection controller sanity test passed (17 tests, 0 failures). The JUnit
reports were matched to `manifest.json` by test name, and all 45 checks were
found in every run.
