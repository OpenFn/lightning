# DECISIONS: area MONITOR

Built on `4103af7`. All routes are on `/api/v3` and take a bearer token (a
person's API token or a service account token). They share one controller,
`LightningWeb.API.WorkflowHealthController`, with the existing session-only v2
health routes. Counts come from `Lightning.Workflows.Stats` and
`Lightning.DashboardStats`. No migrations.

Shared rules for every route below:

- Authorisation: `{:project_users, :access_project}` through
  `LightningWeb.Plugs.AuthorizeAction` (token grant, before anything is read),
  then `LightningWeb.API.Target` (standing, MFA, scheduled deletion, the id).
  Token grant: `projects:write`, as every other project read on the API today.
  Any member, viewers included, is let in; so is a support user where the
  project allows support access, and the service account.
- Refusals, in the spec's order of checks:
  - 401 from the pipeline for a missing or bad token (`unauthenticated`,
    `invalid_token`).
  - 403 `insufficient_scope` (with `scope: "projects:write"`) for a token
    without the grant, whatever the ids.
  - 403 `forbidden` to a non-member (`role.none`), a superuser who isn't a
    member, and a member who hasn't set up MFA on a project that requires it
    (`auth.mfa_missing`), for an existing, unknown or malformed project id.
  - 404 `not_found` / 400 `invalid_parameter` (path `project_id`) for an unknown
    / malformed project id, only to a superuser or the service account.
  - 409 `scheduled_for_deletion` for a project scheduled for deletion.
  - 404 `not_found` for a workflow that is missing, deleted or in another
    project; 400 `invalid_parameter` (path `workflow_id`) for a malformed one.
  - 400 `invalid_parameter` with a `parameter: days`, `not_allowed` entry for
    `days` other than `1`, `7` or `30`.
  - 400 `invalid_header` for an `x-timezone` that isn't an IANA zone (runs
    routes only), checked after `days`.

## MONITOR-01 Viewer can see a workflow's health

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/workflows/:workflow_id/health/outcomes
  - GET /api/v3/projects/:project_id/workflows/:workflow_id/health/failures
  - GET /api/v3/projects/:project_id/workflows/:workflow_id/health/runs
  - GET /api/v3/projects/:project_id/workflows?include=stats
- Status codes: 200 on success; refusals as in the shared rules above. `include`
  with an unknown value stays 400 `invalid_parameter` with an `invalid_include`
  entry.
- Request fields: `days` (`1`, `7`, `30`; default `7`) on the health routes;
  `x-timezone` header on `health/runs`; `include=stats` (combinable with the
  existing `triggers`, `jobs`, `edges`, ...) and `page`, `page_size` on the
  list.
- Response fields:
  - outcomes: `window {from, to}`, `counts` with every finished work order state
    (`success`, `failed`, `crashed`, `cancelled`, `killed`, `exception`, `lost`,
    `rejected`).
  - failures: `window`,
    `signatures [{count, exit_reason, error_type, job_id, step_name, adaptor}]`,
    largest count first.
  - runs: `window`, `timezone`, `bucket_hours`,
    `buckets [{at, success, failed, crashed, cancelled, killed, exception, lost}]`.
  - list with `include=stats`: each workflow's `attributes.stats`:
    `last_work_order`, `last_failed_work_order` (`{state, updated_at}`),
    `work_orders {success, failed, pending, cancelled}`, `work_orders_count`,
    `failed_work_orders_count`, `runs {success, failed, pending}`, `step_count`,
    `step_success_rate`; and `meta.stats`, the project summary: `work_orders`
    and `runs`, each
    `{total, success, failed, pending, success_rate, failed_percentage}`.
- Migrations: none
- Authorisation: shared rules above.
- Unsure about:
  - The spec gives the three health routes as session-only, on `/api`. The
    stories are for any viewer and the cross-cutting `auth.missing_grant`
    scenario only means something with a token. Options: leave them
    session-only; open the v2 routes to tokens; or add the same paths under
    `/api/v3` with bearer tokens. Chose `/api/v3`, because v2 doesn't change and
    v3 is where new API work goes. The bodies are identical to v2's, so
    `LightningWeb.API.V3.WorkflowHealthJSON` is an empty marker view (a repo
    test requires every v3 controller to swap in a V3 view).
  - "Project summary on the workflow list": the spec plans `include=stats` on
    the list and says the project's metric cards are sums of each workflow's
    counts. Where to put those sums wasn't specified. Chose `meta.stats`,
    computed over every non-deleted workflow in the project, not just the page,
    since the cards describe the project. Each workflow's figures go in
    `attributes.stats`, with the spec's field names rather than
    `DashboardStats`'s.
  - An existing test asserted `include=stats` is refused on v3 (because it was
    planned, not built). This story builds it, so I changed that test to stop
    listing `stats` as refused and to expect it in the allowed list. It still
    refuses `last_run` and the others. This changes a promise rather than
    weakening a check.
  - Token grant: `projects:write` for a read is what the rest of the API does
    today (the spec lists read grants as planned additional scope). Kept it.
  - The spec says the list's stats window is 30 days and not changeable. Kept.

