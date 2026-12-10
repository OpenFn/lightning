# Decisions: area MONITOR

Base commit 4103af7. Spec at OpenFn/lightning-api-spec cd7628a.

At the base commit the three per-workflow health routes already existed
(`LightningWeb.API.WorkflowHealthController`, `Lightning.Workflows.Stats`, with
tests). This branch adds the project-level routes, a per-step route for the
canvas, and `include=stats` on the v3 workflow list. `Workflows.Stats` now takes
either a `%Workflow{}` or a `%Project{}`, so the project routes share the
workflow routes' queries, windows, buckets and caching rather than copying them.

## MONITOR-01 Viewer can see a workflow's health

- Status: done
- Routes:
  - GET /api/projects/:project_id/workflows/:workflow_id/health/outcomes
    (existed)
  - GET /api/projects/:project_id/workflows/:workflow_id/health/failures
    (existed)
  - GET /api/projects/:project_id/workflows/:workflow_id/health/runs (existed)
  - GET /api/v3/projects/:project_id/workflows?include=stats (new: the project
    summary on the workflow list)
- Status codes:
  - Health routes: 200; 401 `unauthenticated` with no session; 403 `forbidden`
    for a non-member, a superuser who isn't a member, unmet MFA, and any id from
    such a caller; 409 `scheduled_for_deletion` for the project; 404 `not_found`
    for an unknown or other-project or deleted workflow (member) or unknown
    project (superuser); 400 `invalid_parameter` for a malformed id (to those
    who may hear it) and for `days` outside 1/7/30 (`not_allowed` entry); 400
    `invalid_header` for a bad `x-timezone` on runs.
  - Workflow list: 200; 401 for no or bad token; 403 `insufficient_scope` for a
    service account without `projects:write`; 403 `forbidden` for a non-member
    or unmet MFA; 409 `scheduled_for_deletion`; 404/400 for an unknown/malformed
    project id to a superuser or service account; 400 `invalid_parameter` with
    an `invalid_include` entry for an unknown include.
- Request fields: health: `days` (1, 7, 30; default 7), header `x-timezone` on
  runs. List: `include=stats` (combinable with the other includes), `page`,
  `page_size`.
- Response fields:
  - Health: as the spec (`window`, `counts`; `window`, `signatures`; `window`,
    `timezone`, `bucket_hours`, `buckets`).
  - List with stats: each workflow resource gets `meta.stats` =
    `last_work_order` and `last_failed_work_order` (`{state, updated_at}`),
    `work_orders` (`success`, `failed`, `pending`, `cancelled`),
    `work_orders_count`, `failed_work_orders_count`, `runs` (`success`,
    `failed`, `pending`), `step_count`, `step_success_rate`. The document's
    `meta.stats` = `work_orders` and `runs`, each
    `{total, success, failed, pending, success_rate, failed_percentage}`, summed
    across every workflow of the project (not only the page). Last 30 days.
- Migrations: none
- Authorisation: health routes take the web app's session cookie and check
  `{:project_users, :access_project}` through `Target.in_project/5` (viewers,
  support users on opted-in projects, MFA enforced). The list keeps its existing
  `AuthorizeAction {:project_users, :access_project}` grant check (service
  account needs `projects:write`) and `Target.project/3`; stats add no new
  permission because they are figures about workflows the caller may already
  list.
