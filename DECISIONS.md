# Decisions: workflow area

Built against `OpenFn/lightning-api-spec` at `cd7628a`. Every route below takes
a personal access token (and, where the policy allows it, the service account)
with the `projects:write` grant, checked by `AuthorizeAction` before anything
else; a token without it gets 403 `insufficient_scope` (cross-cutting
`auth.missing_grant`). Every project-scoped route resolves the project through
`LightningWeb.API.Target`, so `role.none` and a project scheduled for deletion
answer 403 `forbidden` / 409 `scheduled_for_deletion` as the order of checks
says, and unmet project MFA (`auth.mfa_missing`) is 403 `forbidden` (an API
can't "send someone to set up MFA"). New routes live under v2 `/api` because the
spec puts them there; none changes an existing v2 response shape.

Tests for these stories are in
`test/lightning_web/controllers/api/workflow_stories/`.

## WORKFLOW-01 Viewer can list a project's workflows

- Status: done
- Routes: GET /api/projects/:project_id/workflows
- Status codes: 200; 403 `forbidden` for a non-member or unmet MFA; 409
  `scheduled_for_deletion`.
- Request fields: none
- Response fields: `workflows` (array of workflow objects with jobs, triggers,
  edges)
- Migrations: none
- Authorisation: `{:project_users, :access_project}` (any member, support
  access) via `Target.project/3`.
- Unsure about: whether the project list should already leave out deleted
  workflows (spec lists it as planned). Left as is: existing behaviour, not in
  this story.

## WORKFLOW-02 Editor can create a blank workflow

- Status: done
- Routes: POST /api/projects/:project_id/workflows
- Status codes: 201; 403 `forbidden` below editor; 422 `invalid` (`taken` name,
  graph rules); 402 `exceeds_limit` for enabling a trigger over the plan.
- Request fields: `name`, `jobs`, `triggers`, `edges` (client ids)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `{:project_users, :create_workflow}` (editor, admin, owner).
- Unsure about: what "blank" means over the API. A name-only workflow is refused
  by `GraphRules` (`missing_trigger_edge`), and an existing unit test pins that,
  so I did not relax it. I chose: blank = one disabled webhook trigger, one
  placeholder job (`body` is required, so `// Add operations here`) and the edge
  between them, matching what the app's blank canvas creates. Alternative was a
  `blank: true` flag; rejected as a new input that only fills in defaults.

## WORKFLOW-03 Editor can create a workflow from a template

- Status: done
- Routes: POST /api/projects/:project_id/workflows (with `template_id`)
- Status codes: 201; 403; 422 `invalid` with a `not_found` entry at
  `#/template_id` for an unknown or non-UUID id; 422 `exclusive` if sent with
  `code` or `jobs`/`triggers`/`edges`.
- Request fields: `template_id`, optional `name` (wins over the template's)
- Response fields: `workflow`
- Migrations: none
- Authorisation: as create.
- Unsure about: the template's YAML is parsed with the new `YamlFormat.V2Import`
  and gets new ids. Templates carry no credentials, so jobs start with none.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes: POST /api/projects/:project_id/workflows (with `code`)
- Status codes: 201; 403; 422 `invalid`: entry at `#/code` coded `invalid` "is
  not valid YAML (line N, column M)", `type` when it isn't a mapping, `required`
  at `#/code/name` / `#/code/steps` / `#/code/steps/<i>/id`, plus every ordinary
  graph error; 422 `exclusive` with another source.
- Request fields: `code` (v2 YAML, the format export writes), optional `name`
- Response fields: `workflow`
- Migrations: none
- Authorisation: as create.
- Unsure about: route design. The spec has no import route. Options: a separate
  `POST .../workflows/imports`, an `Accept`/`Content-Type: text/yaml` body, or a
  `code` field on create. Chose `code` on create, mirroring the spec's planned
  `template_id`: one create, three mutually exclusive sources. Step
  `configuration` (credential key) is ignored on import because a key needn't
  resolve in the target project. The YAML error detail names line and column but
  never quotes the input.

## WORKFLOW-05 Viewer can open a workflow in the editor

- Status: partial
- Routes: GET /api/projects/:project_id/workflows/:id GET /api/workflows/:id
- Status codes: 200; 403 for a non-member; 404 to a member for a missing/deleted
  workflow.
- Request fields: none
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:access_project` to read; writes need `:edit_workflow`, so a
  viewer's PATCH is 403 (tested).
- Unsure about: "read-only for every role on main". Not enforced: see
  WORKFLOW-36.

## WORKFLOW-07 Viewer can inspect a step's code and settings

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:id GET
  /api/projects/:project_id/jobs/:id
- Status codes: as WORKFLOW-05
- Request fields: none
- Response fields: each job's `body`, `adaptor`, `project_credential_id`,
  `keychain_credential_id`; edges' conditions.
- Migrations: none
- Authorisation: `:access_project`.
- Unsure about: nothing; existing route covers it.

## WORKFLOW-08 Viewer can read an adaptor's documentation while viewing a job

- Status: partial
- Routes: GET /api/projects/:project_id/jobs/:job_id/adaptor_docs
- Status codes: 200; 403 non-member; 404/400 to a member for unknown/malformed
  job id.
- Request fields: none
- Response fields: `adaptor`: `specifier`, `package`, `version`, `docs_url`,
  `source_url`, `package_url`
- Migrations: none
- Authorisation: `:access_project`.
- Unsure about: Lightning doesn't hold adaptor docs; the app fetches them from
  npm in the browser (`@openfn/describe-package`). Options: proxy the docs
  server-side (network, caching, new failure modes) or return where to read
  them. Chose links (the same URLs the app's docs panel shows), so it is
  partial: the docs content itself is not served. Route is my design, nested
  under jobs.

## WORKFLOW-10 Editor can add a job

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (also PUT)
- Status codes: 200; 403 below editor; 404/400 for the workflow id to a
  permitted caller; 409 `being_edited`, `concurrent_edit`; 422 `invalid`.
- Request fields: `jobs` (new job with a UUID you generate), `edges`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `{:project_users, :edit_workflow}`.
- Unsure about: jobs are edited through the whole-workflow PATCH (lists
  replace); there is no per-job write route, as the spec intends.

## WORKFLOW-11 Editor can choose a job's adaptor and version

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10; an adaptor/version not in the catalogue is 422
  `not_found` at `#/jobs/<i>/adaptor`; 503 `not_ready` before the catalogue has
  loaded.
- Request fields: `jobs[].adaptor` as `name@version`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing new.

## WORKFLOW-12 Editor can attach a credential to a job

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10; another project's credential is 422.
- Request fields: `jobs[].project_credential_id` or `keychain_credential_id`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`; the credential must be linked to the project.
- Unsure about: nothing new.

## WORKFLOW-13 Editor can write a job's code

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: `jobs[].body`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing.

## WORKFLOW-14 Editor can remove a job

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: `jobs` without the job, `edges` without its edges
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing.

## WORKFLOW-15 Editor can connect steps with a path condition

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 with a `cycle` entry when the graph would loop; other
  edge rules as 422.
- Request fields: `edges[]`: `source_job_id`/`source_trigger_id`,
  `target_job_id`, `condition_type` (`always`, `on_job_success`,
  `on_job_failure`, `js_expression`), `condition_expression`, `condition_label`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing.

## WORKFLOW-16 Editor can switch off a path

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-15
- Request fields: `edges[].enabled: false`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: "steps after it do not run" is the worker's behaviour; tested
  only that the flag is stored and returned.

## WORKFLOW-17 Editor can configure a webhook trigger

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: `triggers[].webhook_reply` (`before_start`,
  `after_completion`), `webhook_response_config` (`success_code`, `error_code`,
  kept only with `after_completion`)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: "Shows the webhook URL". The workflow object doesn't carry a
  `url`; a client builds it as `/i/:trigger_id` or
  `/i/:project_id/:custom_path`. Adding a `webhook_url` field to v2 triggers
  would be compatible but I left the shared view alone; noted as a gap.

## WORKFLOW-18 Editor can give a webhook trigger a custom URL path

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10; a path used by another workflow in the project
  is 422.
- Request fields: `triggers[].custom_path`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing; tested that `GET /i/:project_id/:custom_path` then
  answers.

## WORKFLOW-19 Admin can add authentication to a webhook trigger

- Status: partial
- Routes: GET /api/projects/:project_id/webhook_auth_methods GET
  /api/projects/:project_id/webhook_auth_methods/:id PUT
  /api/projects/:project_id/webhook_auth_methods/:id PATCH
  /api/projects/:project_id/webhook_auth_methods/:id DELETE
  /api/projects/:project_id/webhook_auth_methods/:id PATCH
  /api/projects/:project_id/workflows/:id (`triggers[].webhook_auth_method_ids`)
- Status codes: PUT 201 create / 200 replace; DELETE 204, 409
  `scheduled_for_deletion` if already scheduled; list 200; 403 below admin for
  get/put/delete, and for any write in a sandbox; 409 `id_taken` for an id
  another project's method holds; 422 `taken` name, length/required errors. On
  the workflow PATCH, sending `webhook_auth_method_ids` below admin is 403; an
  id not in the project is 422 `not_found` at
  `#/triggers/<i>/webhook_auth_method_ids`.
- Request fields: `name`, `auth_type` (`basic`/`api`, create only), `username`
  (basic, create only), `password` (basic)
- Response fields: `data` resource: `type`, `id`, `attributes` (`name`,
  `auth_type`, `username`, `api_key_last_characters`, `triggers` [{id,
  workflow_id}], timestamps; `api_key` only on the 201 that creates an api
  method), `links.self`
- Migrations: none
- Authorisation: list `:access_project`; the rest
  `{:project_users, :write_webhook_auth_method}` (owner, admin). Sandbox refusal
  is checked after permission.
- Unsure about:
  - Sandbox scenario "uses the parent's methods": the list in a sandbox shows
    the parent's (root's) methods, writes are 403, and `webhook_auth_method_ids`
    on a sandbox trigger resolve against the parent. Not done: the webhook
    endpoint itself (`/i/...`) for a sandbox trigger still checks only methods
    joined to that trigger; I did not change request-time auth, so partial.
  - Stepped-up read of the secret (session tokens) is planned in the spec and
    not built.
  - PATCH on the method route comes from `resources`; it behaves as PUT on an
    existing id. Left it rather than hand-listing routes.
  - Path id must be a UUID I accept (spec's PUT-creates); the context gained
    `put_auth_method/4` so the id is honoured. Replace was name-only before; now
    a basic method's password can change too (spec says omitting it keeps it),
    and the update changeset gained the name unique constraint so a duplicate is
    422, not a raise.
  - The workflow PATCH response doesn't echo `webhook_auth_method_ids` (spec
    lists it as planned on the object); the method's `triggers` shows the link.

## WORKFLOW-20 Admin can edit a webhook auth method

- Status: done
- Routes: PUT /api/projects/:project_id/webhook_auth_methods/:id
- Status codes: 200; 403 below admin and in a sandbox; 404 / 400 to an admin for
  missing / malformed id on GET/DELETE; 409 `scheduled_for_deletion` for a
  scheduled method; 422.
- Request fields: `name`, `password` (basic)
- Response fields: as WORKFLOW-19
- Migrations: none
- Authorisation: `:write_webhook_auth_method`.
- Unsure about: "applies to every trigger using it" holds because triggers
  reference the method row. A repeat PUT with no change writes no audit event.

## WORKFLOW-21 Editor can configure a cron trigger

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10; a bad cron expression is 422.
- Request fields: `triggers[].type: "cron"`, `cron_expression`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing.

## WORKFLOW-22 Editor can choose which step's output feeds the next cron run

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10; a cursor job outside the workflow is 422.
- Request fields: `triggers[].cron_cursor_job_id` (null = final state of the
  run)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: on create and YAML import, `cron_cursor_job_id` may name a
  client job id; I added remapping so it follows the job to its new UUID (it
  previously wasn't remapped).

## WORKFLOW-23 Editor can change a workflow's trigger type

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: `triggers[].type`
- Response fields: `workflow` (old type's settings come back null)
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing; `Trigger.validate_by_type` already clears them; tested
  both directions.

## WORKFLOW-28 Editor can turn a workflow on

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10; 402 `exceeds_limit` over the plan.
- Request fields: `triggers[].enabled: true`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: there is no workflow-level on/off field; "on" is the trigger
  being enabled (spec register maps `PUT /workflows/:id/triggers_enabled` to
  this PATCH).

## WORKFLOW-29 Editor can turn a workflow off

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-28
- Request fields: `triggers[].enabled: false`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: tested that the webhook then answers 403 `trigger_disabled`.

## WORKFLOW-30 Editor can set a workflow's concurrency

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: `concurrency` (integer or null)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing.

## WORKFLOW-31 Editor can turn off job logs for a workflow

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: `enable_job_logs`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`.
- Unsure about: nothing.

## WORKFLOW-32 Viewer can browse a workflow's past versions

- Status: done
- Routes: GET /api/workflows/:workflow_id/snapshots GET
  /api/workflows/:workflow_id/snapshots/:snapshot_id GET
  /api/workflows/:workflow_id/versions
- Status codes: 200; 403 `forbidden` to anyone but the service account for an
  unknown/malformed workflow id, and to non-members; 404 / 400 for the snapshot
  id to a member; 404 for another workflow's snapshot.
- Request fields: `page`, `page_size`
- Response fields: snapshots list `data` [{`id`, `lock_version`, `inserted_at`,
  `latest`}], `links`; one snapshot `snapshot` {`id` (workflow), `snapshot_id`,
  `lock_version`, `latest`, `name`, `project_id`, `positions`, `inserted_at`,
  `jobs`, `triggers`, `edges`}; versions `data` [{`hash`, `source`,
  `inserted_at`}], `links`
- Migrations: none
- Authorisation: `:access_project` through `Target.in_project_of/5`.
- Unsure about: the spec says a snapshot is returned as "the workflow object as
  it was"; I put the workflow's id in `id` and the snapshot's in `snapshot_id`
  so it reads like a workflow. Snapshots are ordered by `lock_version` desc
  (spec: newest first). The spec doesn't say whether a deleted workflow's
  history stays readable; `get_workflow_for_project` hides deleted ones, so
  it's 404. "Opening a past version is read-only": there is no write route on
  snapshots.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:workflow_id/yaml
- Status codes: 200 `text/yaml`; 403 non-member; 404/400 to a member.
- Request fields: none
- Response fields: the v2 YAML body
- Migrations: none
- Authorisation: `:access_project`.
- Unsure about: route design (spec has only the project-level
  `/api/provision/yaml`). Chose a `/yaml` sub-route mirroring it, over content
  negotiation on the workflow GET (the JSON pipeline only accepts `json`).
  Errors stay problem documents.

## WORKFLOW-34 Support user can publish a workflow as a template

- Status: done
- Routes: PUT /api/workflows/:workflow_id/template GET /api/workflow_templates
- Status codes: PUT 201 create / 200 update; 403 for everyone but a support user
  who can open the project (owners included); 422 for a missing name etc. GET
  200; 400 `invalid_parameter` for bad query params.
- Request fields: PUT `name`, `description`, `tags`; GET `q`, `tags`
  (comma-separated, all must match), `page`, `page_size`
- Response fields: `data`: `id`, `name`, `description`, `tags`, `workflow_id`,
  `code`, timestamps; list adds `links`
- Migrations: none
- Authorisation: `{:project_users, :publish_template}`; listing needs only the
  token grant.
- Unsure about: the server now builds `code` from the stored workflow
  (`serialize_workflow/1`) as the spec wants, instead of trusting client YAML.
  Listing templates is open to any token holder since templates are
  instance-wide.

## WORKFLOW-35 Editor can delete a workflow

- Status: done
- Routes: DELETE /api/projects/:project_id/workflows/:id
- Status codes: 204; 403 below editor (whatever the id); 404/400 to an editor;
  409 `being_edited` when open in the editor.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `{:project_users, :delete_workflow}`.
- Unsure about: a deleted workflow's webhook answers 403 `trigger_disabled`
  (triggers are disabled and unbound) rather than 404; history (work orders)
  stays. No stale-write test was added for this route.

## WORKFLOW-36 Editor can edit a workflow in a sandbox

- Status: partial
- Routes: PATCH /api/projects/:sandbox_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: as WORKFLOW-10
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow` on the sandbox.
- Unsure about: "On main, workflows are read-only for every role." Enforcing it
  on the v2 PATCH/POST/DELETE would break the frozen v2 contract and the
  existing public route tests that edit on main, and the feature map describes
  v3 with flags off. Options: refuse writes on any project with sandboxes, on
  every non-sandbox project, or only under a v3 write route. I did not enforce
  it, and no v3 write route exists yet. "Edits are saved automatically" is the
  collaborative editor (Yjs channel), a misfit for this API. Tested only that
  editing in a sandbox works and leaves main alone.

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes: POST /api/projects/:project_id/workflows/:workflow_id/copies
- Status codes: 201; 403 below editor; 404/400 to an editor; 422 for unknown
  keys or a taken name; 402 never (copies come over disabled).
- Request fields: optional `name`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `{:project_users, :create_workflow}`.
- Unsure about: route design (not in the spec); followed the spec's
  `POST .../retries` sub-resource style. Copies land in the same project;
  copying across projects (e.g. into a sandbox) wasn't asked. Triggers are
  copied disabled and without custom path so the copy can't fire or steal the
  URL; default name `<name> (copy)`, then `(copy 2)`… Credentials are kept (same
  project).

## Where I stopped

- WORKFLOW-36: main-is-read-only not enforced (see above); autosave is
  editor-only.
- WORKFLOW-19: request-time webhook auth in a sandbox doesn't fall back to the
  parent's methods; stepped-up secret reads not built.
- WORKFLOW-08: links to docs, not docs content.
- WORKFLOW-17: no `webhook_url` field on triggers.
- No stale-write (`concurrent_edit`) tests for the new write routes (delete,
  copy, template PUT, auth method PUT/DELETE), and no
  `project_mfa_enforcement_test.exs` rows for them, though they go through
  `Target` and so the MFA check.
- Test files are story-shaped (`workflow_stories/`) rather than split into the
  repo's per-behaviour family files; a reviewer may want them moved.

## Test run

- `mix test test/lightning_web/controllers/api/workflow_stories/`: 52 tests, 0
  failures.
- `mix test test/lightning_web/api test/lightning_web/controllers/api test/lightning/webhook_auth_methods_test.exs test/lightning/workflow_templates_test.exs test/lightning/workflow_versions_test.exs test/lightning/workflows test/lightning_web/controllers/webhooks_controller_test.exs`:
  1115 tests, 0 failures (includes the new ones, the route sweeps and the API.md
  route-table test).
- `mix credo --strict --all`: no issues beyond existing design suggestions.
  Build compiles with no warnings.
