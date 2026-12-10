# Decisions: area RUN (running workflows)

General choices that apply to every story below:

- **Version.** `.claude/rules/api.md` says `/api` is v2 and frozen, and a new
  request or response shape goes under `/api/v3`. The spec writes its routes as
  `/api/...`. I followed the repo, as the last commit did for
  `GET /api/projects/:project_id/workflows` (built as `/api/v3/...`): every new
  route here is the spec's path with `/api/v3` in front. Existing v2 reads
  (`/api/log_lines`, `/api/runs/:id`) are reused where they already do the job.
- **Bodies.** v3 bodies are JSON:API resource documents
  (`{"data": {"type", "id"?, "attributes"}}`), read with `Request.document/3`,
  so error pointers are `#/data/attributes/<field>`, not the spec's flat
  `#/<field>`.
- **Token grant.** Every route needs `projects:write`, the grant that already
  covers runs and work orders. A token without it gets 403 `insufficient_scope`.
- **Service account.** The spec says "personal access token" for every write
  here. Running, retrying and naming record a user (`created_by`, the dataclip
  audit's actor), and the service account has none, so it gets 403 `forbidden`
  on every write route; it can still read. Enforced in each controller
  (`person_only/1`) before any lookup, not in the policy, because
  `:run_workflow` and `:edit_workflow` are shared with the web app.
- **Permission.** Roles come from `Lightning.Policies.ProjectUsers` through
  `AuthorizeAction` (grant check) and `LightningWeb.API.Target` (standing, role,
  MFA, scheduled deletion). Writes use `:run_workflow` (owner, admin, editor; or
  a support user with no row on a project allowing support access); naming uses
  `:edit_workflow` (same roles); reads use `:access_project` (any member,
  viewers included).
- **Cross-cutting.** `role.none`: 403 `forbidden` whether or not the record
  exists, and for unknown or malformed ids, as the spec's "who hears 404" table
  says (the feature map says "not found"; the spec's 403 wins).
  `auth.mfa_missing`: 403 `forbidden` (the API can't redirect to MFA setup).
  `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` on every route,
  top-level ones included, because `Decision` answers it the same way for v2's
  `/api/runs/:id`; the feature map says "not found", I kept the repo's existing
  behaviour. `auth.missing_grant`: 403 `insufficient_scope`.

## RUN-01 Editor can run a workflow manually

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/:workflow_id/work_orders
- Status codes: 201 with the work order and `x-meta-work-order-id`,
  `x-meta-run-id` headers. 403 `forbidden` (no standing, viewer, MFA unmet,
  service account). 403 `insufficient_scope`. 404 `not_found` for a workflow not
  in the project (or deleted), 400 `invalid_parameter` for a malformed workflow
  id. 409 `scheduled_for_deletion` for a project scheduled for deletion. 422
  `invalid` with entries: `required` at `job_id` (neither id), `exclusive` at
  `trigger_id` (both), `not_found` at `job_id`/`trigger_id` (not in this
  workflow, or a trigger with no edge), `exclusive` at `body` (body and dataclip
  both), `type` at `body` (not an object), `not_found` at `dataclip_id`
  (unknown, malformed or another project's), `dataclip_wiped` at `dataclip_id`.
  429 `too_many_runs` / 402 `exceeds_limit` from the usage limiter.
- Request fields: `data.type` = `work_orders`; `data.attributes`: `job_id` or
  `trigger_id` (UUID), optional `dataclip_id` (UUID) or `body` (object, default
  `{}`).
- Response fields: `data.type` `work_orders`, `id`, `attributes` `state`,
  `last_activity`, `inserted_at`, `updated_at`, `workflow_id`, `dataclip_id`;
  `links.self` points at `/api/work_orders/:id` (the only route that reads one).
- Migrations: none
- Authorisation: `projects:write` grant; `{:project_users, :run_workflow}` on
  the path's project through `Target.in_project/5`; actor must be a user.
- Unsure about:
  - "Unsaved changes are saved first." In the app the Run button saves the
    editor's changes inside the same transaction. An HTTP client has no unsaved
    state on the server, so I read it as: the run always uses the workflow as
    last saved, and a client saves first with
    `PATCH /api/projects/:project_id/workflows/:id`. Options were (a) that, (b)
    accept a whole workflow in the run request and save it first, (c) accept a
    `lock_version` and refuse a stale one. Chose (a): least new surface, and the
    spec's request has no workflow field. (c) would be a cheap follow-up if
    clients race.
  - Empty input. The spec defaults `body` to `{}`; `WorkOrders.Manual` stores it
    as a new `saved_input` dataclip, as the app does.
  - Cookie route needs both `:edit_workflow` and `:run_workflow`; they hold the
    same roles, so I check only `:run_workflow`.
  - A deleted workflow is 404 (it's no longer in the project), not 409.

## RUN-02 Editor can run a workflow from a chosen step

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/:workflow_id/work_orders (same
    route as RUN-01, with `job_id` naming the step to start from)
- Status codes: as RUN-01.
- Request fields: as RUN-01; `job_id` is the chosen step.
- Response fields: as RUN-01.
- Migrations: none
- Authorisation: as RUN-01.
- Unsure about:
  - The spec has no separate route; a manual run from a job already starts
    there, so jobs upstream don't run. The test proves the run's
    `starting_job_id` is the chosen job and it has no starting trigger. I did
    not run a worker to prove at execution time that the upstream job never
    runs; that is the worker's behaviour given `starting_job_id`.

## RUN-03 Webhook caller can start a workflow by sending a request

- Status: done (behaviour already existed; added tests)
- Routes:
  - POST /i/:trigger_id
  - POST /i/:project_id/:custom_path
- Status codes: 200 `{"work_order_id"}` with `x-meta-work-order-id` and
  `x-meta-run-id`. 403 `trigger_disabled`. 401 `unauthenticated` with no
  credentials on a protected trigger; 404 `not_found` for wrong credentials, an
  unknown trigger or a cron trigger. 413 `content_too_large` over the instance
  limit. 415, 400 `malformed`, 422, 429, 503 as the spec lists.
- Request fields: any JSON body, which becomes the first step's input.
- Response fields: `work_order_id`.
- Migrations: none
- Authorisation: the trigger's webhook auth methods (API key in `x-api-key`, or
  Basic), checked by `LightningWeb.Plugs.WebhookAuth`. No bearer token.
- Unsure about:
  - Nothing new built. The new test asserts the story's promise that existing
    tests didn't: each refusal (disabled, no or wrong credentials, too large)
    leaves no work order, run or dataclip.
  - The size test uses a 1 MB limit and a 2 MB body, as the existing test does.
    With a 1 KB limit and a 5 KB body the request was accepted, so a very small
    `MAX_DATACLIP_SIZE_MB` doesn't seem to bite at the endpoint; I didn't dig
    into why.

## RUN-06 Viewer can inspect a run's logs, input and output

- Status: done (request/response part); live updates not built
- Routes:
  - GET /api/v3/runs/:id
  - GET /api/v3/runs/:id/steps (optional `?job_id=`)
  - GET /api/v3/dataclips/:id
  - GET /api/log_lines?run_id=:id (existing v2 route, reused)
- Status codes: 200. 403 `forbidden` for a caller without access to the run's
  project, and for an unknown or malformed id unless the caller is the service
  account (404 / 400), as `Target.in_project_of/5` decides. 400
  `invalid_parameter` with a `parameter: job_id` entry for a malformed `job_id`.
  409 `scheduled_for_deletion`.
- Request fields: none.
- Response fields: run: `state`, `started_at`, `finished_at`, `priority`,
  `error_type`, `inserted_at`, `work_order_id`, `starting_job_id`,
  `starting_trigger_id`, `created_by_id`, `snapshot_id`. Step: `job_id`,
  `exit_reason`, `error_type`, `started_at`, `finished_at`, `input_dataclip_id`,
  `output_dataclip_id`. Dataclip: `name`, `type`, `project_id`, `wiped_at`,
  `inserted_at`, `updated_at`, `body` (an object, scrubbed of credential values
  for `step_result` and `http_request`; `null` once wiped).
- Migrations: none
- Authorisation: `projects:write` grant; `{:project_users, :access_project}` on
  the record's project; viewers included; the service account may read.
- Unsure about:
  - "Updates live while the run is in progress." The spec's misfits note puts
    following a run (`run:<id>` channel) in a separate realtime surface, not
    this request/response API. Not built; a client polls these routes. Options
    were polling, SSE, or the existing Phoenix channel; polling is the only one
    inside this API's style.
  - "Available in the editor and on the run page" is a UI promise; both can read
    these routes.
  - I put the spec's "planned additional scope" ids on the v3 run as attributes,
    since v3 is a new shape. They could instead be JSON:API relationships, as v3
    workflows do for `project`.
  - Steps are ordered by `started_at` (nulls last), then `inserted_at`.
  - Logs: reused v2 `GET /api/log_lines?run_id=` rather than adding a v3 copy;
    its shape already carries `step_id` and `run_id`.

## RUN-07 Editor can cancel a run that is still queued

- Status: done
- Routes:
  - PATCH /api/v3/runs/:id
- Status codes: 200 with the run. 403 `forbidden` (no standing, viewer, MFA
  unmet, service account; unknown or malformed id to anyone but the service
  account). 409 `scheduled_for_deletion`. 422 `invalid` with `not_allowed` at
  `#/data/attributes/state` for a run a worker has claimed, or any state but
  `cancelled`; `required` there when `state` is missing.
- Request fields: `data.type` `runs`, `data.id` (optional, must match the path),
  `data.attributes.state` = `cancelled`.
- Response fields: the run, as RUN-06.
- Migrations: none
- Authorisation: `projects:write`; `{:project_users, :run_workflow}` on the
  run's project through `Target.in_project_of/5`; actor must be a user.
- Unsure about:
  - No audit event, as today (`Runs.cancel_run/1` takes no actor). The spec
    notes it as a difference but doesn't ask for one.
  - A race between two cancels, or a worker claiming the run mid-request,
    answers the 422 `not_allowed`, not 409 `concurrent_edit`: `cancel_run/1` is
    one atomic update that only touches available runs. The repo's rule asks
    every write route for a stale-write test; I didn't write one (see "Where I
    stopped").

## RUN-08 Editor can retry a run from a chosen step

- Status: done
- Routes:
  - POST /api/v3/runs/:id/retries
- Status codes: 201 with the new run. 403 `forbidden` (as RUN-07). 409
  `scheduled_for_deletion` when the run's workflow has been deleted or the
  project is scheduled for deletion. 422 `invalid` at
  `#/data/attributes/step_id`: `required` (missing or null), `type` (not a
  string), `not_found` (not a step of this run), `dataclip_wiped` (the step's
  input erased, or the project keeps no input/output data). 429 `too_many_runs`
  / 402 `exceeds_limit`.
- Request fields: `data.type` `runs`, `data.attributes.step_id` (UUID).
- Response fields: the new run, as RUN-06 (`work_order_id` is the original work
  order).
- Migrations: none
- Authorisation: `projects:write`; `{:project_users, :run_workflow}` on the
  run's project; actor must be a user and is recorded as `created_by`.
- Unsure about:
  - `project.zero_persistence`: I refuse every retry in an `erase_all` project
    with `dataclip_wiped`, even if the wipe hasn't reached that input yet, as
    the spec says "every retry is refused this way". The alternative was to rely
    only on `wiped_at`.
  - Step id lookup goes through a new `Runs.get_step/2` before
    `WorkOrders.retry/3`, because `retry/3` doesn't return a clean error for a
    step outside the run.
  - `step_id` stays required (the spec lists optional `step_id` as planned
    scope).

## RUN-09 Editor can name a dataclip so it can be reused as input

- Status: done
- Routes:
  - PATCH /api/v3/dataclips/:id
- Status codes: 200 with the dataclip. 403 `forbidden` (no standing, viewer, MFA
  unmet, service account; unknown or malformed id to anyone but the service
  account). 409 `scheduled_for_deletion`. 422 `invalid` at
  `#/data/attributes/name`: `taken` (name used in the project), `type` (not a
  string or null), `required` (missing).
- Request fields: `data.type` `dataclips`, `data.id` optional,
  `data.attributes.name` (string or null; null removes the name).
- Response fields: the dataclip, as RUN-06, with `body`.
- Migrations: none
- Authorisation: `projects:write`; `{:project_users, :edit_workflow}` (owner,
  admin, editor) on the dataclip's project; actor must be a user and is recorded
  in a `label_created` / `label_deleted` audit event by
  `Invocation.update_dataclip_name/3`.
- Unsure about:
  - "Named dataclips are kept when retention erases other data" already holds:
    `Projects.wipe_dataclips_for/1` skips named dataclips. I added a test
    through the `data_retention` Oban job rather than changing code.
  - Reusing it as input is RUN-01's `dataclip_id`.
  - The planned `GET /api/projects/:project_id/dataclips` (to find named
    dataclips) is not built; it isn't required by the story lines.

## Where I stopped

- All seven stories are built and tested. Not done:
  - Live updates for RUN-06 (out of this API's request/response scope; see
    above).
  - Stale-write tests for the new write routes (`.claude/rules/api-tests.md`
    asks for one per write route). Cancel is one atomic conditional update, so a
    race shows as 422 `not_allowed`; run, retry and name insert or update
    without `lock_version`, so there is no `concurrent_edit` path to test
    without adding one.
  - No OpenAPI file update; I didn't find one the rules require for these
    routes, and only `API.md`'s route table was updated.
  - The service-account refusal on writes lives in controllers, not in
    `Lightning.Policies.ProjectUsers`, to avoid changing the web app's policy. A
    cleaner place is a policy rule.
  - `SERVICE_ACCOUNTS.md` not touched.

## Test run

- New tests:
  `mix test test/lightning_web/controllers/api/v3/runs test/lightning_web/controllers/api/v3/dataclips test/lightning_web/controllers/webhooks_controller_refusals_test.exs`:
  41 tests, 0 failures.
- New and neighbouring:
  `mix test test/lightning_web/api test/lightning_web/controllers/api test/lightning_web/controllers/webhooks_controller_test.exs test/lightning_web/controllers/webhooks_controller_refusals_test.exs test/lightning_web/controllers/webhooks_controller_reply_test.exs test/lightning_web/controllers/webhooks_controller_dataclip_test.exs test/lightning_web/controllers/workflow_controller_test.exs test/lightning_web/controllers/dataclip_controller_test.exs test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/runs_test.exs test/lightning/invocation_test.exs test/lightning/work_orders_test.exs`:
  997 tests, 0 failures, 3 skipped.
- `MIX_ENV=test mix compile --warnings-as-errors`: clean. `mix credo --strict`
  on the changed lib files: no new issues.
- One existing test file changed:
  `test/lightning_web/api/sentinel_sweep_test.exs` now names the new top-level
  v3 paths beside their v2 equivalents, as `.claude/rules/api.md` asks for a new
  v3 route. No expectation was loosened: these paths get the same answer as
  `/api/runs/:id`.
