# Decisions: area HISTORY (Reviewing history)

Built on `4103af7` against the spec at `OpenFn/lightning-api-spec@cd7628a`.

General choices that apply to every story:

- **Prefix.** The spec gives every route under `/api/...`, so that is where they
  are. `.claude/rules/api.md` says `/api` is v2 and frozen for new _shapes_, but
  allows new endpoints in a released version. None of these routes existed, so
  they are new v2 endpoints, not changed ones. No `/api/v3` copies were made.
- **Token kinds.** The spec lists "personal access token" for every new Private
  route here. The service account holds every role through
  `Scope.holds_role?/2`, so the policy alone would let it in. I added
  `LightningWeb.API.Target.person/1` and every new route asks it right after the
  grant check, answering 403 `forbidden` ("a token kind the route isn't open
  to", errors.md). API.md marks those rows "Not open to the service account".
- **Project scheduled for deletion.** The story map's cross-cutting scenario
  says "the project is not found"; the spec's order of checks (errors.md,
  step 4) says 409 `scheduled_for_deletion`. The existing `Target`/`Scope` code
  answers 409, and I followed the spec. Tested on the channel requests list.
- **MFA missing.** The story map says "actor is sent to set up MFA instead". In
  the API that is 403 `forbidden` (errors.md), which `Target` gives already.
- **Missing grant.** A token without `projects:write` is 403
  `insufficient_scope` from `AuthorizeAction` before anything else.

## HISTORY-01 Viewer can filter and search work orders

- Status: done
- Routes:
  - GET /api/projects/:project_id/work_orders (existing; new filters)
  - GET /api/work_orders (existing; new filters)
  - GET /api/projects/:project_id/channel_requests (new)
- Status codes: 200; 400 `invalid_parameter` for a bad filter (unknown
  `search_fields` value, unknown `sort`, bad date, `channel_id` not a UUID), all
  bad filters in one problem; 403 `forbidden` no standing / unmet MFA / service
  account on channel requests; 403 `insufficient_scope` without
  `projects:write`; 409 `scheduled_for_deletion`; 400 `invalid_parameter`
  `required` when the service account leaves out `project_id` on the top-level
  work order list.
- Request fields: work orders gain `last_activity_after`, `last_activity_before`
  (ISO 8601), `search`, `search_fields` (comma list of `id`, `dataclip_name`,
  `body`, `log`; default all four), `sort` (`inserted_at`, `last_activity`, `-`
  for descending; default stays `-last_activity`). Channel requests take
  `channel_id`, `page`, `page_size`.
- Response fields: work orders unchanged. Channel requests: `type`
  `channel_requests`, `id`, attributes `channel_id`, `request_id`, `state`,
  `path`, `error_message`, `started_at`, `completed_at`; `meta` and `links` as
  other paged lists.
- Migrations: none
- Authorisation: `{:project_users, :access_project}` (any member, viewers
  included) through `AuthorizeAction` then `Target.project/3`.
- Unsure about:
  - "Shared as a link". Options: a saved-view resource, or the list's own
    `links`. Chose `links.self`/`first`/`next` etc., which already carry exactly
    the filters applied (now including `search`, `sort` and the rest), so the
    URL is the shareable view. No new storage.
  - Search reuses the History page's matcher
    (`Invocation.work_order_ids_matching/2` wraps the existing private
    tsquery/ILIKE code), so API and page agree. The spec's "a search counts at
    most 50 matches, and `meta` says when it stopped counting" is not built: the
    list counts every match.
  - "Listed alongside": options were mixing channel requests into the work order
    list, or a sibling list. Chose the spec's sibling route.
    `GET /api/channel_requests/:id` (the detail) is not built, though each
    entry's `self` link points at it as the spec says.
  - `include=runs` on work orders (planned in the spec) is not built; see
    HISTORY-02.

## HISTORY-02 Viewer can see a work order's runs and steps

