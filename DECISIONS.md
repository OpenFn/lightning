# DECISIONS: area MONITOR (Monitoring health)

Base commit `4103af7`. Spec `OpenFn/lightning-api-spec@cd7628a`.

What was already there: the spec's three workflow health routes
(`GET /api/projects/:project_id/workflows/:workflow_id/health/{outcomes,failures,runs}`)
were already live as cookie-only routes, served by
`LightningWeb.API.WorkflowHealthController` over `Lightning.Workflows.Stats`. I
built on that one controller and one stats module for all three stories, so
every health answer shares the same `days` parameter, the same window, the same
caching and the same authorisation.

Common to every route below:

- Two ways in. Each route is served on the web app's session under `/api` (as
  the spec's existing health routes are), and on `/api/v3` to a personal access
  token or a service account token. Both share the controller.
- Authorisation: `{:project_users, :access_project}` through
  `LightningWeb.API.Target` (`Target.project/3` for project routes,
  `Target.in_project/5` for workflow routes). So any project member, viewer
  included, and a support user on a project that allows support access. A
  token's grant is checked first, through `LightningWeb.Plugs.AuthorizeAction`,
  run only when the caller came by token: the service account needs
  `projects:write` (the grant `access_project` asks, as for the project's other
  reads). A person holds every grant.
- Refusals (shared by all routes): 401 `unauthenticated` without a session or
  token; 403 `insufficient_scope` for a token without `projects:write`; 403
  `forbidden` for a non-member (`role.none`), for a project id that doesn't
  exist or isn't a UUID (to a non-instance-wide caller), and for a member
  without MFA on a project that requires it (`auth.mfa_missing`); 409
  `scheduled_for_deletion` for a project scheduled for deletion; on workflow
  routes, 404 `not_found` / 400 `invalid_parameter` (`path: workflow_id`) for a
  missing or malformed workflow, to a member; 400 `invalid_parameter` with a
  `not_allowed` entry at `parameter: days` for a `days` other than 1, 7, 30; 400
  `invalid_header` for an unknown `x-timezone` (runs routes only).
- No migrations for any story.
- `API.md` route table updated (the doc-routes and doc-grants tests hold it to
  the router).

## MONITOR-01 Viewer can see a workflow's health

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:workflow_id/health/outcomes
  (existing, session) GET
  /api/projects/:project_id/workflows/:workflow_id/health/failures (existing,
  session) GET /api/projects/:project_id/workflows/:workflow_id/health/runs
  (existing, session) GET
  /api/v3/projects/:project_id/workflows/:workflow_id/health/outcomes (new,
  token) GET /api/v3/projects/:project_id/workflows/:workflow_id/health/failures
  (new, token) GET
  /api/v3/projects/:project_id/workflows/:workflow_id/health/runs (new, token)
  GET /api/projects/:project_id/health/workflows (new, session) GET
  /api/v3/projects/:project_id/health/workflows (new, token)
- Status codes: 200; refusals as listed above (401, 403 `insufficient_scope`,
  403 `forbidden`, 409 `scheduled_for_deletion`, 404/400 on the workflow id, 400
  `invalid_parameter` for `days`, 400 `invalid_header` for `x-timezone`).
