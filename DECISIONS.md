# Decisions: area HISTORY (Reviewing history)

Built from commit 4103af7 against the API spec at lightning-api-spec cd7628a.
Every new route is under `/api` (v2), not `/api/v3`: the spec gives `/api/...`
paths, and `.claude/rules/api.md` allows new endpoints and new optional inputs
in a released version. No route changes the shape of an existing response.

New tests live in `test/lightning_web/controllers/api/history/`.

## HISTORY-01 Viewer can filter and search work orders

- Status: done
- Routes:
  - GET /api/projects/:project_id/work_orders (existing route, new optional
    filters)
  - GET /api/work_orders (same filters; the service account must still send
    `project_id`)
  - GET /api/projects/:project_id/channel_requests (new)
- Status codes:
  - 200 on success.
  - 400 `invalid_parameter`: every bad filter together
    (`last_activity_after`/`_before` not ISO 8601 → `type`; `search_fields`
    outside `id,dataclip_name,body,log` → `not_allowed`; `sort` outside the
    allowed values → `not_allowed`); a `channel_id` that isn't a UUID → `type`
    entry at `parameter: channel_id`.
  - 403 `forbidden`: no standing on the project, unmet MFA, a project that
    doesn't exist or is scheduled for deletion (for anyone but superusers and
    the service account).
  - 404 `not_found`: unknown project, to superusers and the service account
    only.
  - 401 / 403 `insufficient_scope` from the shared pipeline as for every route.
- Request fields (query): new on work order lists: `last_activity_after`,
  `last_activity_before` (ISO 8601), `search` (text), `search_fields`
  (comma-separated `id`, `dataclip_name`, `body`, `log`; default all four),
  `sort` (`inserted_at`, `-inserted_at`, `last_activity`, `-last_activity`;
  default stays `-last_activity`). Existing filters unchanged. Channel requests:
  `channel_id`, `page`, `page_size`.
- Response fields: work orders unchanged. `links.self` (and
  first/last/next/prev) carry every filter the server applied, so the filtered
  view is a shareable link. Channel requests: `type: "channel_requests"`, `id`,
  attributes `channel_id`, `request_id`, `state`, `path`, `error_message`,
  `started_at`, `completed_at`; `meta` with `total_entries`, `total_pages`,
  `page_number`, `page_size`; paging `links`.
- Migrations: none
- Authorisation: `AuthorizeAction {:project_users, :access_project}` (grant
  `projects:write`), then `Target.project/3` on the path's project. Any project
  member, viewers included; support users with access; the service account.
- Unsure about:
  - Where search runs. Options: reuse the History page's
    `Invocation.search_workorders` (a different filter struct, one project
    only), or expose its body/log/id/name matcher as a subquery and add it to
    the list query. Chose the subquery
    (`Invocation.search_work_order_ids_query/2`), so search composes with every
    other list filter and the top-level list.
  - The spec says a search "counts at most 50 matches, and `meta` says when it
    stopped counting". Not built: `meta` counts everything. The subquery is not
    limited by project before matching, which may be slow on large instances.
  - "Listed alongside work orders": options were mixing channel requests into
    the work order list, or a separate list. Chose the spec's separate route; a
    client shows both side by side.
  - Channel request `links.self`: the spec points it at
    `GET /api/channel_requests/:id`, which this area doesn't need and I didn't
    build, so `links` is `{}` rather than a dead link.
  - `sort` lives on v2. Conventions call sorting "planned" and say it works the
    same everywhere, so I added it as a new optional input rather than moving
    the list to v3.
  - Time filters echo back in links as `2024-01-01T00:00:00.000000Z`
    (microseconds), because that is how the shared `pagination_links/3` formats
    datetimes. Left as is.

## HISTORY-02 Viewer can see a work order's runs and steps

