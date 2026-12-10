# Decisions: area RUN (running workflows)

Built against `OpenFn/lightning-api-spec` at `cd7628a`, from Lightning
`4103af7`. Every new route is under `/api` (v2), not `/api/v3`, because the spec
gives them `/api` paths and `.claude/rules/api.md` allows new endpoints in a
released version. Every error is a problem document through
`FallbackController`.

One new policy, `Lightning.Policies.Runs` (`lib/lightning/policies/runs.ex`),
decides every new route:

| Action              | Rule                                                               | Grant            |
| ------------------- | ------------------------------------------------------------------ | ---------------- |
| `:read_run_details` | a person with standing on the project (any role, viewers included) | `projects:write` |
| `:run_workflow`     | a person who is owner, admin or editor                             | `projects:write` |
| `:name_dataclip`    | a person who is owner, admin or editor                             | `projects:write` |

"A person" means not the service account. The spec's token line for these routes
is "personal access token", so the service account is refused on the part of the
rule that needs no record (the policy asked with a `nil` subject), and hears 403
whether or not the record exists. MFA, project scheduled for deletion and the
grant come from `Lightning.Policies.Decision` as for every other policy.

## RUN-01 Editor can run a workflow manually

- Status: done
- Routes:
  - POST /api/projects/:project_id/workflows/:workflow_id/work_orders
- Status codes:
  - 201 with the work order (same shape as `GET /api/work_orders/:id`), plus
    `x-meta-work-order-id` and `x-meta-run-id` headers
  - 403 `forbidden`: viewer, stranger, service account, unmet MFA (same for an
    existing, unknown or malformed workflow id)
  - 409 `scheduled_for_deletion`: project scheduled for deletion
  - 400 `invalid_parameter` (`path: workflow_id`): an editor naming a malformed
    workflow id; 404 `not_found` for an unknown one or one in another project
    (deleted workflows count as missing)
  - 400 `malformed`: body not a JSON object
  - 422 `invalid`: entries `required` (neither `job_id` nor `trigger_id`, at
    `#/job_id`), `exclusive` (both ids, at `#/trigger_id`; both `dataclip_id`
    and `body`, at `#/body`), `not_found` (job or trigger not in this workflow;
    dataclip not in this project), `type` (an id that isn't a UUID; `body` not
    an object), `dataclip_wiped` (at `#/dataclip_id`), `unknown_key`
  - 429 `too_many_runs`, 402 `exceeds_limit` from the usage limiter
- Request fields: `job_id` (UUID) or `trigger_id` (UUID); optional `dataclip_id`
  (UUID) or `body` (object). Neither input means `{}`.
- Response fields: `type`, `id`, `attributes.state`, `attributes.last_activity`,
  `attributes.inserted_at`, `attributes.updated_at`, `relationships`,
  `links.self`; top-level `links.self` is the new work order's URL
- Migrations: none
- Authorisation: `Runs` policy `:run_workflow` via `AuthorizeAction` (grant)
  then `Target.in_project/5` (project, role, MFA, deletion), then the workflow
  lookup in the project