- Request fields: `days` (`1`, `7`, `30`; default `7`) on outcomes, failures,
  runs; `x-timezone` header on runs. `health/workflows` takes none (fixed 30-day
  window, as the workflow list's).
- Response fields: outcomes/failures/runs exactly as spec/workflows.md "Workflow
  health". `health/workflows`:
  `{window: {from, to}, project: {work_orders: {total, success, failed, pending, failed_percentage, success_rate}, runs: {total, success, failed, pending, success_rate, failed_percentage}}, workflows: [{workflow_id, name, last_work_order: {state, updated_at}, last_failed_work_order, work_orders: {success, failed, pending, cancelled}, work_orders_count, failed_work_orders_count, runs: {success, failed, pending}, step_count, step_success_rate}]}`,
  workflows not marked deleted, by name. Field names follow the spec's planned
  `include=stats` (`work_orders`, not `workorders`).
- Migrations: none
- Authorisation: `access_project` as above; viewer is enough.
- Unsure about:
  - Where the "project summary on the workflow list" lives. The spec plans it as
    `include=stats` on `GET /api/projects/:project_id/workflows`. On v3, an
    existing test (`v3/workflows/including_test.exs`, "refuses a list with any
    value it doesn't offer, stats and last_run included") pins `include=stats`
    as refused. I first built `include=stats` on v3 and that test failed.
    Options: change that test (reads as weakening a pinned promise), leave it
    failing, or put the summary on its own route. I chose a separate route,
    `GET .../health/workflows`, in the health family, and reverted the
    `include=stats` work. This departs from the spec's planned shape; a reviewer
    may prefer `include=stats` once that test is retired.
  - Whether the spec's cookie-only health routes should also take tokens. The
    spec says they serve only the web app. The cross-cutting
    `auth.missing_grant` scenario only makes sense with a token, and the stories
    are API stories, so I added `/api/v3` twins. The v3 bodies are the same
    plain objects as v2 (aggregates, not JSON:API resources); the v3 controller
    gets a `V3.HealthJSON` view module only so the version guard test holds.
  - Not paged: a project's workflow list is bounded, and the totals must cover
    all of them anyway.

## MONITOR-02 Viewer can see a project's runs and errors over time

- Status: done
- Routes: GET /api/projects/:project_id/health/runs GET
  /api/projects/:project_id/health/failures GET
  /api/projects/:project_id/health/outcomes GET
  /api/v3/projects/:project_id/health/runs GET
  /api/v3/projects/:project_id/health/failures GET
  /api/v3/projects/:project_id/health/outcomes
- Status codes: 200; refusals as listed in the common section (no workflow id
  here, so no 404 other than an unknown project to an instance-wide caller).
- Request fields: `days` (`1`, `7`, `30`, default `7`): "the period can be
  changed". `x-timezone` header on runs.
- Response fields: the same shapes as the workflow routes, summed across every
  workflow of the project: runs
  `{window, timezone, bucket_hours, buckets: [{at, success, failed, crashed, cancelled, killed, exception, lost}]}`;
  outcomes `{window, counts}`; failures
  `{window, signatures: [{count, exit_reason, error_type, job_id, step_name, adaptor, workflow_id}]}`.
- Migrations: none
- Authorisation: `access_project` on the path's project.
- Unsure about:
  - No spec route. I designed `/api/projects/:project_id/health/*` to mirror the
    workflow health routes one level up, so a client reuses the same parsing and
    charts.
  - "Errors over time": I read it as the runs buckets (which split failed,
    crashed, killed and so on per bucket) plus the failure signatures over the
    chosen period. A per-bucket breakdown of error types was the other option;
    not built.
  - Period: kept the spec's closed set (1/7/30) rather than free `from`/`to`, to
    share the bucket grid and cache. Free ranges would be a later addition.
  - Workflows marked deleted still count: their work orders happened.
  - Caching: project answers are cached on TTL only (5 min, 2 min for runs),
    since the existing change marker is per workflow.
  - `workflow_id` on a failure comes from the live `jobs` table, so it is `null`
    for a job since deleted, and for a rejected work order.

## MONITOR-03 Viewer can see a workflow's run statistics over a period on the canvas

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:workflow_id/health/steps GET
  /api/v3/projects/:project_id/workflows/:workflow_id/health/steps
- Status codes: 200; refusals as in the common section, including 404/400 on the
  workflow id to a member.
- Request fields: `days` (`1`, `7`, `30`, default `7`).
- Response fields:
  `{window: {from, to}, jobs: [{job_id, total, counts: {success, fail, crash, cancel, kill, exception, lost}, mean_duration_ms}]}`.
  One entry per job in the workflow now, zero-filled (`mean_duration_ms` null
  when none ran), plus any job since deleted that ran in the window; busiest
  first.
- Migrations: none
- Authorisation: `access_project` on the path's project, workflow looked up in
  it.
- Unsure about:
  - No spec route. "On the canvas" I took to mean per-node figures the editor
    can draw on each job, so the stats are per job (steps), not per workflow;
    the per-workflow figures are MONITOR-01's.
  - Which steps count: finished steps (exit_reason set) that started in the
    window, on any run of the workflow. Steps still running are left out.
  - Unknown exit reasons count as `fail`.
  - Per-edge or per-trigger figures (e.g. work orders per trigger) were an
    option; not built.

## Where I stopped

All three stories built and tested. Not done:

- No spec pages updated (the spec repo was read-only); the new routes are
  documented here and in `API.md`'s route table only.
- Not added: `include=stats` on the workflow list (see MONITOR-01), free date
  ranges, per-edge canvas stats.
- `sentinel_sweep_test.exs` and `project_mfa_enforcement_test.exs` were run and
  pass, but I didn't add the new routes to any hand-written list in them (they
  walk the router).

## Test run

`mix test test/lightning_web/controllers/api/monitor_health_test.exs`: 15 tests,
0 failures.

`mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/workflows test/lightning/dashboard_stats_test.exs`:
980 tests, 0 failures.

`mix test test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning_web/api/sentinel_sweep_test.exs test/lightning_web/live/workflow_live`:
140 tests, 0 failures, 4 skipped (skips pre-existing).
