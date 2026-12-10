# Decisions: area RUN (running workflows)

Built on `experiment/b-run3-run` from `4103af7`, against the API spec at
`OpenFn/lightning-api-spec@cd7628a`.

Choices that apply to every story:

- **Version.** The spec names every route under `/api/...`, and the repo's rules
  say `/api` (v2) is frozen for _shapes_ but allows _new endpoints_. These are
  all new endpoints, and their responses reuse v2 resource shapes
  (`GET /api/runs/:id`, `GET /api/work_orders/:id`), so I put them in the v2
  `/api` scope at the spec's paths. The other option was `/api/v3/...`, with
  `V3.*JSON` views and `Request.document/3` bodies. I didn't take it, because
  the spec gives `/api` paths and the v3 run/work order shapes don't exist yet.
- **Who may call.** The spec says "personal access token" for every Private
  route here. I added `Lightning.Policies.Runs` with three actions:
  `:read_run_data` (any standing on the project), `:run_workflow` and
  `:name_dataclip` (owner, admin, editor, or support access with no membership
  row, the same as `ProjectUsers`' editor actions). All need `projects:write`
  and refuse the service account in the rule. The service account is also
  refused at `:before_target`, so it gets 403 before any lookup, whether or not
  the id exists.
- **Top-level 404s.** `/api/runs/:id/...` and `/api/dataclips/:id` have the
  instance as parent. Only the service account may learn which exist there, and
  it is refused these routes, so in practice every caller gets 403 for an
  unknown or malformed id. I added these paths to `sentinel_sweep_test.exs`'s
  instance-parent lists, as the rules ask.
- **Cross-cutting scenarios.** `role.none` and `auth.mfa_missing` answer 403
  `forbidden` (the API spec's answer, through `Lightning.Policies.Decision`),
  not "project not found". `project.scheduled_for_deletion` answers 409
  `scheduled_for_deletion`, as `spec/errors.md` orders it. `auth.missing_grant`
  answers 403 `insufficient_scope` naming `projects:write`. Where the feature
  map's wording and the API spec disagree I followed the API spec.
- **Audit.** The spec notes that cancel and retry record no audit event today. I
  didn't add any. Naming a dataclip keeps its existing `label_created` /
  `label_deleted` audit event.

## RUN-01 Editor can run a workflow manually

- Status: done
- Routes:
  - POST /api/projects/:project_id/workflows/:workflow_id/work_orders
- Status codes:
  - 201 with the work order, `x-meta-work-order-id` and `x-meta-run-id` headers
  - 403 `forbidden`: viewer, stranger, service account, member short of MFA
    (same for a real, unknown or malformed workflow id)
  - 403 `insufficient_scope`: service account token without `projects:write`
  - 409 `scheduled_for_deletion`: project scheduled for deletion
  - 400 `invalid_parameter` (path `workflow_id`): malformed id, to an editor
  - 404 `not_found`: unknown or deleted workflow, to an editor
  - 400 `malformed`: body not a JSON object
  - 422 `invalid`, every problem together: `required` at `#/job_id` (no start),
    `exclusive` at `#/trigger_id` (both), `not_found` at `#/job_id` or
    `#/trigger_id`, `exclusive` at `#/body` (body and dataclip_id), `not_found`
    at `#/dataclip_id` (another project's or missing), `dataclip_wiped` at
    `#/dataclip_id`, `type` at `#/body` (not an object) or `#/dataclip_id` (not
    a string), `unknown_key` for any other key
  - 429 `too_many_runs` / 402 `exceeds_limit`: run limits, after validation
- Request fields: `job_id` or `trigger_id` (UUID, one required); `dataclip_id`
  (UUID, optional) or `body` (object, optional); neither input means `{}`
- Response fields: the work order resource as `GET /api/work_orders/:id`
  (`type`, `id`, `attributes.state`, `last_activity`, `inserted_at`,
  `updated_at`), `links.self` is the work order's URL
- Migrations: none
- Authorisation: `Lightning.Policies.Runs` `:run_workflow` via `AuthorizeAction`
  (grant) and `Target.in_project/5` (role, MFA, deletion)
- Unsure about:
  - "Unsaved changes are saved first." The API holds no unsaved state; the
    editor's unsaved changes live in the browser/Y.Doc. Options: accept a
    workflow body to save before running; refuse with 409 `being_edited` when
    the workflow is open; or run the last saved version and leave saving to the
    client's own `PATCH /api/projects/:project_id/workflows/:id`. I chose the
    last, which matches the spec's route (no workflow in the body). The
    requirement is satisfied by the client, not this route.
  - Whether the editor's old cookie route's need for both `:edit_workflow` and
    `:run_workflow` carries over. Both sit on the same roles, so one action.
  - Which `required` pointer to use when neither id is sent. I chose `#/job_id`.
  - The spec says the response is "the work order"; the run's id only comes
    through `x-meta-run-id`. I kept that rather than adding `include=runs`.

## RUN-02 Editor can run a workflow from a chosen step

- Status: done
- Routes:
  - POST /api/projects/:project_id/workflows/:workflow_id/work_orders (with
    `job_id`)
- Status codes: as RUN-01
- Request fields: `job_id` names the step to start from; input as RUN-01
- Response fields: as RUN-01
- Migrations: none
- Authorisation: as RUN-01
- Unsure about:
  - "Step" here means a job in the workflow, not a step of an earlier run (that
    is RUN-08). The run's `starting_job_id` is that job, so earlier jobs have no
    steps and don't run. The test checks the new run has no steps and starts at
    the chosen job.
  - Starting from a later job without input gives it `{}`, not the upstream
    job's output. That is what the editor does today; I didn't infer an input.

## RUN-03 Webhook caller can start a workflow by sending a request

- Status: done (already Public; I added tests for the refusal promises)
- Routes:
  - POST /i/:trigger_id
  - POST /i/:project_id/:custom_path
- Status codes: 200 `{"work_order_id"}`; 403 `trigger_disabled`; 401
  `unauthenticated` (no credentials); 404 `not_found` (wrong credentials,
  unknown or cron trigger); 413 `content_too_large` (over
  `max_dataclip_size_bytes`); 415; 400 `malformed`; 422; 429 limits; 503
- Request fields: any JSON body; becomes the first step's input
- Response fields: unchanged
- Migrations: none
- Authorisation: the trigger's webhook auth methods (`x-api-key` or Basic),
  `LightningWeb.Plugs.WebhookAuth`
- Unsure about:
  - Nothing was built: the existing route already does what the story asks. I
    tightened the existing disabled-trigger, 401 and 413 tests to assert no work
    order or run is created, and added one test that wrong credentials are 404
    with no work order. The success path (work order, run, body as input) was
    already tested in `webhooks_controller_test.exs`.

## RUN-06 Viewer can inspect a run's logs, input and output

- Status: done (polling; no live updates in this API)
- Routes:
  - GET /api/runs/:id/steps
  - GET /api/dataclips/:id
  - GET /api/log_lines?run_id=… (existing, unchanged)
- Status codes:
  - 200
  - 403 `forbidden`: stranger, service account, member short of MFA (same
    `Decision` path; tested on RUN-01), a record in another project, and any
    unknown or malformed id (top-level parent)
  - 400 `invalid_parameter` (parameter `job_id`): `job_id` isn't a UUID
- Request fields: steps take an optional `job_id` filter
- Response fields:
  - steps: `data[]` of `type: "steps"` with `job_id`, `exit_reason`,
    `error_type`, `started_at`, `finished_at`, `input_dataclip_id`,
    `output_dataclip_id`; in the order they started; not paged
  - dataclip: `name`, `type`, `project_id`, `wiped_at`, `inserted_at`,
    `updated_at`, `body` (object; `{"data", "request"}` for `http_request` and
    `kafka`; credential values scrubbed; contents `null` once wiped)
- Migrations: none
- Authorisation: `Lightning.Policies.Runs` `:read_run_data` (project standing,
  viewers included; people only) via `Target.in_project_of/5`
- Unsure about:
  - "Updates live while the run is in progress." The spec files the run follow
    channel as a misfit (`notes/misfits.md`, live connections): this API is
    request/response. A client polls `GET /api/runs/:id`,
    `GET /api/runs/:id/steps` and `GET /api/log_lines?run_id=`. I built no
    streaming route.
  - "Available in the editor and on the run page" is a UI promise; the API
    serves both the same way.
  - Log lines keep their existing grant and service-account access. The new
    routes exclude the service account because the spec lists only personal
    access tokens; that makes logs readable by the service account but steps and
    dataclips not. I left that inconsistency as the spec has it.
  - The body is returned decoded as JSON, which costs memory on large dataclips;
    the cookie route streams text. I followed the spec's object.

## RUN-07 Editor can cancel a run that is still queued

- Status: done
- Routes:
  - PATCH /api/runs/:id
- Status codes:
  - 200 with the run
  - 403 `forbidden`: viewer, stranger, service account, any unknown or malformed
    id
  - 422 `invalid` `not_allowed` at `#/state`: state other than `cancelled`, or a
    run no longer `available`; `required` at `#/state`; `unknown_key`
- Request fields: `state` (must be `"cancelled"`)
- Response fields: the run as `GET /api/runs/:id`, `links.self` its URL
- Migrations: none
- Authorisation: `Lightning.Policies.Runs` `:run_workflow` via
  `Target.in_project_of/5`
- Unsure about:
  - The two `not_allowed` details differ ("can only be cancelled" vs "a worker
    has already claimed this run") so a person can tell them apart; the code is
    the same, as the spec asks.
  - No stale-write test. `Runs.cancel_run/1` locks the row and only updates an
    `available` run, so a run claimed mid-request answers 422, not 409
    `concurrent_edit`. The rules ask every write route for a stale-write test; I
    didn't get to one.

## RUN-08 Editor can retry a run from a chosen step

- Status: done
- Routes:
  - POST /api/runs/:id/retries
- Status codes:
  - 201 with the new run
  - 403 `forbidden`: viewer, stranger, service account, any unknown or malformed
    id
  - 422 `invalid`: `not_found` at `#/step_id` (not in this run), `type` (not a
    string), `required`, `unknown_key`; `dataclip_wiped` at `#/step_id` when the
    step's input has been wiped, or always in an `erase_all` project
  - 409 `scheduled_for_deletion`: the workflow has been deleted
  - 429 `too_many_runs` / 402 `exceeds_limit`
- Request fields: `step_id` (UUID, required)
- Response fields: the new run as `GET /api/runs/:id`
- Migrations: none
- Authorisation: `Lightning.Policies.Runs` `:run_workflow`
- Unsure about:
  - `project.zero_persistence: Refused`. In an `erase_all` project inputs may
    not be wiped yet at the moment of the request, so I refuse every retry there
    explicitly, with the same `dataclip_wiped` entry, rather than relying on
    `wiped_at`.
  - The `dataclip_wiped` detail differs between the two cases ("cannot retry run
    using a wiped dataclip" comes from `WorkOrders.retry/3`'s changeset).
  - A deleted workflow: the spec says 409 `scheduled_for_deletion`; the fallback
    maps `:workflow_deleted` to 404 elsewhere. I followed the spec.
  - `WorkOrders.retry/3` raises when the step isn't in the run, so I check with
    `Runs.step_in_run?/2` first.
  - Planned scope (retry without `step_id`) not built.

## RUN-09 Editor can name a dataclip so it can be reused as input

- Status: done
- Routes:
  - PATCH /api/dataclips/:id
- Status codes:
  - 200 with the dataclip
  - 403 `forbidden`: viewer, stranger, service account, any unknown or malformed
    id
  - 422 `invalid`: `taken` at `#/name` (name used in the project), `type` (not a
    string or null), `required`, `unknown_key`
- Request fields: `name` (string, or `null` to remove it)
- Response fields: as `GET /api/dataclips/:id`
- Migrations: none
- Authorisation: `Lightning.Policies.Runs` `:name_dataclip` (editor and up)
- Unsure about:
  - "Named dataclips are kept when retention erases other data" was already
    true: `Lightning.Invocation.Query.wipe_dataclips/1` skips named ones. I
    tested it through that query rather than the whole retention job.
  - An empty string is cast to `nil` by Ecto, so `""` removes the name like
    `null`. I left it.
  - No stale-write test (rules ask for one on every write route).

## Where I stopped

All seven stories have routes and tests. Not done:

- Stale-write (`concurrent_edit`) tests for the three write routes, which
  `.claude/rules/api-tests.md` asks for.
- `project_mfa_enforcement_test.exs` does not sweep the new routes; MFA is
  tested in the manual run route's own tests only.
- No v3 versions of these routes.
- Live updates for RUN-06 (by design: polling, see above).
- I did not run the full suite, only the API, webhook, policy and nearby
  controller tests.

## Test run

`mix test test/lightning_web/api test/lightning_web/controllers/api test/lightning_web/controllers/webhooks_controller_test.exs test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning_web/controllers/workflow_controller_test.exs test/lightning/policies test/lightning_web/auth_test.exs`

952 tests, 0 failures. This includes my 33 new tests in
`test/lightning_web/controllers/api/runs/` (all passing) and the tightened
webhook tests.

Context tests near the changed modules:
`mix test test/lightning/runs_test.exs test/lightning/invocation_test.exs test/lightning/work_orders_test.exs test/lightning_web/controllers/dataclip_controller_test.exs`:
245 tests, 0 failures, 3 skipped (skip tags in those files; I did not change
them).
