# Frozen checks: area MONITOR

Base commit: `4103af7fadf64609f262cfd40ed23d3576b35f47`. Spec:
`OpenFn/lightning-api-spec` at `cd7628a24bd63ed418c1f43dadab5197cdb7548f`.

Run: `mix test test/experiment_checks/monitor`

## Tests

| Story      | Line                                 | Test                                                                                              | File                | Passes at base |
| ---------- | ------------------------------------ | ------------------------------------------------------------------------------------------------- | ------------------- | -------------- |
| MONITOR-01 | story                                | MONITOR-01 story a viewer can see a workflow's health                                             | monitor_01_test.exs | yes            |
| MONITOR-01 | req:1                                | MONITOR-01 req:1 outcomes over time and the most common failures with clear counts                | monitor_01_test.exs | yes            |
| MONITOR-01 | req:2                                | MONITOR-01 req:2 health is available per workflow and as a project summary on the workflow list   | monitor_01_test.exs | no             |
| MONITOR-01 | cross:role.none                      | MONITOR-01 cross:role.none a non-collaborator is refused a workflow's health                      | monitor_01_test.exs | yes            |
| MONITOR-01 | cross:auth.mfa_missing               | MONITOR-01 cross:auth.mfa_missing a member without MFA on a project requiring it is refused       | monitor_01_test.exs | yes            |
| MONITOR-01 | cross:project.scheduled_for_deletion | MONITOR-01 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409      | monitor_01_test.exs | yes            |
| MONITOR-01 | cross:auth.missing_grant             | MONITOR-01 cross:auth.missing_grant a token without projects:write is refused the project summary | monitor_01_test.exs | yes            |
| MONITOR-02 | story                                | MONITOR-02 story a viewer can see a project's runs and errors over time                           | monitor_02_test.exs | yes            |
| MONITOR-02 | req:1                                | MONITOR-02 req:1 the period can be changed                                                        | monitor_02_test.exs | yes            |
| MONITOR-02 | cross:role.none                      | MONITOR-02 cross:role.none a non-collaborator is refused the project's runs                       | monitor_02_test.exs | yes            |
| MONITOR-02 | cross:auth.mfa_missing               | MONITOR-02 cross:auth.mfa_missing a member without MFA on a project requiring it is refused       | monitor_02_test.exs | yes            |
| MONITOR-02 | cross:project.scheduled_for_deletion | MONITOR-02 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409      | monitor_02_test.exs | yes            |
| MONITOR-02 | cross:auth.missing_grant             | MONITOR-02 cross:auth.missing_grant a token without projects:write is refused                     | monitor_02_test.exs | yes            |
| MONITOR-03 | story                                | MONITOR-03 story a viewer can see a workflow's run statistics over a period                       | monitor_03_test.exs | yes            |
| MONITOR-03 | cross:role.none                      | MONITOR-03 cross:role.none a non-collaborator is refused the run statistics                       | monitor_03_test.exs | yes            |
| MONITOR-03 | cross:auth.mfa_missing               | MONITOR-03 cross:auth.mfa_missing a member without MFA on a project requiring it is refused       | monitor_03_test.exs | yes            |
| MONITOR-03 | cross:project.scheduled_for_deletion | MONITOR-03 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409      | monitor_03_test.exs | yes            |

17 tests; 16 pass at base and 1 fails. The base commit already serves the
workflow health routes (MONITOR-01, MONITOR-03) and the project run list with
date and state filters (MONITOR-02). MONITOR-01 req:2 fails because
`include=stats` on the workflow list is planned: at base the workflows come back
without `stats`. Checked over three random seeds with the same result.

## Untestable lines

| Story                | Line                                    | Reason                                                                                                                                                                                                                                                                                                      |
| -------------------- | --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| MONITOR-03           | cross:auth.missing_grant                | The only route for a workflow's run statistics over a period (`GET .../health/runs`) takes the web app's session cookie and no bearer token of any kind (spec/authentication.md, "The web app's session"). The story can't be done with a token, so a token without a grant has nothing to be refused from. |
| MONITOR-01 / 02 / 03 | "on the canvas", "on the workflow list" | Where the numbers are drawn is UI. The checks test the routes that feed those views, not the rendering.                                                                                                                                                                                                     |

No other line was left out. MONITOR-01's `auth.missing_grant` and MONITOR-02's
are tested on the token routes the story uses (the workflow list with
`include=stats`, and the project's run list).

## Ambiguous readings chosen

1. **Cross-cutting `role.none` and `project.scheduled_for_deletion` say "the
   project is not found".** spec/errors.md (order of checks, "who hears 404")
   says a caller without permission hears 403 `forbidden`, and a project
   scheduled for deletion answers 409 `scheduled_for_deletion` (the health
   routes restate both). The checks follow the spec: 403 `forbidden` and 409
   `scheduled_for_deletion`, not 404.
2. **Cross-cutting `auth.mfa_missing` says "actor is sent to set up MFA
   instead".** That is the web app's redirect. Over the API the spec says 403
   `forbidden`; the checks assert that.
3. **MONITOR-01 req:2, "as a project summary on the workflow list".** The only
   spec route is the planned `include=stats` on
   `GET /api/projects/:project_id/workflows` (spec/workflows.md, list
   workflows). The check asserts the documented `stats.work_orders` counts,
   `work_orders_count` and `failed_work_orders_count` per workflow, through a
   viewer's personal access token. It does not assert `step_success_rate`,
   `runs` or `last_work_order`, because the test data makes them less clear-cut.
4. **MONITOR-02, "a project's runs and errors over time".** The spec has no
   project-level health route. The route that can make the story true is
   `GET /api/projects/:project_id/runs` with `inserted_after`/`inserted_before`
   (the period) and `state` (errors), counted by `meta.total_entries`. "Errors"
   is read as the failed run states `failed,crashed,killed,exception,lost` (the
   same set the failures route calls failed, less `cancelled`), and each failed
   run carries `error_type`. The project-level metric cards from `include=stats`
   were not used because they cover a fixed 30 days and the story needs a
   changeable period.
5. **MONITOR-03, "over a period on the canvas".** Read as the health "runs over
   time" slice with `days` = 1, 7 or 30. The story check asserts the documented
   bucket counts (13 / 15 / 31), `bucket_hours` (2 / 12 / 24), every state
   present in every bucket, oldest first, `window.from` equal to the first
   bucket's `at`, and the per-state totals, with no `x-timezone` header (UTC).
6. **MONITOR-01 req:1, "outcomes over time and the most common failures with
   clear counts".** "Over time" is read as the outcomes count for the chosen
   window (`days`), checked by a work order 10 days old counting only under
   `days=30`. "Most common failures" is the failures slice with the largest
   count first.
7. **`auth.missing_grant`.** The spec says these token routes take a service
   account with `projects:write`. The check uses a service account token holding
   only `collections:write` and expects 403 `insufficient_scope` naming
   `projects:write` in the body and `WWW-Authenticate`.
8. **Story version tags.** MONITOR-02 and 03 are marked v3.x, but the spec gives
   every route under `/api/...` and names no `/api/v3` path for them, so the
   checks call the spec's paths.