- Status: done
- Routes:
  - GET /api/runs?work_order_id=:id (existing; the work order's runs)
  - GET /api/runs/:id/steps (new)
- Status codes: 200; 400 `invalid_parameter` for a `job_id` that isn't a UUID;
  403 `forbidden` for a stranger, unmet MFA, the service account, and for an
  unknown or malformed run id to anyone but the service account (who is refused
  anyway); 403 `insufficient_scope`.
- Request fields: `job_id` (optional UUID filter).
- Response fields: `data` list of `steps` with `job_id`, `exit_reason`,
  `error_type`, `started_at`, `finished_at`, `input_dataclip_id`,
  `output_dataclip_id`; `included: []`; `links.self`. Not paged.
- Migrations: none
- Authorisation: `{:project_users, :access_project}` via
  `Target.in_project_of/5` (project found from the run), plus `Target.person/1`.
- Unsure about:
  - Whether "a work order's runs" needed a new route. The existing run list's
    `work_order_id` filter does it, so I tested that instead of building
    `include=runs`.
  - Step order: "in the order they ran" read as `started_at` ascending, nulls
    last, then `inserted_at`.
  - `job_name`/`adaptor` (planned) not added.

## HISTORY-03 Viewer can view a dataclip

- Status: done
- Routes: GET /api/dataclips/:id
- Status codes: 200; 403 `forbidden` for a stranger, unmet MFA, the service
  account, and any unknown or malformed id; 403 `insufficient_scope`.
- Request fields: none
- Response fields: `type` `dataclips`, `id`, attributes `name`, `type`,
  `project_id`, `wiped_at`, `inserted_at`, `updated_at`, `body` (decoded JSON;
  for `http_request`/`kafka` `{"data", "request"}`), `links.self`.
- Migrations: none
- Authorisation: `{:project_users, :access_project}` through
  `Target.in_project_of/5` with the dataclip's `project_id`, plus
  `Target.person/1`.
- Unsure about:
  - Zero persistence, "Nothing to show": options were 404, 204, or 200 with an
    empty body. Chose 200 with `wiped_at` set and `body` `null`, which is what
    the spec describes for a wiped dataclip. For `http_request`/`kafka` the body
    is `{"data": null, "request": null}`, since the SQL wraps the two null
    columns.
  - Masking reuses `DataclipScrubber.scrub_dataclip_body!/1`, the app's
    scrubber, so it masks exactly what the app masks. For basic webhook auth
    that is the password (and the encoded pair), not the username.
  - The cookie route's `If-Modified-Since` support was not carried over.

## HISTORY-04 Editor can retry many work orders at once

- Status: done
- Routes: POST /api/projects/:project_id/work_orders/retries
- Status codes: 202 `{"enqueued", "discarded"}`; 403 `forbidden` (viewer,
  stranger, unmet MFA, service account); 403 `insufficient_scope`; 409
  `scheduled_for_deletion`; 400 `malformed` for a non-object body; 422 `invalid`
  with entries `exclusive` (both), `required` (neither), `unknown_key`, filter
  errors under `#/filter/...`, `too_long` (>100 ids), `type` (bad id),
  `not_found` at `#/job_id`, `mismatch` at `#/job_id`; 429 `too_many_runs` / 402
  `exceeds_limit` from the run limiter; 500 `internal` if Oban insert fails.
- Request fields: `filter` (the list's filters, as a JSON object; `project_id`
  ignored) or `work_order_ids` (≤100 UUIDs); optional `job_id`.
- Response fields: `enqueued`, `discarded`.
- Migrations: none
- Authorisation: `{:project_users, :run_workflow}` (owner, admin, editor), plus
  `Target.person/1`.
- Unsure about:
  - "From the start or from a chosen step": the spec's body has `job_id`, not a
    step id, since a bulk retry spans runs. Kept `job_id`.
  - "Skipped and reported": reported as the `discarded` count only. A list of
    skipped ids was considered and left out to keep the spec's shape.
  - `discarded` is computed as `selected - enqueued`, so with a job it also
    counts work orders whose last run never reached the job (the context
    function drops those from both counts).
  - Ids outside the project are silently ignored (not counted) rather than 422.
  - Mismatch: checked as "every work order is from the job's workflow", which
    covers "more than one workflow".
  - Without a job the retries go to Oban in chunks of 100 (existing behaviour);
    with a job they run in the request.
  - No stale-write test (api-tests.md asks one of every write route); a bulk
    action has no single record whose concurrent edit it could detect.

## HISTORY-05 Editor can cancel many work orders at once

- Status: done
- Routes: POST /api/projects/:project_id/work_orders/cancellations
- Status codes: 202 `{"cancelled": n}`; 403 `forbidden`; 403
  `insufficient_scope`; 409 `scheduled_for_deletion`; 422 `invalid` as for
  retries (no `job_id`).
- Request fields: `filter` or `work_order_ids`.
- Response fields: `cancelled` (runs cancelled).
- Migrations: none
- Authorisation: `{:project_users, :run_workflow}`, plus `Target.person/1`.
- Unsure about:
  - "Large sets are cancelled in the background": not done. The route loops
    `Runs.cancel_available_for_work_orders/3` 100 runs at a time inside the
    request until none are left, so `cancelled` is always an exact run count.
    Options were async with a work order count (what the app does) or sync with
    an exact count; chose exact.
  - Only `available` runs are cancelled (claimed and started are left), which is
    what "not yet started" means here.
  - `PATCH /api/work_orders/:id` (cancel one) not built; not in the story.

## HISTORY-06 Editor can export history

- Status: done
- Routes:
  - POST /api/projects/:project_id/history_exports
  - GET /api/projects/:project_id/history_exports
  - GET /api/projects/:project_id/history_exports/:id
  - GET /api/projects/:project_id/history_exports/:id/download (new; spec names
    it only as `download_url`)
- Status codes: POST 202 with the export (`state` `enqueued`), 403 `forbidden`
  (viewer, stranger, service account), 422 `invalid` (`not_supported` at
  `#/filter/id`, `#/filter/updated_after`, `#/filter/updated_before`, plus
  filter errors and `unknown_key`); GET 200, 403, 404 `not_found` (export in
  another project, to a member); download 200 file, 302 to signed URL on cloud
  storage, 503 `not_ready` before `completed`.
- Request fields: `filter` (optional; missing means every work order).
- Response fields: `history_exports` with `state`, `filename`, `created_by_id`,
  `created_by_name`, `download_url`, `inserted_at`, `updated_at`. List is paged
  with `meta`.
- Migrations: none
- Authorisation: create `{:project_users, :run_workflow}`; read/download
  `{:project_users, :access_project}`; all plus `Target.person/1`.
- Unsure about:
  - The export is built by the existing `ExportWorker`, which takes the History
    page's `SearchParams`. `Invocation.search_params_for_filters/1` translates
    the list filters; `id` and `updated_*` have no equivalent, so they are
    refused with `not_supported` rather than silently dropped (which would widen
    the export).
  - Email: unchanged; the worker emails the requester on completion (tested with
    Oban inline). A failed export still sends no email.
  - Download needs the same bearer token; the old cookie route is untouched.

## HISTORY-07 Service account can read runs, work orders and log lines across projects

- Status: done (already true at the base commit; tests added)
- Routes: GET /api/work_orders, /api/runs, /api/log_lines (with `project_id`),
  GET /api/projects/:project_id/work_orders, /api/projects/:project_id/runs
- Status codes: 200; 400 `invalid_parameter` with a `required` entry at
  `parameter: project_id` when no project is named; 403 `insufficient_scope`
  without `projects:write`.
- Request fields: `project_id` required for the service account.
- Response fields: unchanged.
- Migrations: none
- Authorisation: service account token with `projects:write`;
  `Scope.operator?/1` gives standing on every project.
- Unsure about: nothing new; `Filters` already enforced "must name a project".

## Where I stopped

All seven stories are built and tested. Not done, by choice or for time:

- Search's 50-match cap and its `meta` flag (HISTORY-01).
- `GET /api/channel_requests/:id`, `include=runs` on work orders,
  `PATCH /api/work_orders/:id` (cancel one), `PATCH /api/runs/:id`,
  `POST /api/runs/:id/retries`: in the spec but not in these stories.
- Background cancellation for large sets (HISTORY-05); it runs in the request.
- No audit events are written for bulk retry/cancel (the app writes none
  either).
- No stale-write tests for the bulk POST routes (see HISTORY-04).
- I extended `test/lightning_web/api/sentinel_sweep_test.exs`'s list of
  top-level routes with `/api/runs/:id/steps` and `/api/dataclips/:id`, so a
  person hears 403 there for a malformed id, as on `/api/runs/:id`.

## Test run

- `mix test test/lightning_web/controllers/api/history/`: 44 tests, 0 failures.
- `mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/invocation_test.exs test/lightning/work_orders_test.exs test/lightning/runs_test.exs test/lightning/projects_test.exs test/lightning/channels test/lightning_web/router_test.exs`:
  1215 tests, 1 failure, 3 skipped before the sweep-list change (the sweep
  expected 400 for a malformed id on the new top-level routes); 0 failures in
  `test/lightning_web/api` after it.
- Final: the same command plus
  `test/lightning_web/controllers/project_mfa_enforcement_test.exs` and
  `test/lightning/dataclip_scrubber_test.exs`: 1239 tests, 0 failures, 3 skipped
  (skipped at the base commit too).
  `MIX_ENV=test mix compile --force --warnings-as-errors` is clean;
  `mix credo --strict` on the changed files finds nothing new.
