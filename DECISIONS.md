# DECISIONS: area WORKFLOW

Built from base commit `4103af7` against `OpenFn/lightning-api-spec` at
`cd7628a`. Many stories were already served by the Public workflow routes
(`GET`/`POST`/`PATCH`/`PUT` on workflows). For those I wrote tests that pin the
story to the existing route instead of adding a route. New routes follow the
spec's Private and Planned sections where it gives one; where it doesn't, I
designed one and say so below.

Shared across every story (cross-cutting scenarios):

- `role.none`: a non-member gets 403 `forbidden` for an existing record, an
  unknown id and a malformed id alike (`Target`, tested in
  `new_routes_who_may_reach_test.exs`). The story map says "project not found";
  this API answers 403, as `errors.md` "who hears 404" requires.
- `auth.mfa_missing`: 403 `forbidden` through the policy's MFA check; the
  existing `project_mfa_enforcement_test.exs` sweep passes with the new routes.
- `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` (tested on the
  new project-scoped routes).
- `auth.missing_grant`: 403 `insufficient_scope` from `AuthorizeAction`; every
  new route is in `API.md` and checked by `api_doc_grants_test.exs`.

## WORKFLOW-01 Viewer can list a project's workflows

- Status: done
- Routes: GET /api/projects/:project_id/workflows (existing); GET
  /api/v3/projects/:project_id/workflows (existing)
- Status codes: 200; 403 forbidden (no standing); 409 scheduled_for_deletion
- Request fields: none (v3: page, page_size, include)
- Response fields: `workflows` (v2); JSON:API document (v3)
- Migrations: none
- Authorisation: `{:project_users, :access_project}`, grant `projects:write`
- Unsure about: nothing new built; existing tests cover it.

## WORKFLOW-02 Editor can create a blank workflow

- Status: done
- Routes: POST /api/projects/:project_id/workflows (existing)
- Status codes: 201; 403 forbidden (viewer); 422 invalid; 402 exceeds_limit
- Request fields: name, jobs, triggers, edges
- Response fields: workflow
- Migrations: none
- Authorisation: `:create_workflow` (editor and above)
- Unsure about: "blank" means a name and no steps; the graph rules require an
  enabled edge from a trigger only when there are edges to check, which the
  existing tests show.

## WORKFLOW-03 Editor can create a workflow from a template

- Status: done
- Routes: POST /api/projects/:project_id/workflows with `template_id`
- Status codes: 201; 422 invalid with `not_found` at `#/template_id` (unknown or
  malformed id); 422 with `exclusive` if sent with jobs/triggers/edges/yaml; 403
  forbidden (viewer)
- Request fields: template_id, optional name
- Response fields: workflow
- Migrations: none
- Authorisation: `:create_workflow`
- Unsure about: the spec lists `template_id` as planned scope without detail. I
  parse the template's stored v2 YAML (`code`) with the new importer, so a
  template is a YAML import. Without `name`, the workflow takes the template's
  name made unique in the project (`unique_workflow_name`), so creating twice
  from one template doesn't fail on `taken`. Alternatives were copying the
  template's source workflow (it may be in a project the caller can't see) or
  failing on a duplicate name.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes: POST /api/projects/:project_id/workflows with `yaml`
- Status codes: 201; 422 invalid, entries at `#/yaml` with codes `format` (not
  YAML: "is not valid YAML (line L, column C)"), `type` (not a mapping, or not a
  string), `required` (no name, no steps, a step without id), `not_allowed` (a
  trigger type other than webhook/cron); then the normal graph errors; 422
  `exclusive` with jobs/triggers/edges/template_id
- Request fields: yaml (v2 portability YAML, the format `serialize_workflow/1`
  writes), optional name
- Response fields: workflow
- Migrations: none
- Authorisation: `:create_workflow`
- Unsure about: route shape. The spec has no import route. Options: a `yaml` key
  on create, a separate `/workflows/imports` route, or a `text/yaml` body. I
  chose the `yaml` key, which matches the planned `template_id` key and keeps
  JSON bodies everywhere (conventions.md). The reason goes in the entry `detail`
  prefixed with the YAML location (e.g. `steps.2.id can't be blank`); entries
  can't point inside a string. A step's `configuration` (credential key) is
  dropped on import because a key names a credential in the exporting project.
  Server-side YAML parsing is new (`Lightning.Workflows.YamlFormat.V2Import`);
  the editor parses YAML in the browser today.

## WORKFLOW-05 Viewer can open a workflow in the editor

- Status: partial
- Routes: GET /api/projects/:project_id/workflows/:id, GET /api/workflows/:id
  (existing)
- Status codes: 200; 403; 404 for a missing or deleted workflow to a member
- Request fields: none
- Response fields: workflow
- Migrations: none
- Authorisation: `:access_project` to read; writes need `:edit_workflow`, so a
  viewer's PATCH is 403 (tested)
