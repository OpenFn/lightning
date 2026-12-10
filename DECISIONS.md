# Decisions: area WORKFLOW (Building workflows)

Base commit 4103af7. Spec: OpenFn/lightning-api-spec at cd7628a.

Cross-cutting choices, which apply to every story below:

- **Where the routes live.** The spec's paths are under `/api/...` and its
  bodies are flat objects. The repo's `.claude/rules/api.md` says `/api` is v2
  and frozen, with new shapes under `/api/v3` (JSON:API documents). The same
  rule allows new endpoints and new optional inputs in a released version, so I
  built every new route at the spec's `/api/...` path in the spec's flat shape,
  as additions to v2. I didn't build `/api/v3` twins; doing so means a
  `V3.*JSON` view and `Request.document/3` per route, and the spec doesn't
  describe v3 shapes.
- **Token grant.** Every route takes `projects:write` (the workflows family's
  grant), through `AuthorizeAction`; permission then goes through `Target`, so
  the order of checks (scope, 403, 409 project, 400/404 id, 422) is the shared
  one.
- **Cross-cutting scenarios** (`role.none`, `auth.mfa_missing`,
  `project.scheduled_for_deletion`, `auth.missing_grant`) come from
  `Target`/`Decision` for every route here: no standing is 403 `forbidden` (the
  spec's "not found" for `role.none` is how errors.md tells it apart: a caller
  who may not learn which records exist hears 403), unmet MFA is 403, a project
  scheduled for deletion is 409 `scheduled_for_deletion`, a token without the
  grant is 403 `insufficient_scope`. The repo's sweep tests
  (`sentinel_sweep_test.exs`, `project_mfa_enforcement_test.exs`) walk the new
  routes; I added the new top-level `/api/workflows/:id/...` paths to the
  sweep's "no standing on the parent" list, as the rule for adding a route asks.
- **Read-only on main (WORKFLOW-05, -36).** Lightning already has a rule,
  `Workflows.editable_state?/2`: a `:live` workflow is read-only on its own
  project, editable in a sandbox, and drafts are always editable. The editor
  applies it only behind the experimental-features flag. I applied it to
  `PATCH`/`PUT` on the API without the flag (403 `forbidden`). Options I saw:
  (a) read-only for every workflow on main, as the story literally says; (b)
  Lightning's existing live/draft rule; (c) nothing. I chose (b) because (a)
  would make WORKFLOW-02/10-31 ("Editor can …", v2.x stories) impossible on
  main, and (b) is the rule Lightning already encodes. This tightens a v2 route
  for live workflows, which the versions rule calls breaking; it's flagged here
  for a human decision.

## WORKFLOW-01 Viewer can list a project's workflows

- Status: done (already in Lightning; tested in `building_test.exs`)
- Routes: GET /api/projects/:project_id/workflows GET
  /api/workflows?project_id=:project_id
- Status codes: 200; 403 `forbidden` (no standing, unmet MFA); 409
  `scheduled_for_deletion`; 403 `insufficient_scope`
- Request fields: none
- Response fields: `workflows` [workflow object: id, name, project_id,
  concurrency, enable_job_logs, positions, inserted_at, updated_at, jobs,
  triggers, edges]
- Migrations: none
- Authorisation: `{:project_users, :access_project}` (any member, support access
  counts)
- Unsure about: nothing new built.

## WORKFLOW-02 Editor can create a blank workflow

- Status: done (existing route; tested)
- Routes: POST /api/projects/:project_id/workflows
- Status codes: 201; 403 `forbidden` (viewer, no standing); 422 `invalid`
  (`taken` name, graph rules); 402 `exceeds_limit`
- Request fields: name, jobs, triggers, edges (client ids)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `{:project_users, :create_workflow}` (editor and above)
- Unsure about: a truly empty workflow (no trigger) is refused by `GraphRules`
  (`missing_trigger_edge`). Options: relax the rule for an empty graph, or treat
  "blank" as what the editor makes (one webhook trigger and one empty job). I
  chose the latter and didn't change the rule.

## WORKFLOW-03 Editor can create a workflow from a template

- Status: done
- Routes: GET /api/workflow_templates POST /api/projects/:project_id/workflows
  (with `template_id`)
- Status codes: list 200; create 201; 422 `invalid` with `not_found` at
  `#/template_id` for an unknown or malformed template id; 422 `exclusive` when
  sent with `jobs`/`triggers`/`edges` or with `yaml`; 403 for viewers