- Unsure about:
  - Where the stats go in v3's JSON:API shape. The spec (written v2-flat) says
    `include=stats` "adds a `stats` object to each workflow". Options: an
    attribute, a relationship with records in `included`, or resource `meta`.
    Chose resource `meta.stats`, since they are computed figures, not records or
    stored attributes, and `include` is the spec's chosen parameter. The
    project's metric cards went in the document's `meta.stats`, since the spec
    says the cards are sums across the project's workflows and a client
    shouldn't have to page through everything to add them up.
  - Project totals over all workflows vs. the page. Chose all workflows, so the
    summary doesn't change with paging.
  - The existing test `including_test.exs` asserted `include=stats` was refused
    (the spec lists it as planned). I changed that test because building it is
    this story's requirement, not to get a pass; the refused list there still
    covers `last_run` and other unknown values.
  - Field names: used the spec's `work_order`-style names, not
    `DashboardStats`'s `workorder` ones. The project totals' keys come from
    `DashboardStats.aggregate_project_metrics/1` as-is (both `success_rate` and
    `failed_percentage` on each), which the spec doesn't spell out.
  - `sort` by the stats fields is not built (the spec lists it with
    `include=stats` as planned scope, but the story doesn't need it).

## MONITOR-02 Viewer can see a project's runs and errors over time

- Status: done
- Routes:
  - GET /api/projects/:project_id/health/runs
  - GET /api/projects/:project_id/health/outcomes
  - GET /api/projects/:project_id/health/failures
- Status codes: 200; 401 `unauthenticated` without a session; 403 `forbidden`
  for a non-member (existing, unknown or malformed id alike), unmet MFA, a
  superuser who isn't a member; 409 `scheduled_for_deletion`; 404 `not_found` /
  400 `invalid_parameter` (`path: project_id`) for an unknown / malformed
  project to a superuser; 400 `invalid_parameter` (`not_allowed` at `days`) for
  a period outside 1/7/30; 400 `invalid_header` for a bad `x-timezone` on runs.
- Request fields: `days` (1, 7 or 30, default 7): this is "the period can be
  changed". Header `x-timezone` on runs.
- Response fields: identical to the per-workflow routes, summed across the
  project's workflows: runs
  `{window, timezone, bucket_hours, buckets: [{at, success, failed, crashed, cancelled, killed, exception, lost}]}`;
  outcomes `{window, counts}`; failures
  `{window, signatures: [{count, exit_reason, error_type, job_id, step_name, adaptor}]}`.
- Migrations: none
- Authorisation: web app session; `Target.project/3` with
  `{:project_users, :access_project}`, the same rule as the workflow health
  routes.
- Unsure about:
  - The spec has no route for this story. Designed
    `/api/projects/:project_id/health/*` to mirror the workflow health routes
    one level up, so one chart component can draw either. Errors over time are
    the failure states in the runs buckets; I also added outcomes and failures
    for the project because they cost nothing extra and the project dashboard
    needs the same three charts.
  - Session cookie vs. bearer token vs. `/api/v3`. Options: put these in
    `/api/v3` with a token grant, or beside the existing health routes on the
    session. Chose the session, matching the spec's only precedent for health
    charts (they serve the app's own pages). Consequence: `auth.missing_grant`
    doesn't apply, because these routes take no token. A token-based variant
    would be a v3 route with a `projects:read`-style grant; not built.
  - Which "period" means. Options: the fixed 1/7/30 day set, or free `from`/`to`
    dates. Chose the existing closed set, which the bucket grid is designed
    around; free dates would need a bucket rule the spec doesn't give.
  - Whether deleted workflows count toward the project. Chose yes (their work
    happened in the window); the workflow list's project totals leave them out
    because that list does. Noted in the module doc.

## MONITOR-03 Viewer can see a workflow's run statistics over a period on the canvas

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:workflow_id/health/steps
- Status codes: as the workflow health routes: 200; 401; 403 `forbidden`; 409
  `scheduled_for_deletion`; 404 `not_found` for an unknown or other-project
  workflow (member); 400 `invalid_parameter` for a malformed id or a `days`
  outside 1/7/30.
- Request fields: `days` (1, 7, 30; default 7).
- Response fields:
  `{window: {from, to}, jobs: [{job_id, counts: {success, fail, crash, cancel, kill, exception, lost}, total, success_rate, mean_duration_ms}]}`.
  `success_rate` is a percentage to two decimals of finished steps, `null` with
  none; `mean_duration_ms` is the mean of `finished_at - started_at`, `null`
  when no step had both.
- Migrations: none
- Authorisation: session; `Target.in_project/5` with
  `{:project_users, :access_project}`, the same as the other workflow health
  routes.
- Unsure about:
  - No spec route. "On the canvas" read as: per node (job) figures the editor
    can overlay, keyed by `job_id`. Designed it as a fourth slice of workflow
    health. Options considered: per-edge traversal counts as well (not built;
    edges aren't recorded on steps, so it'd mean inferring paths), and
    per-trigger counts (the work order counts already give that).
  - Counting steps by exit reason, not run state, since a node is a step. Only
    finished steps count; jobs with no finished step in the window are absent
    rather than zero, so a client renders zero for a missing job.
  - Window by step `inserted_at`, matching runs by `inserted_at` in the runs
    chart.
  - Cached like the other slices (keyed on the settled-work-order marker,
    five-minute TTL).

## Where I stopped

All three stories are built and tested. Not done:

- No token-based (`/api/v3`) access to the health routes; they take the app's
  session, like the existing health routes. If v3 wants these for API clients,
  they need a route, a grant and a JSON:API shape.
- `sort` on the stats fields of the workflow list is not built.
- No edge-level canvas statistics.
- The spec repo is not updated with the new routes; only `API.md` here is.

## Test run

- `mix test test/lightning_web/controllers/api/project_health_controller_test.exs test/lightning_web/controllers/api/v3/workflows/stats_test.exs test/lightning_web/controllers/api/v3/workflows/including_test.exs`:
  17 tests, 0 failures.
- Nearby:
  `mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/workflows test/lightning/dashboard_stats_test.exs test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning_web/live/workflow_live`:
  1103 tests, 0 failures, 4 skipped (existing skips, none added).
- `MIX_ENV=test mix compile --warnings-as-errors` is clean; `mix credo --strict`
  on the changed lib files finds no issues.