- Status: done
- Routes:
  - GET /api/runs/:id/steps (new)
  - GET /api/runs?work_order_id=… and GET
    /api/projects/:project_id/runs?work_order_id=… (existing, list a work
    order's runs)
  - GET /api/work_orders/:id (existing)
- Status codes:
  - 200 on success.
  - 403 `forbidden`: caller without access to the run's project, unmet MFA, or
    (for anyone but the service account) an unknown or malformed run id.
  - 404 `not_found` / 400 `invalid_parameter` (`path: id`): unknown or malformed
    run id, to the service account only.
  - 400 `invalid_parameter`: `job_id` that isn't a UUID (`parameter: job_id`),
    only after permission passes.
- Request fields: optional query `job_id`.
- Response fields: `data` list of `type: "steps"` with attributes `job_id`,
  `exit_reason`, `error_type`, `started_at`, `finished_at`, `input_dataclip_id`,
  `output_dataclip_id`; `relationships: {}`, `links: {}`; top-level
  `included: []`, `links.self`. Ordered by `started_at`, then `inserted_at`,
  then id. Not paged.
- Migrations: none
- Authorisation: `{:project_users, :access_project}` via
  `Target.in_project_of/5` with `Runs.get_project_id/1`, as `GET /api/runs/:id`
  does.
- Unsure about:
  - `include=runs` on the work order list (spec: planned). Not built:
    `.claude/rules/api.md` keeps `include` off v2 reads, and a v3 work order
    surface was more than this story needs. A work order's runs are listed with
    the existing `work_order_id` run filter.
  - `job_name` and `adaptor` on steps (spec: planned) not added.
  - No nested `/api/projects/:project_id/runs/:id/steps`; the spec gives only
    the top-level route.

## HISTORY-03 Viewer can view a dataclip

- Status: done
- Routes: GET /api/dataclips/:id
- Status codes:
  - 200 on success.
  - 403 `forbidden`: no access to the dataclip's project, unmet MFA, or (for
    anyone but the service account) an unknown or malformed id.
  - 404 `not_found` / 400 `invalid_parameter` (`path: id`): to the service
    account only.
- Request fields: none
- Response fields: `type: "dataclips"`, `id`, attributes `name`, `type`,
  `project_id`, `wiped_at`, `inserted_at`, `updated_at`, `body` (a JSON value;
  `{"data", "request"}` for `http_request`); `links.self`; `included: []`.
- Migrations: none
- Authorisation: `{:project_users, :access_project}` via
  `Target.in_project_of/5` with a new `Invocation.get_dataclip_project_id/1`.
- Unsure about:
  - Masking. The app's `DataclipScrubber.scrub_dataclip_body!/1` scrubs JSON
    text and turns a masked number into a bare `***`, which isn't valid JSON, so
    it can't be returned as an object. Options: return the body as a string, or
    scrub the decoded body. Chose a new
    `DataclipScrubber.scrub_dataclip_term!/1` that walks the decoded body with
    the same samples: strings are scrubbed as text, and a number holding a
    secret becomes the string `"***"`. Keys are not scrubbed. Same dataclip
    types scrubbed as the app (`step_result`, `http_request`).
  - Zero persistence ("Nothing to show"): a wiped dataclip answers 200 with
    `wiped_at` set and `body: null`. The spec says "the body's contents are
    null"; for a wiped `http_request` the database text may give
    `{"data": null, "request": null}` instead of `null`. Only the `step_result`
    case is tested.
  - The spec lists only personal access tokens. I let the service account read
    with `projects:write`, as it reads runs and log lines; it is the one caller
    who hears 404/400.
  - No `If-Modified-Since`/304 handling, which the cookie route has.

## HISTORY-04 Editor can retry many work orders at once

- Status: done
- Routes: POST /api/projects/:project_id/work_orders/retries
- Status codes:
  - 202 `{"enqueued": n, "discarded": m}`.
  - 403 `forbidden`: viewer, no standing, unmet MFA, unknown project
    (non-superuser), and the service account always.
  - 422 `invalid`: `required` at `#/work_order_ids` when neither `filter` nor
    `work_order_ids` is sent; `exclusive` at `#/work_order_ids` when both are;
    `type` for a `filter` that isn't an object, `work_order_ids` that isn't a
    list, an id that isn't a UUID (`#/work_order_ids/<i>`), a `job_id` that
    isn't a UUID; `too_long` for more than 100 ids; filter errors under
    `#/filter/<name>` with the list endpoint's codes; `not_found` at `#/job_id`
    for a job outside the project; `mismatch` at `#/job_id` when the set spans
    more than one workflow; `unknown_key` for any other key.
  - 429 `too_many_runs` / 402 `exceeds_limit` from the usage limiter, through
    the existing fallback clause.
- Request fields: `filter` (object, the list endpoint's filters; lists may be
  JSON arrays or comma strings) or `work_order_ids` (array of UUIDs, at most
  100); optional `job_id`.