## MONITOR-02 Viewer can see a project's runs and errors over time

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/health/runs
- Status codes: 200; refusals as in the shared rules (no workflow id here).
- Request fields: `days` (`1`, `7` or `30`, default `7`), the changeable period;
  `x-timezone` header (IANA zone; default and `Etc/Unknown` mean UTC).
- Response fields: `window {from, to}`, `timezone`, `bucket_hours`,
  `buckets [{at, success, failed, crashed, cancelled, killed, exception, lost}]`.
  Header `vary: x-timezone`.
- Migrations: none
- Authorisation: shared rules above.
- Unsure about:
  - The spec has no project-level route. Designed one in the spec's style by
    lifting the workflow `health/runs` route to the project:
    `/projects/:project_id/health/runs`, same parameters, same body, same
    buckets (13 two-hour, 15 half-day, 31 daily), same two-minute cache.
  - "Runs and errors": options were a separate errors series, a project-wide
    failures route, or the per-state buckets. Chose per-state buckets: every
    non-`success` final state is an error kind, so a client gets runs and errors
    from one answer. A project-wide `health/failures` (signatures across
    workflows) would be a natural follow-up; not built.
  - "The period can be changed": kept the existing closed set of 1, 7 or 30 days
    rather than free `from`/`to` dates, so buckets stay consistent with the
    workflow chart. Free ranges would need a different bucketing rule.
  - Runs of deleted workflows still count, since they happened in the project.
    Runs in sandboxes don't: a sandbox is its own project.

## MONITOR-03 Viewer can see a workflow's run statistics over a period on the canvas

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/workflows/:workflow_id/health/steps
- Status codes: 200; refusals as in the shared rules.
- Request fields: `days` (`1`, `7` or `30`, default `7`).
- Response fields: `window {from, to}`, `jobs [{job_id, total, counts}]`, where
  `counts` has every step `exit_reason` (`success`, `fail`, `crash`, `cancel`,
  `kill`, `exception`, `lost`) plus `pending` for unfinished steps, `0` when
  none. Busiest job first. Jobs with no steps in the window are left out.
- Migrations: none
- Authorisation: shared rules above.
- Unsure about:
  - The spec has no canvas route. What the canvas needs isn't stated. Options:
    reuse the workflow's runs-over-time route, or per-node figures. Chose
    per-job step counts, because the canvas draws jobs as nodes and that's the
    figure only a canvas can place. The runs-over-time chart is already served
    by MONITOR-01's `health/runs`.
  - Keyed by `job_id` rather than including job names, so a job since deleted
    still has counts and the canvas already knows its own nodes' names.
  - Steps count by when they were created, like runs. Cached for two minutes,
    keyed by workflow and period.
  - An unexpected `exit_reason` from a newer worker still counts, under its own
    key.

## Cross-cutting scenarios

- `role.none`, `auth.mfa_missing`, `project.scheduled_for_deletion`,
  `auth.missing_grant`: covered for every route in
  `test/lightning_web/controllers/api/v3/monitor/who_may_reach_it_test.exs`, and
  the routes were added to `project_mfa_enforcement_test.exs`'s sweep.
- `actor.support`, `actor.service_account`, `actor.superuser`, `record.missing`:
  same file.
- `role.none` in the spec's own terms is "the project is not found". The API's
  answer for that is 403 `forbidden` (the spec's "who hears 404" rule), which is
  what's built.

## Where I stopped

All three stories are built and tested. Left undone, on purpose:

- A project-wide failures route (error signatures across workflows) for
  MONITOR-02. The per-state run buckets cover "errors over time"; signatures
  would say which errors.
- The new v3 routes aren't added to the spec repo (read-only here). They'd need
  entries in `spec/workflows.md` and a project health section.
- `auth.unconfirmed` and `auth.sudo_expired` aren't tested: these are reads, and
  nothing in the stories asks for re-authentication.

## Test run

- `mix test test/lightning_web/controllers/api/v3/monitor`: 20 tests, 0 failures
  (the new tests).
- `mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/workflows test/lightning/dashboard_stats_test.exs test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning_web/auth_test.exs test/lightning_web/live/workflow_live/health_test.exs`:
  1044 tests, 0 failures.
- `MIX_ENV=test mix compile --force`: no warnings.