- Unsure about: "read-only for every role on main" is not enforced by the API.
  Lightning's lock (`Workflows.editable_state?/2`, a `:live` workflow is
  read-only outside a sandbox) only applies in the editor channel when
  experimental features are on, and the map assumes every flag off. Enforcing it
  on `/api` PATCH would be tighter validation on frozen v2. The response also
  has no `editable`/permissions field to tell a client it opened read-only; that
  would be a v3 field. Left both undone.

## WORKFLOW-07 Viewer can inspect a step's code and settings

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:id (existing); GET
  /api/projects/:project_id/jobs/:id (existing, name only)
- Status codes: 200; 403; 404
- Request fields: none
- Response fields: jobs[].body, adaptor, project_credential_id,
  keychain_credential_id; edges and triggers settings
- Migrations: none
- Authorisation: `:access_project`
- Unsure about: the jobs route shows only `name`; I treated the workflow object
  as the place to read a step.

## WORKFLOW-08 Viewer can read an adaptor's documentation while viewing a job

- Status: not started
- Routes: none
- Status codes: n/a
- Request fields: n/a
- Response fields: n/a
- Migrations: none
- Authorisation: n/a
- Unsure about: Lightning holds no adaptor documentation. The editor fetches it
  in the browser from the npm package with `@openfn/describe-package`. An API
  route would mean Lightning fetching and caching package docs (e.g.
  `GET /api/adaptors/:name/docs?version=`), which is a new capability, not a
  route over existing code. I judged it out of reach in the time box. The job's
  `adaptor` field already gives the client the specifier to look up.

## WORKFLOW-10 Editor can add a job

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 403 (viewer); 409 being_edited; 422
- Request fields: jobs (full list, new job with a client UUID), edges
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested in `editing_stories_test.exs`.

## WORKFLOW-11 Editor can choose a job's adaptor and version

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 `not_found` for an adaptor the catalogue lacks; 503
  `not_ready` while the catalogue loads
- Request fields: jobs[].adaptor (`@openfn/language-x@version`)
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: I did not add a test of my own: setting a non-default adaptor
  needs the isolated adaptor catalogue setup, and the existing creating/patching
  tests already cover adaptor validation.

## WORKFLOW-12 Editor can attach a credential to a job

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 for a credential not in the project
- Request fields: jobs[].project_credential_id or keychain_credential_id
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested.

## WORKFLOW-13 Editor can write a job's code

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 403; 422
- Request fields: jobs[].body
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none.

## WORKFLOW-14 Editor can remove a job

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 `missing_trigger_edge` if the graph loses its trigger
  edge
- Request fields: jobs and edges without the removed job
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested.

## WORKFLOW-15 Editor can connect steps with a path condition

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 with a `cycle` entry for a cycle
- Request fields: edges[].condition_type (`always`, `on_job_success`,
  `on_job_failure`, `js_expression`), condition_expression, condition_label
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested (success condition, JS condition, cycle refused).

## WORKFLOW-16 Editor can switch off a path

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200
- Request fields: edges[].enabled = false
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: that downstream steps don't run is the worker's behaviour; I
  tested the API stores it, not a run.

## WORKFLOW-17 Editor can configure a webhook trigger

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing); GET
  /api/v3/projects/:project_id/workflows?include=triggers for the URL
- Status codes: 200; 422
- Request fields: triggers[].webhook_reply (`before_start`, `after_completion`),
  webhook_response_config {success_code, error_code}
- Response fields: v3 trigger attribute `webhook_url` (new):
  `/i/:project_id/:custom_path` when a custom path is set, else
  `/i/:trigger_id`; `null` for cron
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: where to show the URL. v2 is frozen, and existing v2 tests
  compare the whole body, so I added `webhook_url` only to the v3 trigger
  resource and updated the two v3 tests that spell out trigger attributes to
  expect it. A legacy bare path (no project prefix) isn't reflected in the URL.

## WORKFLOW-18 Editor can give a webhook trigger a custom URL path

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 (format, taken)
- Request fields: triggers[].custom_path
- Response fields: workflow; v3 `webhook_url` uses it
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested.

## WORKFLOW-19 Admin can add authentication to a webhook trigger

- Status: done
- Routes: GET /api/projects/:project_id/webhook_auth_methods; GET
  /api/projects/:project_id/webhook_auth_methods/:id; PUT
  /api/projects/:project_id/webhook_auth_methods/:id; DELETE
  /api/projects/:project_id/webhook_auth_methods/:id; PUT
  /api/projects/:project_id/triggers/:id/webhook_auth_methods (designed)