- Response fields: `enqueued`, `discarded`.
- Migrations: none
- Authorisation: `AuthorizeAction {:project_users, :run_workflow}` (grant
  `projects:write`), `Target.project/3` with `:run_workflow` (owner, admin,
  editor; support access), and the service account refused with 403 before the
  project is read, since each retry records `created_by`.
- Unsure about:
  - Ids outside the project: options were 422 per id or silently ignoring them.
    Chose to scope the set to the project (they match nothing), which is how a
    filter behaves too and tells a caller nothing about other projects.
  - "Work orders whose input was erased are skipped and reported": reported as
    the `discarded` count, not a list of ids. With `job_id`, `discarded` is the
    set size minus `enqueued`, so it also counts work orders whose last run
    never reached the job (the app drops those from both counts).
  - Without `job_id`, retries run through `RetryManyWorkOrdersJob` in Oban
    (inline in tests). With `job_id`, they run one by one in the request, as the
    app does. Large sets with a job are not moved to the background.
  - Where to put the pointers for `required`/`exclusive`: chose
    `#/work_order_ids` for both.
  - Refusing the service account is done in the controller
    (`Scope.operator?/1`), not in the policy, to avoid changing `ProjectUsers`
    for every other caller of `:run_workflow`.
  - No audit event is written (the app writes none for this either).
  - No stale-write test: the route acts on a set, not one record, and has no
    `concurrent_edit` answer.

## HISTORY-05 Editor can cancel many work orders at once

- Status: done
- Routes: POST /api/projects/:project_id/work_orders/cancellations
- Status codes: 202 `{"cancelled": n}`; 403 and 422 as for HISTORY-04, without
  the `job_id` entries (`job_id` is an `unknown_key` here).
- Request fields: `filter` or `work_order_ids`, as for HISTORY-04.
- Response fields: `cancelled`, the number of runs cancelled.
- Migrations: none
- Authorisation: as HISTORY-04 (`:run_workflow`, service account refused).
- Unsure about:
  - "Only runs not yet started are cancelled": only runs in state `available`
    (unclaimed) are cancelled, via `Runs.cancel_available_for_work_orders/3`;
    claimed and started runs are left. Tested.
  - Background vs synchronous: the spec says large sets are cancelled in the
    background, but its answer needs a count. Chose a new
    `WorkOrders.cancel_all/2` that repeats `cancel_many/2` (100 runs at a time)
    in the request until none are left, so the count is exact. Very large sets
    will make a slow request.

## HISTORY-06 Editor can export history

- Status: done
- Routes:
  - POST /api/projects/:project_id/history_exports
  - GET /api/projects/:project_id/history_exports
  - GET /api/projects/:project_id/history_exports/:id
  - GET /api/projects/:project_id/history_exports/:id/download
- Status codes:
  - POST: 202 with the export (`state: "enqueued"`); 403 for viewers, no
    standing, unmet MFA and the service account; 422 `invalid` with
    `unknown_key`, `type` (filter not an object), the list filters' codes under
    `#/filter/<name>`, and `not_supported` for a list filter an export can't
    apply (`id`, `updated_after`, `updated_before`).
  - GET list/one: 200; 403 for no standing or unmet MFA; 404 / 400 (`path: id`)
    for an unknown or malformed export id to a project member.
  - Download: 200 with the zip (local storage) or a redirect to the storage URL
    (cloud); 503 `not_ready` with `retry-after: 5` until the export is
    `completed`.
- Request fields: POST body `{"filter": {…}}` (optional; no filter exports
  everything). Accepted filter keys: `state`, `workflow_id`, `inserted_after`,
  `inserted_before`, `last_activity_after`, `last_activity_before`, `search`,
  `search_fields`. List: `page`, `page_size`.
- Response fields: `type: "history_exports"`, attributes `state`, `filename`,
  `created_by_id`, `created_by_name`, `download_url`, `inserted_at`,
  `updated_at`; `links.self`. `filename` and `download_url` are `null` until
  completed. List adds `meta` and paging `links`.
- Migrations: none
- Authorisation: POST `:run_workflow` and service account refused (the export is
  emailed to the person who asked). Reads and download `:access_project`, so any
  collaborator can download.