- Request fields: list: `q`, `tags` (comma-separated, all must match), `page`,
  `page_size`. Create: `template_id`, optional `name` (wins over the template's)
- Response fields: list: `data` [id, name, description, tags, workflow_id, code,
  positions, inserted_at, updated_at], `meta`, `links`; create: `workflow`
- Migrations: none
- Authorisation: list needs only the grant (templates are instance-wide); create
  is `:create_workflow`
- Unsure about: the spec says templates are for "personal access token"; I also
  let the service account list them, since it holds the grant and templates hide
  nothing. The template's YAML is parsed by a new `YamlFormat.V2Import` (see
  WORKFLOW-04). A name clash is a 422 `taken` rather than an auto-suffixed name,
  as for any create.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes: POST /api/projects/:project_id/workflows (with `yaml`)
- Status codes: 201; 422 `invalid` with a `format` entry at `#/yaml` ("is not
  valid YAML (line L, column C)"), an `invalid` entry for YAML that isn't a
  workflow, `type` for a non-string, `exclusive` when sent with
  `jobs`/`triggers`/`edges`; graph-rule and field errors as for any create
- Request fields: `yaml` (v2/CLI-aligned workflow YAML, the format export
  writes), optional `name`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:create_workflow`
- Unsure about: route shape. Options: a separate `POST .../workflows/imports`, a
  YAML request body (the spec's 415 rule refuses non-JSON bodies), or a `yaml`
  field on create. I chose the field, mirroring the spec's planned
  `template_id`. Lightning had no server-side v2 workflow parser, so I wrote
  `Lightning.Workflows.YamlFormat.V2Import`; it ignores a job's `configuration`
  (a credential key from another project) and reads `cron_cursor` as a step id.
  The YAML parser's line and column are in the detail; the detail never quotes
  the text.

## WORKFLOW-05 Viewer can open a workflow in the editor

- Status: done (read existing; read-only rule added)
- Routes: GET /api/projects/:project_id/workflows/:id GET /api/workflows/:id
- Status codes: 200; 404 for a missing or deleted workflow to members; 403
  otherwise; PATCH by a viewer 403; PATCH of a live workflow on main 403 for
  every role
- Request fields: none
- Response fields: `workflow`
- Migrations: none
- Authorisation: read `:access_project`; write `:edit_workflow` plus
  `Workflows.editable_state?/2`
- Unsure about: see "Read-only on main" above. The response carries no
  `read_only`/abilities flag; a client learns it from its role or a 403. Adding
  one would mean a caller-specific field on the shared v2 workflow object.

## WORKFLOW-07 Viewer can inspect a step's code and settings

- Status: done (existing)
- Routes: GET /api/projects/:project_id/workflows/:id (jobs carry body, adaptor,
  credential ids); GET /api/projects/:project_id/jobs/:id
- Status codes: as for reading a workflow
- Request fields: none
- Response fields: job: id, name, body, adaptor, project_credential_id,
  keychain_credential_id
- Migrations: none
- Authorisation: `:access_project`
- Unsure about: `/api/jobs/:id` returns only the name (JSON:API shape); the
  workflow read is the place for code and settings.

## WORKFLOW-08 Viewer can read an adaptor's documentation while viewing a job

- Status: not started
- Routes: none
- Status codes: n/a
- Request fields: n/a
- Response fields: n/a
- Migrations: none
- Authorisation: n/a
- Unsure about: Lightning keeps no adaptor documentation on the server: the
  catalogue stores names, versions and credential schemas, and the editor
  fetches docs from the adaptor's package on a CDN. The spec has no route.
  Options: proxy the package's docs
  (`GET /api/adaptors/:name/versions/:version/docs`), or leave it to the client.
  I ran out of time to decide and build it.

## WORKFLOW-10 Editor can add a job

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id (send `jobs` with the
  new job, a UUID you generate)
- Status codes: 200; 403; 404; 409 `being_edited`, `concurrent_edit`; 422
  `invalid`; 503 `not_ready` (adaptor catalogue not loaded)
- Request fields: jobs[].id, name, adaptor, body, project_credential_id,
  keychain_credential_id; edges
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow` (editor+)
- Unsure about: nothing new.

## WORKFLOW-11 Editor can choose a job's adaptor and version

- Status: done (existing; tested with `@openfn/language-http@1.2.3`)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 `not_found` entry for an unknown adaptor; 503
  `not_ready`
- Request fields: jobs[].adaptor as `name@version`
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-12 Editor can attach a credential to a job

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 for a credential outside the project
- Request fields: jobs[].project_credential_id or keychain_credential_id
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-13 Editor can write a job's code

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: jobs[].body
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-14 Editor can remove a job

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id (send `jobs` and `edges`
  without it)
- Status codes: as WORKFLOW-10
- Request fields: jobs, edges
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-15 Editor can connect steps with a path condition

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 with a `cycle` entry for a cyclic graph
- Request fields: edges[].source_job_id | source_trigger_id, target_job_id,
  condition_type (`always`, `on_job_success`, `on_job_failure`,
  `js_expression`), condition_expression, condition_label, enabled
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-16 Editor can switch off a path

- Status: done (existing; storing tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id (edge `enabled: false`)
- Status codes: as WORKFLOW-15
- Request fields: edges[].enabled
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: "steps after a switched-off path do not run" is the worker's
  behaviour at run time; I tested that the API stores the flag, not a run.

## WORKFLOW-17 Editor can configure a webhook trigger

- Status: partial
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: triggers[].webhook_reply (`before_start`, `after_completion`,
  `custom`), webhook_response_config {success_code, error_code}
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: "Shows the webhook URL". The workflow object has no URL field; a
  client builds `/i/:trigger_id` or `/i/:project_id/:custom_path` (webhooks.md).
  Options: add a `webhook_url` to triggers (a new field on the shared v2 object,
  derived from the endpoint's host) or leave it derivable. Not built; that's why
  this is partial.

## WORKFLOW-18 Editor can give a webhook trigger a custom URL path

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 `format`/`taken` entries on `custom_path`
- Request fields: triggers[].custom_path
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-19 Admin can add authentication to a webhook trigger

- Status: done
- Routes: GET /api/projects/:project_id/webhook_auth_methods GET
  /api/projects/:project_id/webhook_auth_methods/:id PUT
  /api/projects/:project_id/webhook_auth_methods/:id DELETE
  /api/projects/:project_id/webhook_auth_methods/:id PATCH
  /api/projects/:project_id/workflows/:id (triggers[].webhook_auth_method_ids)
- Status codes: list 200; read 200; PUT 201 create, 200 replace; DELETE 204; 403
  `forbidden` (editor, viewer, no standing, service account on writes, any write
  in a sandbox, setting `webhook_auth_method_ids` as an editor or in a sandbox);
  404 unknown id to owner/admin; 400 malformed id; 409 `id_taken` (id held in
  another project), `scheduled_for_deletion` (reading, replacing or deleting a
  deleted method); 422 `invalid` (`required`, `too_short` password, `taken`
  name, `unknown_key`, `not_found` for an auth method id in a trigger that isn't
  the project's)
- Request fields: PUT: name, auth_type (`basic`, `api`), username, password;
  workflow PATCH: triggers[].webhook_auth_method_ids
- Response fields: `data` {id, name, auth_type, username (basic only),
  trigger_ids, inserted_at, updated_at}; `api_key` only on the 201 for an `api`
  method; list adds `meta`, `links`
- Migrations: none (added a `unique_constraint` on name to
  `WebhookAuthMethod.update_changeset/2`, so a duplicate rename is a 422 not a
  crash)
- Authorisation: list `:access_project` (any member); everything else
  `:write_webhook_auth_method` (owner, admin); writes need a person (`%User{}`),
  since the context audits against one
- Unsure about: (1) sandbox: listing in a sandbox lists the parent's methods
  ("uses the parent's methods"); writes there are 403. I used the direct parent,
  not the root, for nested sandboxes. (2) `webhook_auth_method_ids` is applied
  after the workflow save, in its own transaction, rather than inside it; a
  failure there would leave the workflow saved without the new set. (3) The
  workflow response doesn't show a trigger's auth method ids yet (the v2 object
  is the stored struct); the auth method's `trigger_ids` shows the link. (4)
  Deleting removes the method from every trigger at once (existing
  `schedule_for_deletion/2`); tested.

## WORKFLOW-20 Admin can edit a webhook auth method

- Status: partial
- Routes: PUT /api/projects/:project_id/webhook_auth_methods/:id
- Status codes: 200; 403 in a sandbox and for editors; 409
  `scheduled_for_deletion`; 422 with `not_allowed` entries for `auth_type`,
  `username` or `password`
- Request fields: name
- Response fields: as WORKFLOW-19
- Migrations: none
- Authorisation: `:write_webhook_auth_method`
- Unsure about: the spec says a replace may send a new `password`; Lightning's
  `update_changeset` changes only `name`, so I refuse a password with
  `not_allowed` rather than silently ignore it. Changes apply to every trigger
  using the method because triggers reference it, not a copy. Partial because
  the password can't be changed.

## WORKFLOW-21 Editor can configure a cron trigger

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 for an invalid cron expression
- Request fields: triggers[].type `cron`, cron_expression
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-22 Editor can choose which step's output feeds the next cron run

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-21
- Request fields: triggers[].cron_cursor_job_id (`null` = final state of the
  run)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: on create (and YAML import), `cron_cursor_job_id` now goes
  through the same client-id remapping as edges, so it can name a job by its
  client id. It was passed through unchanged before.

## WORKFLOW-23 Editor can change a workflow's trigger type

- Status: done (existing in `Trigger.validate_by_type/1`; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-10
- Request fields: triggers[].type
- Response fields: `workflow`; webhook → cron clears custom_path, webhook_reply,
  webhook_response_config; cron → webhook clears cron_expression,
  cron_cursor_job_id
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-28 Editor can turn a workflow on

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id (triggers with
  `enabled: true`)
- Status codes: 200; 402 `exceeds_limit`
- Request fields: triggers[].enabled
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: the register maps "turn on" to sending triggers with `enabled`
  set; I didn't add a separate route. Lightning's `go_live/2` (draft → live) is
  a different, flag-gated lifecycle and isn't exposed.

## WORKFLOW-29 Editor can turn a workflow off

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id (triggers with
  `enabled: false`)
- Status codes: as WORKFLOW-28
- Request fields: triggers[].enabled
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: as WORKFLOW-28.

## WORKFLOW-30 Editor can set a workflow's concurrency

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: 200; 422 for a value below 1
- Request fields: concurrency (integer ≥ 1, or null)
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-31 Editor can turn off job logs for a workflow

- Status: done (existing; tested)
- Routes: PATCH /api/projects/:project_id/workflows/:id
- Status codes: as WORKFLOW-30
- Request fields: enable_job_logs
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow`
- Unsure about: nothing new.

## WORKFLOW-32 Viewer can browse a workflow's past versions

- Status: done
- Routes: GET /api/workflows/:id/snapshots GET
  /api/workflows/:id/snapshots/:snapshot_id GET /api/workflows/:id/versions
- Status codes: 200; 403 for an existing, unknown or malformed workflow id to
  anyone but the service account (top-level parent is the instance); 404 for
  another workflow's snapshot to a member; 400 for a malformed `snapshot_id`; a
  write to a snapshot is 404 (no such route)
- Request fields: `page`, `page_size`
- Response fields: snapshots: `data` [id, lock_version, inserted_at, latest],
  `meta`, `links`; snapshot: `snapshot` {id (workflow), snapshot_id, name,
  project_id, lock_version, latest, inserted_at, jobs, triggers, edges};
  versions: `data` [hash, source, inserted_at], `meta`, `links`
- Migrations: none
- Authorisation: `:access_project` through `Target.in_project_of/5`
- Unsure about: ordering by `lock_version` then `inserted_at` (spec says newest
  first). The snapshot object adds `snapshot_id` beside the workflow's `id`,
  since the spec's "the workflow object as it was" has the workflow id at `id`.
  Versions aren't squashed beyond what `record_version/3` already does.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes: GET /api/projects/:project_id/workflows/:workflow_id/yaml
- Status codes: 200; 403; 404 for a missing or deleted workflow to members
- Request fields: none
- Response fields: `yaml` (v2 YAML from `YamlFormat.V2.serialize_workflow/1`)
- Migrations: none
- Authorisation: `:access_project`
- Unsure about: the spec has no route. Options: content negotiation on
  `GET .../workflows/:id` with `Accept: application/yaml` (the spec's 406 code
  hints at that), or a sub-resource. I chose a JSON-wrapped sub-resource so
  errors stay problem documents and the body round-trips into
  `POST ... {"yaml": ...}`; tested that the export re-imports to the same graph.

## WORKFLOW-34 Support user can publish a workflow as a template

- Status: done
- Routes: PUT /api/workflows/:id/template
- Status codes: 201 create, 200 update; 403 for owners, editors and anyone
  without support access, for any id; 403 for an unknown id to a support user
  too (top-level parent is the instance); 422 `invalid` (`required` name,
  `unknown_key`)
- Request fields: name (required), description, tags
- Response fields: `data` {id, name, description, tags, workflow_id, code,
  positions, inserted_at, updated_at}
- Migrations: none
- Authorisation: `{:project_users, :publish_template}` (support users who are
  members, or on a project that allows support access)
- Unsure about: the server builds `code` from the workflow as it is now (the
  channel lets the client send it); positions come from the workflow.

## WORKFLOW-35 Editor can delete a workflow

- Status: done
- Routes: DELETE /api/projects/:project_id/workflows/:id
- Status codes: 204; 403 (viewer, no standing); 404 unknown or already deleted;
  400 malformed; 409 `being_edited`
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `{:project_users, :delete_workflow}` (editor+)
- Unsure about: uses `Workflows.mark_for_deletion/3` (soft delete, triggers
  disabled and unbound at once, audit event); run history stays (tested). The
  spec says "personal access token"; I left the service account in, as it holds
  every role for the other workflow writes. No stale-write test: the soft delete
  takes no lock version.

## WORKFLOW-36 Editor can edit a workflow in a sandbox

- Status: partial
- Routes: PATCH /api/projects/:project_id/workflows/:id (in the sandbox)
- Status codes: 200 in a sandbox; 403 for a live workflow on main
- Request fields: as WORKFLOW-10
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:edit_workflow` plus `Workflows.editable_state?/2`
- Unsure about: "On main, workflows are read-only for every role" — I enforced
  it for live workflows only (see the top of this file). "Edits are saved
  automatically" is the collaborative editor's behaviour; on the API every PATCH
  saves at once. Partial because drafts on main stay editable, which may not be
  what the story means.

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes: POST /api/projects/:project_id/workflows/:workflow_id/copies
- Status codes: 201; 403 (viewer); 404 unknown workflow to editors; 422 `taken`
  name, `unknown_key`
- Request fields: name (optional; default is the original's name made unique,
  e.g. "original 1")
- Response fields: `workflow`
- Migrations: none
- Authorisation: `:create_workflow` on the project
- Unsure about: route shape (spec has none). I chose a `copies` sub-collection
  like the spec's `retries` and `merges`. The copy's triggers are disabled and
  lose their custom path (it's unique per project); credentials stay attached.
  Same project only; copying to another project isn't built.

## Where I stopped

- WORKFLOW-08 (adaptor docs) is not started: no server-side docs exist and the
  spec has no route.
- WORKFLOW-17 is partial: no `webhook_url` in the trigger object.
- WORKFLOW-20 is partial: a method's password can't be changed (refused).
- WORKFLOW-36 is partial: only live workflows are read-only on main; this also
  tightens v2's PATCH for live workflows, which needs a human decision.
- No `/api/v3` versions of the new routes, and no OpenAPI
  (`openapi/lightning.yaml`) entries for them.
- Setting `webhook_auth_method_ids` runs after the workflow save, outside its
  transaction.
- No stale-write (`concurrent_edit`) tests for the new write routes (DELETE
  workflow, copies, template PUT, auth method PUT/DELETE), which
  `.claude/rules/api-tests.md` asks for; none of them take a lock version today.
- I didn't run `mix dialyzer` or the full test suite.

## Test run

New tests (41):

```
mix test test/lightning_web/controllers/api/workflows/deleting_test.exs \
  test/lightning_web/controllers/api/workflows/yaml_test.exs \
  test/lightning_web/controllers/api/workflows/templates_test.exs \
  test/lightning_web/controllers/api/workflows/history_test.exs \
  test/lightning_web/controllers/api/workflows/copying_test.exs \
  test/lightning_web/controllers/api/workflows/read_only_test.exs \
  test/lightning_web/controllers/api/workflows/building_test.exs \
  test/lightning_web/controllers/api/webhook_auth_methods_test.exs
```

Those plus the existing tests near the change:

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning/webhook_auth_methods_test.exs \
  test/lightning/workflow_templates_test.exs test/lightning/workflows_test.exs \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs
```

860 tests, 0 failures. `mix compile` with warnings as errors is clean, and
`mix credo --strict` on the changed lib files reports only a TODO that was
already there.