- Status codes: list 200; get 200, 403 (below admin), 404, 409
  scheduled_for_deletion; put 201 create / 200 replace, 403 (below admin,
  sandbox, service account), 409 id_taken, 422; delete 204, 409
  scheduled_for_deletion; trigger put 200, 404 unknown trigger, 422 `not_found`
  entry per unusable method id
- Request fields: name, auth_type (`basic`|`api`), username, password; trigger
  route: webhook_auth_method_ids
- Response fields: `data` resource `webhook_auth_methods` with name, auth_type,
  username, api_key_last_characters, triggers [{id, workflow_id}], inserted_at,
  updated_at, links.self; `api_key` only on the 201 for an `api` method
- Migrations: none
- Authorisation: list `:access_project`; the rest `:write_webhook_auth_method`
  (owner, admin), persons only
- Unsure about: (1) The spec puts attachment on the workflow update as
  `webhook_auth_method_ids` on triggers (planned). Wiring that into the workflow
  save is a larger change, so I made a dedicated route over
  `update_trigger_auth_methods/3`. (2) `project.sandbox`: a sandbox's list shows
  the parent's methods, and writes in a sandbox are 403. Whether a sandbox's
  webhooks actually check the parent's methods I did not verify. (3) The spec
  says only the GET of one method needs owner/admin; I followed that. (4)
  Deleting detaches from every trigger at once (tested). (5) PUT is idempotent
  by path id: Lightning used to pick the id, so I added `put_auth_method/4` that
  creates under the path id.

## WORKFLOW-20 Admin can edit a webhook auth method

- Status: done
- Routes: PUT /api/projects/:project_id/webhook_auth_methods/:id
- Status codes: 200; 403 (below admin, sandbox); 422 `not_allowed` for a changed
  auth_type or username; 422 `taken` for a duplicate name
- Request fields: name, password (basic only; left out keeps it)
- Response fields: as WORKFLOW-19
- Migrations: none
- Authorisation: `:write_webhook_auth_method`
- Unsure about: the existing `update_changeset` only changes `name`. The spec
  says a replace keeps a password left out, which implies a sent one changes it,
  so I added `WebhookAuthMethod.replace_changeset/2` that also takes a basic
  method's password and refuses a changed `auth_type`/`username`. Applies to
  every trigger using it because triggers reference the method row.

## WORKFLOW-21 Editor can configure a cron trigger

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 for a bad expression
- Request fields: triggers[].type = cron, cron_expression
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested.

## WORKFLOW-22 Editor can choose which step's output feeds the next cron run

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422 for a job not in the workflow
- Request fields: triggers[].cron_cursor_job_id (`null` = final state of the
  run, the default)
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: on create (and YAML/template import), I now map a client-chosen
  `cron_cursor_job_id` to the job's new UUID, as edges already were.

## WORKFLOW-23 Editor can change a workflow's trigger type

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200
- Request fields: triggers[].type
- Response fields: workflow; the old type's settings come back `null`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested webhook to cron clears webhook_reply and
  custom_path.

## WORKFLOW-28 Editor can turn a workflow on

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 402 exceeds_limit
- Request fields: triggers[].enabled = true
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: Lightning also has a draft/live lifecycle
  (`Workflows.go_live/2`, which enables triggers and records a release), reached
  only from the editor channel. The register maps "triggers_enabled" to PATCH,
  so I used that and didn't add a go-live route.

## WORKFLOW-29 Editor can turn a workflow off

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200
- Request fields: triggers[].enabled = false
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: as WORKFLOW-28 (`switch_to_draft/2` not exposed).

## WORKFLOW-30 Editor can set a workflow's concurrency

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200; 422
- Request fields: concurrency
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested.

## WORKFLOW-31 Editor can turn off job logs for a workflow

- Status: done
- Routes: PATCH /api/projects/:project_id/workflows/:id (existing)
- Status codes: 200
- Request fields: enable_job_logs = false
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: none; tested.

## WORKFLOW-32 Viewer can browse a workflow's past versions

- Status: done
- Routes: GET /api/workflows/:id/snapshots; GET
  /api/workflows/:id/snapshots/:snapshot_id
- Status codes: 200; 403 to a non-member for any id; 404 for an unknown snapshot
  or one of another workflow (to a member)
- Request fields: page, page_size
- Response fields: list `data` [{id, lock_version, inserted_at, latest}],
  `links`; one `snapshot` {id (workflow id), snapshot_id, project_id, name,
  lock_version, latest, positions, inserted_at, jobs, triggers, edges}
- Migrations: none
- Authorisation: `:access_project` on the workflow's project via
  `Target.in_project_of/5`
- Unsure about: the spec says the snapshot is "the workflow object as it was". I
  kept `id` as the workflow id and added `snapshot_id`. Read-only holds because
  there is no write route on a snapshot. I didn't build
  `GET /api/workflows/:id/versions` (hash history), which the spec also lists;
  snapshots are what a person browses. Ordered by lock_version, then
  inserted_at.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:id/yaml (designed)
