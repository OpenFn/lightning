# Frozen checks: HISTORY

Black-box ExUnit checks for the HISTORY area of Lightning's v3 API, written from
`OpenFn/lightning-api-spec` at `cd7628a24bd63ed418c1f43dadab5197cdb7548f`
against Lightning base commit `4103af7fadf64609f262cfd40ed23d3576b35f47`.

Run with `mix test test/experiment_checks/history`. Every check drives the API
over HTTP; setup uses only factories, test helpers, schemas and context
functions that exist at the base commit.

At base: **45 tests, 14 pass, 31 fail.** Every failure at base is a 404 from a
route that isn't built yet, except HISTORY-01 `story`, which fails because the
planned `search` filter is ignored at base.

## Tests

| Story      | Line                                   | Test                                                                                               | File                | Passes at base |
| ---------- | -------------------------------------- | -------------------------------------------------------------------------------------------------- | ------------------- | -------------- |
| HISTORY-01 | `story`                                | HISTORY-01 story a viewer can filter and search the project's work orders                          | history_01_test.exs | no             |
| HISTORY-01 | `req:1`                                | HISTORY-01 req:1 the filtered view can be shared as a link                                         | history_01_test.exs | yes            |
| HISTORY-01 | `req:2`                                | HISTORY-01 req:2 channel requests are listed alongside work orders                                 | history_01_test.exs | no             |
| HISTORY-01 | `cross:role.none`                      | HISTORY-01 cross:role.none a non-collaborator is refused                                           | history_01_test.exs | yes            |
| HISTORY-01 | `cross:auth.mfa_missing`               | HISTORY-01 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused                | history_01_test.exs | yes            |
| HISTORY-01 | `cross:project.scheduled_for_deletion` | HISTORY-01 cross:project.scheduled_for_deletion a project being deleted is refused                 | history_01_test.exs | yes            |
| HISTORY-01 | `cross:auth.missing_grant`             | HISTORY-01 cross:auth.missing_grant a token without projects:write is refused                      | history_01_test.exs | yes            |
| HISTORY-02 | `story`                                | HISTORY-02 story a viewer sees a work order's runs and each run's steps                            | history_02_test.exs | no             |
| HISTORY-02 | `cross:role.none`                      | HISTORY-02 cross:role.none a non-collaborator is refused                                           | history_02_test.exs | no             |
| HISTORY-02 | `cross:auth.mfa_missing`               | HISTORY-02 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused                | history_02_test.exs | no             |
| HISTORY-02 | `cross:project.scheduled_for_deletion` | HISTORY-02 cross:project.scheduled_for_deletion a project being deleted is refused                 | history_02_test.exs | yes            |
| HISTORY-02 | `cross:auth.missing_grant`             | HISTORY-02 cross:auth.missing_grant a token without projects:write is refused                      | history_02_test.exs | yes            |
| HISTORY-03 | `story`                                | HISTORY-03 story a viewer can view a dataclip                                                      | history_03_test.exs | no             |
| HISTORY-03 | `req:1`                                | HISTORY-03 req:1 values from the step's credentials are masked                                     | history_03_test.exs | no             |
| HISTORY-03 | `scen:project.zero_persistence`        | HISTORY-03 scen:project.zero_persistence nothing to show                                           | history_03_test.exs | no             |
| HISTORY-03 | `cross:role.none`                      | HISTORY-03 cross:role.none a non-collaborator is refused                                           | history_03_test.exs | no             |
| HISTORY-03 | `cross:auth.mfa_missing`               | HISTORY-03 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused                | history_03_test.exs | no             |
| HISTORY-03 | `cross:project.scheduled_for_deletion` | HISTORY-03 cross:project.scheduled_for_deletion a dataclip of a project being deleted is not shown | history_03_test.exs | yes            |
| HISTORY-03 | `cross:auth.missing_grant`             | HISTORY-03 cross:auth.missing_grant a token without the needed grant is refused                    | history_03_test.exs | no             |
| HISTORY-04 | `story`                                | HISTORY-04 story an editor retries many work orders at once                                        | history_04_test.exs | no             |
| HISTORY-04 | `req:1`                                | HISTORY-04 req:1 retries from the start or from a chosen step                                      | history_04_test.exs | no             |
| HISTORY-04 | `req:2`                                | HISTORY-04 req:2 work orders whose input was erased are skipped and reported                       | history_04_test.exs | no             |
| HISTORY-04 | `scen:project.zero_persistence`        | HISTORY-04 scen:project.zero_persistence all are skipped                                           | history_04_test.exs | no             |
| HISTORY-04 | `cross:role.none`                      | HISTORY-04 cross:role.none a non-collaborator is refused                                           | history_04_test.exs | no             |
| HISTORY-04 | `cross:auth.mfa_missing`               | HISTORY-04 cross:auth.mfa_missing an editor without MFA on an MFA project is refused               | history_04_test.exs | no             |
| HISTORY-04 | `cross:project.scheduled_for_deletion` | HISTORY-04 cross:project.scheduled_for_deletion a project being deleted is refused                 | history_04_test.exs | no             |
| HISTORY-04 | `cross:auth.missing_grant`             | HISTORY-04 cross:auth.missing_grant a token without the needed grant is refused                    | history_04_test.exs | no             |
| HISTORY-05 | `story`                                | HISTORY-05 story an editor cancels many work orders at once                                        | history_05_test.exs | no             |
| HISTORY-05 | `req:1`                                | HISTORY-05 req:1 only runs not yet started are cancelled                                           | history_05_test.exs | no             |
| HISTORY-05 | `cross:role.none`                      | HISTORY-05 cross:role.none a non-collaborator is refused                                           | history_05_test.exs | no             |
| HISTORY-05 | `cross:auth.mfa_missing`               | HISTORY-05 cross:auth.mfa_missing an editor without MFA on an MFA project is refused               | history_05_test.exs | no             |
| HISTORY-05 | `cross:project.scheduled_for_deletion` | HISTORY-05 cross:project.scheduled_for_deletion a project being deleted is refused                 | history_05_test.exs | no             |
| HISTORY-05 | `cross:auth.missing_grant`             | HISTORY-05 cross:auth.missing_grant a token without the needed grant is refused                    | history_05_test.exs | no             |
| HISTORY-06 | `story`                                | HISTORY-06 story an editor exports history                                                         | history_06_test.exs | no             |
| HISTORY-06 | `req:1`                                | HISTORY-06 req:1 requester is emailed when it is ready; any collaborator can download it           | history_06_test.exs | no             |
| HISTORY-06 | `cross:role.none`                      | HISTORY-06 cross:role.none a non-collaborator is refused                                           | history_06_test.exs | no             |
| HISTORY-06 | `cross:auth.mfa_missing`               | HISTORY-06 cross:auth.mfa_missing an editor without MFA on an MFA project is refused               | history_06_test.exs | no             |
| HISTORY-06 | `cross:project.scheduled_for_deletion` | HISTORY-06 cross:project.scheduled_for_deletion a project being deleted is refused                 | history_06_test.exs | no             |
| HISTORY-06 | `cross:auth.missing_grant`             | HISTORY-06 cross:auth.missing_grant a token without the needed grant is refused                    | history_06_test.exs | no             |
| HISTORY-07 | `story`                                | HISTORY-07 story the service account reads runs, work orders and log lines across projects         | history_07_test.exs | yes            |
| HISTORY-07 | `req:1`                                | HISTORY-07 req:1 the service account must name a project                                           | history_07_test.exs | yes            |
| HISTORY-07 | `cross:role.none`                      | HISTORY-07 cross:role.none a person who is not a collaborator is refused                           | history_07_test.exs | yes            |
| HISTORY-07 | `cross:auth.mfa_missing`               | HISTORY-07 cross:auth.mfa_missing a member without MFA on an MFA project is refused                | history_07_test.exs | yes            |
| HISTORY-07 | `cross:project.scheduled_for_deletion` | HISTORY-07 cross:project.scheduled_for_deletion a project being deleted is refused                 | history_07_test.exs | yes            |
| HISTORY-07 | `cross:auth.missing_grant`             | HISTORY-07 cross:auth.missing_grant a service account token without projects:write is refused      | history_07_test.exs | yes            |