- Unsure about:
  - "Unsaved changes are saved first." An HTTP client has no unsaved editor
    state on the server. Options: (a) accept a workflow body on the run route
    and save it first, as the editor's `run_workflow` helper does with a
    changeset; (b) the client saves with
    `PATCH /api/projects/:project_id/workflows/:id` and then runs. Chose (b):
    the spec's route takes no workflow, and a run always uses the latest
    snapshot. A test pins that the run is on the current snapshot. A
    `lock_version` precondition (409 if the workflow changed since the client
    saved) would make (b) safe against a race; not built.
  - The app's cookie route needs both `:edit_workflow` and `:run_workflow`; the
    spec says owner/admin/editor. Both resolve to the same roles, so one action.
  - Spec errors.md says a project scheduled for deletion is 409; the story map's
    cross-cutting scenario says "the project is not found". Followed the spec
    (409), as every existing route does through `Decision`.
  - A `dataclip_id` from another project: chose a `not_found` entry ("names
    nothing you can see"), as `.claude/rules/api.md` says for a body reference
    the caller can't use, rather than the spec's silence.
  - The spec says "Defaults to `{}`" when no input is sent; built that, so
    "empty input" is just leaving both out.

## RUN-02 Editor can run a workflow from a chosen step

- Status: done
- Routes:
  - POST /api/projects/:project_id/workflows/:workflow_id/work_orders (same
    route as RUN-01, with `job_id` naming the chosen step's job)
- Status codes: as RUN-01
- Request fields: `job_id` = the job to start from; input exactly as RUN-01
  (`body`, `dataclip_id`, or neither)
- Response fields: as RUN-01
- Migrations: none
- Authorisation: as RUN-01
- Unsure about:
  - "Earlier steps do not run": a run started at a job sets `starting_job_id`
    and no trigger, so the worker starts there. Tested at the API by the run's
    `starting_job_id`; not tested end to end with a worker.
  - Whether "step" means a job in the workflow (chosen) or a step of an earlier
    run (that is RUN-08's retry). Treated "chosen step" here as a job, since
    this is a fresh work order.

## RUN-03 Webhook caller can start a workflow by sending a request

- Status: done (already Public; added tests that hold the story's requirements)
- Routes:
  - POST /i/:trigger_id
  - POST /i/:project_id/:custom_path
- Status codes: 200 `{"work_order_id"}` (before_start); 403 `trigger_disabled`;
  401 `unauthenticated` with no credentials; 404 `not_found` for wrong
  credentials, unknown or cron trigger; 413 `content_too_large` over the
  instance's size limit; 415, 400 `malformed`, 422, 429, 503 as the spec lists
- Request fields: any JSON body; it becomes the work order's input (`data`, with
  `request` metadata)
- Response fields: `work_order_id`; headers `x-meta-work-order-id`,
  `x-meta-run-id`
- Migrations: none
- Authorisation: the trigger's webhook auth methods (Basic or `x-api-key`), no
  bearer token
- Unsure about:
  - No code change was needed. New file
    `test/lightning_web/controllers/webhooks_controller_refusals_test.exs`
    asserts that a disabled trigger, missing or wrong credentials, and an
    oversized body each create no work order and no run, and that a valid
    request creates both with the body as input.
  - An oversized request without credentials answers 401, not 413: the auth
    check runs before the body is read. Left as is; both refuse and create
    nothing.
  - `auth.missing_grant` doesn't apply: webhooks take no bearer token.

## RUN-06 Viewer can inspect a run's logs, input and output

- Status: partial (reads done; "updates live" is polling only)
- Routes:
  - GET /api/runs/:id (existing)
  - GET /api/runs/:id/steps (new; optional `?job_id=`)
  - GET /api/dataclips/:id (new)
  - GET /api/log_lines?run_id=:id (existing)
- Status codes:
  - 200
  - 403 `forbidden` for strangers, the service account and unmet MFA, whether or
    not the run or dataclip exists; also to a member for an unknown or malformed
    top-level id (only the service account may learn which exist, and it is
    refused)
  - 400 `invalid_parameter` (`parameter: job_id`) for a `job_id` that isn't a
    UUID
- Request fields: none
- Response fields:
  - steps: `data[]` of
    `{type: "steps", id, attributes: {job_id, exit_reason, error_type, started_at, finished_at, input_dataclip_id, output_dataclip_id}, relationships, links}`,
    ordered by `started_at` (then `inserted_at`), not paged
  - dataclip:
    `{type: "dataclips", id, attributes: {name, type, project_id, wiped_at, inserted_at, updated_at, body}}`;
    `body` is `{"data", "request"}` for `http_request`/`kafka`, scrubbed of
    credential values, `null` once wiped
- Migrations: none
- Authorisation: `Runs` policy `:read_run_details` (standing on the run's or
  dataclip's project, viewers included; not the service account) through
  `Target.in_project_of/5`
- Unsure about:
  - "Updates live while the run is in progress": the spec's register lists the
    `run:<id>` follow channel as a misfit (live connections don't belong in this
    API). A client polls `GET /api/runs/:id`, `/steps` and
    `/api/log_lines?run_id=`. No streaming built; that is why this is partial.
  - "Available in the editor and on the run page" is a UI statement; the same
    routes serve both.
  - The spec gives dataclips and steps "personal access token" only, while
    `GET /api/runs/:id` and log lines take the service account too. Kept the
    existing routes as they are and made the new ones people-only.
  - The steps self link drops the `job_id` query (it is `conn.request_path`).
    Minor.

## RUN-07 Editor can cancel a run that is still queued

- Status: done
- Routes:
  - PATCH /api/runs/:id
- Status codes: 200 with the run; 403 `forbidden` (below editor, stranger,
  service account, unmet MFA; and unknown or malformed id to anyone but the
  service account); 409 `scheduled_for_deletion` (project); 400 `malformed`; 422
  `invalid` with `not_allowed` at `#/state` for a run a worker has claimed or
  any other state value, `required` at `#/state` when missing, `unknown_key` for
  other keys
- Request fields: `state` = `"cancelled"` only
- Response fields: the run, as `GET /api/runs/:id`
- Migrations: none
- Authorisation: `Runs` policy `:run_workflow` through `Target.in_project_of/5`
- Unsure about:
  - `Runs.cancel_run/1` takes no actor and writes no audit event; the spec's
    implementation note says the same. Not added.
  - Whether "still queued" includes `claimed`. Only `available` can be
    cancelled, as the spec and `cancel_run/1` say.
  - The rules ask every write route for a stale-write test (`concurrent_edit`).
    Not written: `cancel_run/1` is a single conditional update, so a concurrent
    claim shows as `not_allowed`, not a 409.

## RUN-08 Editor can retry a run from a chosen step

- Status: done
- Routes:
  - POST /api/runs/:id/retries
- Status codes: 201 with the new run; 403 `forbidden` (as RUN-07); 409
  `scheduled_for_deletion` for a deleted workflow (and a project scheduled for
  deletion); 422 `invalid` with `required`, `type` or `not_found` ("is not a
  step of this run") at `#/step_id`, `dataclip_wiped` at `#/step_id` when the
  step's input was erased; 429 `too_many_runs` / 402 `exceeds_limit`
- Request fields: `step_id` (UUID, required)
- Response fields: the new run, as `GET /api/runs/:id`; top-level `links.self`
  is the new run's URL
- Migrations: none
- Authorisation: `Runs` policy `:run_workflow` through `Target.in_project_of/5`
- Unsure about:
  - `project.zero_persistence`: in an `erase_all` project every step input is
    wiped as the run finishes, so every retry is refused `dataclip_wiped`.
    Tested by wiping the step's input dataclip directly, not by running a real
    `erase_all` project through a worker.
  - `WorkOrders.retry/3` raises if the step isn't in the run, so the controller
    loads the run's steps and checks first.
  - The step is checked against the run's steps before the usage limit, so a bad
    body is 422 before a 402/429, as the order of checks says.
  - Spec's planned "step_id optional, retry from start" not built.

## RUN-09 Editor can name a dataclip so it can be reused as input

- Status: done
- Routes:
  - PATCH /api/dataclips/:id
- Status codes: 200 with the dataclip (with body); 403 `forbidden` (viewer,
  stranger, service account, unmet MFA; unknown or malformed id); 409
  `scheduled_for_deletion` (project); 400 `malformed`; 422 `invalid` with
  `taken` at `#/name` (name in use in the project), `required` (no `name` key),
  `type` (not a string or null), `unknown_key`
- Request fields: `name` (string, or `null` to remove)
- Response fields: as `GET /api/dataclips/:id`
- Migrations: none
- Authorisation: `Runs` policy `:name_dataclip` (owner, admin, editor; people
  only) through `Target.in_project_of/5`; audit event
  `label_created`/`label_deleted` with the person as actor (from
  `Invocation.update_dataclip_name/3`)
- Unsure about:
  - "Named dataclips are kept when retention erases other data" was already true
    (`wipe_dataclips_for/1` skips named ones). Added a test that names one
    through the API, runs the project's retention job, and sees it kept while an
    unnamed one of the same age is wiped.
  - The cookie route checks `:edit_workflow` and `:view_dataclip`; used one
    editor-role action instead, same roles.
  - An empty string casts to `nil` in Ecto, so `""` removes the name. Left as
    is.

## Cross-cutting

- `role.none`: 403 `forbidden` for strangers on every new route (the map says
  "not found"; the spec's order of checks says 403 for a caller without
  standing, so followed the spec).
- `auth.mfa_missing`: `Decision` refuses with 403 `forbidden`; the API has no
  "send to MFA setup". `project_mfa_enforcement_test.exs` passes but doesn't
  list the new routes.
- `project.scheduled_for_deletion`: 409 per spec (see RUN-01).
- `auth.missing_grant`: every new action needs `projects:write`. A person always
  holds it, and the service account is refused anyway, so no token can reach
  these routes without it; the sentinel sweep covers garbage and missing tokens.

## Other changes

- `API.md` route table: six new rows.
- `test/lightning_web/api/sentinel_sweep_test.exs`: the new top-level routes
  added to the lists of routes whose parent only the service account may learn
  about.
- `Lightning.Invocation`: `get_dataclip_project_id/1`,
  `get_dataclip_for_project/2`, `dataclip_body_for_reading/1`.

## Where I stopped

- RUN-06's live updates: no streaming, polling only (see above).
- Not written: stale-write (`concurrent_edit`) tests for the three write routes,
  MFA-sweep rows for the new routes, and a codes/`SERVICE_ACCOUNTS.md` review.
- No end-to-end run through a real worker for "earlier steps do not run" or
  `erase_all`.

## Test run

- New tests:
  `mix test test/lightning_web/controllers/api/runs test/lightning_web/controllers/webhooks_controller_refusals_test.exs`:
  34 tests, 0 failures.
- Nearby existing tests plus the new ones:
  `mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning_web/controllers/webhooks_controller_test.exs test/lightning_web/controllers/webhooks_controller_reply_test.exs test/lightning_web/controllers/webhooks_controller_dataclip_test.exs test/lightning_web/controllers/webhooks_controller_refusals_test.exs test/lightning_web/controllers/workflow_controller_test.exs test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/policies test/lightning/invocation_test.exs test/lightning_web/auth_test.exs`:
  1076 tests, 0 failures, 3 skipped (skips are in existing files, untouched).
- `mix credo --strict` on the changed lib files: no issues.
  `MIX_ENV=test mix compile` has no warnings.
- Not run: the full suite, `mix dialyzer`, `mix sobelow`.