- Status codes: 200 `text/yaml`; 403; 404
- Request fields: none
- Response fields: the v2 YAML body
- Migrations: none
- Authorisation: `:access_project`
- Unsure about: the spec only has project export (`/api/provision/yaml`). I
  mirrored its shape (a `yaml` path, `text/yaml` body) per workflow. The output
  round-trips through create's `yaml` (tested).

## WORKFLOW-34 Support user can publish a workflow as a template

- Status: done
- Routes: PUT /api/workflows/:id/template; GET /api/workflow_templates
- Status codes: 201 created; 200 replaced; 403 forbidden for anyone but a
  support user who can open the project (owners included); 422
- Request fields: name, description, tags
- Response fields: `template` {id, name, description, tags, workflow_id, code,
  inserted_at, updated_at}; list `data` + `links`, filters `q`, `tags`
- Migrations: none
- Authorisation: `:publish_template` (support user who is a member, or whose
  project allows support access)
- Unsure about: the server builds `code` with `serialize_workflow/1` ("the
  workflow as it is now") rather than taking it from the client, as the spec's
  note suggests. Added `WorkflowTemplates.publish/2` to say created vs updated.

## WORKFLOW-35 Editor can delete a workflow

- Status: done
- Routes: DELETE /api/projects/:project_id/workflows/:id
- Status codes: 204; 403 (viewer); 404; 409 being_edited
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `:delete_workflow` (editor and above)
- Unsure about: the spec says the token must be a personal access token; the
  service account with `projects:write` passes the policy here. I left that to
  the policy rather than adding a person-only check.

## WORKFLOW-36 Editor can edit a workflow in a sandbox

- Status: partial
- Routes: PATCH /api/projects/:sandbox_id/workflows/:id (existing)
- Status codes: as PATCH
- Request fields: as PATCH
- Response fields: workflow
- Migrations: none
- Authorisation: `:edit_workflow` on the sandbox
- Unsure about: "On main, workflows are read-only for every role" is not
  enforced (see WORKFLOW-05): the existing lock is behind experimental features,
  and enforcing on `/api` would break v2. A v3 write route that refuses main
  would be the place. "Edits are saved automatically" is the collaborative
  editor's Y.Doc autosave, a live connection the spec lists as a misfit; the
  HTTP API saves on each PATCH.

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes: POST /api/projects/:project_id/workflows/:id/copies (designed)
- Status codes: 201; 403 (viewer); 404; 422 (e.g. a `taken` name)
- Request fields: optional name
- Response fields: workflow
- Migrations: none
- Authorisation: `:create_workflow`
- Unsure about: route shape (sub-resource `copies` in the spirit of
  `merges`/`retries`); copying within the same project only; every copied
  trigger is off and loses its custom path, so the copy can't take over the
  original's URL or start runs by surprise; webhook auth methods aren't copied.
  Default name is "<name> (copy)", made unique.

## Where I stopped

- WORKFLOW-08 (adaptor docs) not started: Lightning has no server-side docs.
- WORKFLOW-05 and WORKFLOW-36 partial: the "read-only on main" rule isn't
  enforced and no `editable` flag is returned.
- `webhook_auth_method_ids` on the workflow object itself (the spec's planned
  field) isn't built; a dedicated trigger route does the job.
- Not built: `GET /api/workflows/:id/versions`,
  `POST .../workflows/validations`, a stale-write (`concurrent_edit`) test for
  each new write route, and `SERVICE_ACCOUNTS.md`/spec updates.
- WORKFLOW-11 has no new test of mine (catalogue setup).

## Test run

New tests only:

```
mix test test/lightning_web/controllers/api/workflows/deleting_copying_test.exs \
  test/lightning_web/controllers/api/workflows/yaml_and_templates_test.exs \
  test/lightning_web/controllers/api/workflows/editing_stories_test.exs \
  test/lightning_web/controllers/api/workflows/new_routes_who_may_reach_test.exs \
  test/lightning_web/controllers/api/webhook_auth_methods_test.exs
```

40 tests, 0 failures.

New and nearby existing tests:

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning/webhook_auth_methods_test.exs test/lightning/workflow_templates_test.exs \
  test/lightning/workflows test/lightning/workflows_test.exs \
  test/lightning_web/channels/workflow_channel_test.exs
```

1437 tests, 0 failures. Also `project_mfa_enforcement_test.exs`: 13 tests, 0
failures. Existing tests changed: two v3 workflow tests now expect the new
`webhook_url` attribute, and `sentinel_sweep_test.exs` lists the three new
top-level `/api/workflows/:id/...` paths beside `/api/workflows/:id`, as
`.claude/rules/api.md` asks for a new route.