## Untestable lines

| Story                                 | Line                                | Reason                                                                                                                                                                                                                                                                                                                                                          |
| ------------------------------------- | ----------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| HISTORY-06                            | `req:1` (email half, partly)        | The email is checked with `Swoosh.TestAssertions.assert_email_sent/1` after the export request. That only works because the test env runs Oban inline, so a build that sends the email from some other background mechanism (not Oban, or not in the caller's process) would fail it without being wrong. The spec names no route that shows an email was sent. |
| all PAT-only stories (03, 04, 05, 06) | `cross:auth.missing_grant` (partly) | Personal access tokens carry no grants, and the spec names no scope for these routes. The check uses a service account token holding only `credentials:write` and accepts either 403 `insufficient_scope` or 403 `forbidden` (see below).                                                                                                                       |

No story line was left without a test.

## Ambiguous spec readings chosen

1. **`project.scheduled_for_deletion`.** The feature map says "the project is
   not found"; `spec/errors.md` (order of checks, step 4) says a project in the
   path that is scheduled for deletion answers 409 `scheduled_for_deletion`. I
   followed errors.md: routes with `/api/projects/:project_id/` in the path must
   answer 409 `scheduled_for_deletion`. For routes with no project in the path
   (`GET /api/dataclips/:id`, `GET /api/runs/:id/steps`) the spec doesn't say,
   so the check accepts 403 `forbidden`, 404 `not_found` or 409
   `scheduled_for_deletion`, only refusing a success.
2. **`role.none`.** "The project is not found" read through errors.md's "who
   hears 404": a member-less caller gets 403 `forbidden`, never 404.
3. **`auth.mfa_missing`.** "Sent to set up MFA" read as the API's 403
   `forbidden` (errors.md: "Also sent when the project requires MFA you haven't
   set up"; projects.md MFA requirement).
4. **`auth.missing_grant`.** For routes the service account may use (work
   orders, runs, log lines) a token lacking `projects:write` must get 403
   `insufficient_scope` naming `projects:write`, in the body and
   `WWW-Authenticate`. For PAT-only routes the route is closed to that token
   kind and needs no named scope, so 403 with `insufficient_scope` or
   `forbidden` both pass.
5. **HISTORY-01 "search".** Search is the list endpoint's planned additional
   scope (`search`, `search_fields`). The story promises search, so the story
   check uses `search=<part of a work order id>&search_fields=id` together with
   the `state` and `workflow_id` filters.
6. **HISTORY-01 req:1 "shared as a link".** Read as the paged response's
   `links.self` (and `links.next`) carrying the applied filters, so following
   the link as another viewer gives the same view (conventions.md, Pagination).
7. **HISTORY-01 req:2 "listed alongside".** Read as
   `GET /api/projects/:project_id/channel_requests` listing the project's
   channel requests to a viewer, and only that project's.
8. **HISTORY-02.** Runs of a work order through
   `GET /api/projects/:project_id/runs?work_order_id=…` (newest first by
   `inserted_at`), steps through `GET /api/runs/:id/steps` (in the order they
   ran).
9. **HISTORY-03 req:1 "masked".** The secret must not appear anywhere in the
   response, and the masked value must contain `***` (Lightning's scrubber mark,
   as the implementation note says the route must scrub the same way).
10. **HISTORY-03 zero persistence, "nothing to show".** A wiped dataclip in an
    `erase_all` project answers 200 with `wiped_at` set and a `body` that is
    `null` or a map whose values are all `null` ("the body's contents are
    `null`").
11. **HISTORY-04 response.** `{"enqueued": n, "discarded": m}` as a bare JSON
    object at 202, as the spec shows it (no `data` wrapper). A wiped input
    counts in `discarded`. "From the start" is tested by `filter: {"id": …}`
    with no `job_id`; "from a chosen step" by `job_id`, and a new run must start
    from that job.
12. **HISTORY-04 zero persistence.** The work orders' dataclips are wiped (as
    `erase_all` would leave them) as well as the project being `erase_all`, so a
    build may skip on either signal.
13. **HISTORY-05.** Response `{"cancelled": n}` as a bare object at 202. "Not
    yet started" read as state `available` only (runs.md: only a run not yet
    claimed by a worker can be cancelled); `claimed` and `started` runs must
    stay as they were. Run states are checked in the database straight after the
    request, which assumes small sets finish in the request (they do with the
    test env's inline Oban).
14. **HISTORY-06 story state.** The spec says the 202 carries `state`
    `enqueued`. Because the test env runs Oban inline, the check accepts
    `enqueued`, `in_progress` or `completed`.
15. **HISTORY-06 download.** `download_url` is fetched with the viewer's token;
    200 or a redirect (302/303/307, for cloud storage) passes.
16. **HISTORY-07 cross-cutting lines.** The actor of the story is the service
    account, which is never a collaborator and has no MFA. `role.none` and
    `auth.mfa_missing` are checked with a person's token on the same routes.
    `project.scheduled_for_deletion` uses the nested
    `/api/projects/:id/{runs,work_orders}` routes (log lines have no nested
    route), since errors.md only promises 409 for a project in the path.