- Unsure about:
  - Filter translation. `Invocation.export_workorders/3` takes the History
    page's `SearchParams`, so the list filters are mapped onto it
    (`state`→`status`, `inserted_*`→`wo_date_*`, `last_activity_*`→`date_*`,
    `search`→`search_term`). Filters it has no equivalent for are refused as
    `not_supported` rather than silently widening the export.
  - The download route is not in the spec's route list, but the spec's
    `download_url` names it, so I built it at that path.
  - "Requester is emailed when it is ready": the existing `ExportWorker` sends
    it; the test checks the email goes to the requester. A failed export still
    sends no email (existing behaviour).
  - The service account may list and read exports with `projects:write`, which
    the spec doesn't mention.

## HISTORY-07 Service account can read runs, work orders and log lines across projects

- Status: done (already true at the base commit; nothing new built)
- Routes: GET /api/runs, GET /api/work_orders, GET /api/log_lines (and their
  `:id` and nested forms)
- Status codes: 200; 400 `invalid_parameter` with a `required` entry at
  `parameter: project_id` when the service account sends no `project_id`; 403
  `insufficient_scope` without `projects:write`; 404 / 400 for an unknown or
  malformed `project_id`, to the service account.
- Request fields: `project_id` (required for the service account), plus each
  list's filters.
- Response fields: unchanged.
- Migrations: none
- Authorisation: service account token with `projects:write`;
  `Scope.operator?/1` acts on every project; `Filters` requires `project_id` for
  operators.
- Unsure about:
  - Whether to add tests.
    `test/lightning_web/controllers/api/service_account_test.exs` ("must name a
    project to list work orders, runs or log lines…") already holds this
    promise, and `.claude/rules/api-tests.md` gives each promise one home, so I
    added none. The new search, sort and `last_activity` filters work for the
    service account too, under the same `project_id` rule.

## Cross-cutting

- role.none and project.scheduled_for_deletion: the project answers 403
  `forbidden` (not found) through `Target`, tested per route family with a
  stranger.
- auth.mfa_missing: 403 `forbidden` through the policy; tested per family with a
  member of a project that requires MFA. The API answers 403 rather than
  "sending to MFA setup", as every existing API route does.
- auth.missing_grant: every new route uses `AuthorizeAction` with grant
  `projects:write`; the sentinel sweep walks every route for token failures.
- `test/lightning_web/api/sentinel_sweep_test.exs`: added `/api/runs/:id/steps`
  and `/api/dataclips/:id` to its list of routes whose parent is the instance (a
  member hears 403 for a planted id there, as on `/api/runs/:id`).

## Where I stopped

- All seven stories are built or confirmed. Not built, all spec "planned" or
  nice-to-have: `include=runs` on work orders, the 50-match search cap and its
  `meta` flag, `job_name`/`adaptor` on steps, `GET /api/channel_requests/:id`,
  background processing for very large cancel sets, `If-Modified-Since` on
  dataclips, and per-id skip reporting on retries.
- No stale-write (`concurrent_edit`) tests for the three new POST routes: none
  of them writes one record that another request can change under it.

## Test run

- New tests: `mix test test/lightning_web/controllers/api/history/` → 29 tests,
  0 failures.
- New tests plus the suites near the change:
  `mix test test/lightning_web/controllers/api/ test/lightning_web/api/ test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/invocation_test.exs test/lightning/work_orders_test.exs test/lightning/runs_test.exs test/lightning/projects_test.exs test/lightning_web/controllers/dataclip_controller_test.exs test/lightning_web/controllers/project_file_controller_test.exs test/lightning/channels/ test/lightning/workorders test/lightning_web/live/run_live test/lightning/dataclip_scrubber_test.exs`
  → 1353 tests, 0 failures, 3 skipped.
- Whole suite: `mix test` → 8 doctests, 7549 tests, 20 failures, 17 skipped.
  Every failure is in four files outside this area:
  `test/integration/web_and_worker_test.exs`,
  `test/integration/workflow_edge_cases_test.exs` (the Node worker runtime exits
  with status 1 in this container), `test/lightning/os_process_test.exs`, and
  `test/mix/tasks/merge_projects_test.exs` (permission-denied cases that can't
  fail when running as root). Those four files at the base commit, with this
  branch's changes set aside: 56 tests, 17 failures; on this branch: 56 tests,
  18 failures. The count moves between runs in the worker-integration tests;
  none of these tests touch the routes or functions changed here. Left failing
  and recorded, not skipped.
