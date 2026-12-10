# Decisions

Built on `experiment/a-run4` from `4103af7`. Every new route is under `/api/v3`,
on the `person_or_service_account_api` pipeline, and answers errors as problem
documents through `FallbackController`, as `.claude/rules/api.md` asks. Every
project-scoped route goes through `LightningWeb.API.Target`, so the
cross-cutting scenarios come from the existing `Decision` order:

- `role.none`: 403 `forbidden` whether or not the record exists (the repo's
  convention; the story map says "not found", but the rules file makes a caller
  with no standing hear 403, and I followed the repo).
- `auth.mfa_missing`: 403 `forbidden` from `Decision.project/4`. The API has no
  "send them to set up MFA" redirect; that is the browser's behaviour.
- `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` (the repo's
  rule) rather than "not found".
- `auth.missing_grant`: 403 `insufficient_scope` from `AuthorizeAction`, which
  every new action has, so `api_doc_grants_test.exs` covers each route.

## COLLECTION-05 Admin can rename a collection

- Status: done (already in the codebase; no change)
- Routes: PUT /api/projects/:project_id/collections/:id
- Status codes: 200 renamed; 201 when the id is free (create); 403 `forbidden`
  for editor, viewer, non-member, unmet MFA; 404 `not_found` (unknown id to an
  admin); 400 `invalid_parameter` (malformed id to an admin); 409 `id_taken` (id
  held by another project's collection); 409 `concurrent_edit`; 422 `invalid`
  (`taken` name, unknown keys).
- Request fields: `name` (and optional `id` matching the path)
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `Lightning.Policies.Collections` `:manage_collection` (owner or
  admin), grant `collections:write`.
- Unsure about: whether a v3 resource-document version of this route was wanted.
  The story is v2.x and v2's `PUT` already renames with tests in
  `collection_controller_test.exs`, so I added nothing rather than a second
  shape.

## PROJECT-03 Admin can edit a project's name and description

- Status: done (route already existed; added a sandbox test)
- Routes: PUT /api/v3/projects/:id PUT /api/projects/:id
- Status codes: 200 replaced; 403 `forbidden` below admin; 409
  `scheduled_for_deletion`; 422 `invalid`.
- Request fields: v3 `data.attributes.name`, `data.attributes.description`
- Response fields: the project resource (`name`, `description`, `env`,
  `requires_mfa`, `retention_policy`, timestamps, `members`)
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (owner/admin), `projects:write`.
- Unsure about: `project.sandbox` ("changes stay with the sandbox; a merge does
  not carry them"). Editing a sandbox writes only the sandbox row, and
  `Sandboxes.merge/4` never copies the project's name or description; the new
  test `editing_a_sandbox_test.exs` pins both. A `PUT` that names a free id
  still creates a project (existing behaviour), which goes beyond "edit".

## PROJECT-12 Owner can delete a project

- Status: done
- Routes: DELETE /api/v3/projects/:id
- Status codes: 202 (main project scheduled, no body); 204 (sandbox deleted at
  once, no body); 403 `forbidden` (admin, editor, viewer, non-member, unmet
  MFA); 404/400 only to superuser or service account; 409
  `scheduled_for_deletion` when already scheduled.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `ProjectUsers` `:delete_project` (owner; the service account
  counts as owner), `projects:write`.
- Unsure about:
  - 202 vs 200 with the project. I chose 202 because the purge happens later;
    the project's `scheduled_deletion` isn't in the v3 view yet, so returning
    the project would show nothing new.
  - The requirements map to `Projects.schedule_project_deletion/1`: it disables
    triggers and emails every collaborator in one transaction, and `Scope`
    already makes a scheduled project 409 to everyone, so access is lost at
    once. Purging (sandboxes, workflows, history) is the existing purge job; not
    re-tested here.
  - Sandbox: "immediate and takes its own sandboxes" maps to
    `Projects.delete_project/1`, which the existing `delete_sandbox` uses and
    which cascades to descendants. I gated it on `:delete_project` (owner of the
    sandbox) rather than `Sandboxes` `:delete_sandbox` (admin, or root admin),
    because the story says Owner and that policy has no `Scope` clause. A root
    admin can therefore not delete a sandbox through the API.
  - No stale-write test (`RaceHelpers`) for this route, which the test rules ask
    for on every write route.

## PROJECT-13 Owner can copy a project

- Status: done
- Routes: POST /api/v3/projects/:id/copy
- Status codes: 201 with `location`; 403 `forbidden` (below owner, non-member,
  and always the service account, refused before any lookup); 409
  `scheduled_for_deletion`; 422 `invalid` (bad body, taken/invalid name).
- Request fields: optional body `data.type = "projects"`,
  `data.attributes.name`. Empty body: name is "<name>-copy".
- Response fields: the new project resource with `members` (only the caller, as
  owner).
- Migrations: none
- Authorisation: new `ProjectUsers` action `:copy_project`: owner, and not the
  operator. Classified as refused for the operator in
  `project_user_permissions_test.exs`.
- Unsure about: what a copy carries. Chose: description, every live workflow
  (jobs, triggers, edges; triggers disabled so the copy doesn't fire beside the
  original; new webhook URLs), and an empty collection per collection name. Not
  carried: collaborators, credentials, collection items, history, sandboxes,
  settings like MFA or retention. Copying a sandbox gives a main project.
  Collection names are unique per project, so the copy's empty collections keep
  their names.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (already in the codebase; no change)
- Routes: PUT /api/credentials/:id
- Status codes: 200 replaced; 201 created on a free id; 403 `forbidden` for a
  non-owner (a superuser included); 404/400 per `Target.record/4`; 409
  `scheduled_for_deletion`; 409 `concurrent_edit`; 422 `invalid`.
- Request fields: as v2's credential `PUT` (name, schema, body, project links)
- Response fields: as v2's credential view
- Migrations: none
- Authorisation: `Policies.Credentials` `:edit_credential`: owner or operator,
  so `actor.superuser` is refused unless they own it and `actor.service_account`
  is allowed; a scheduled credential answers `scheduled_for_deletion`.
- Unsure about: the existing tests in `credentials/` already cover each
  scenario, so I added none. No v3 shape.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes: DELETE /api/v3/projects/:project_id/memberships/:id
- Status codes: 204; 403 `forbidden` (editor, viewer, non-member, unmet MFA,
  service account); 404 `not_found` (unknown id, or a membership of another
  project, to an admin); 400 `invalid_parameter` (malformed id to an admin); 409
  `not_removable` (new code: the owner, an admin removing themselves, or in a
  sandbox an admin/owner of the parent).
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `ProjectUsers` `:remove_project_user` (owner/admin),
  `projects:write`; the service account is refused in the controller because
  `update_project_with_users/4` records a `%User{}` actor.
- Unsure about:
  - Path id: the membership id (the `project-memberships` id that
    `include=members` exposes) rather than the user id. Chose it to match the v3
    type names.
  - 409 vs 422 vs 403 for the forbidden removals. 403 would say "no permission";
    there is no body for 422; chose 409 because it is about the record in the
    URL, and added `not_removable`.
  - Credentials are unlinked by the existing `update_project_with_users`
    (`revoke_credentials_for_removed`); added `Projects.remove_project_user/2`
    so the API gets a result tuple instead of `delete_project_user!`'s raise.
  - A role check on parent admins in a sandbox uses the existing
    `Sandboxes.parent_admin?/2`, which counts parent owners too.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done
- Routes: POST /api/v3/projects/:id/merge
- Status codes: 200 with the target project; 403 `forbidden` (below admin on the
  sandbox, service account); 409 `target_changed` (new code; target's workflows
  changed since the sandbox was made and `meta.force` isn't true); 409
  `scheduled_for_deletion`; 422 `invalid` (`required`/type entries; `not_found`
  at `target_id` for a target the caller can't edit workflows in; `not_allowed`
  at `target_id` for one outside the workspace, the sandbox itself, or when the
  source isn't a sandbox); 402 `exceeds_limit`; 500 `internal` when the merge
  fails.
- Request fields: `data.type = "merges"`; `data.attributes.target_id`
  (required), `workflow_ids`, `project_credential_ids`, `collections` (names);
  `meta.force` (boolean, default false)
- Response fields: the target project resource
- Migrations: none
- Authorisation: `:edit_project` (admin/owner) on the sandbox through
  `Target.project`; `:create_workflow` (editor) on the target. Person only.
- Unsure about:
  - "Warns when the target changed": an API can't show a dialog, so the warning
    is a 409 the client overrides with `meta.force`. The 409 doesn't list the
    diverged workflows (a code's detail is fixed); a client would have to
    compare itself.
  - `workflow_ids` limits what is brought; when given, target workflows are not
    deleted (`deleted_target_workflow_ids` isn't exposed). When absent,
    `MergeProjects` deletes target workflows the sandbox lacks, as the UI's
    "all" does.
  - GitHub sync before and after, and scheduling the sandbox's deletion, are in
    new `Sandboxes.merge_and_retire/5`, copied from what the LiveView does. A
    sync failure is ignored, as in the LiveView. Not tested with a connected
    repo.
  - Editor reset is `Sandboxes.merge/4`'s existing
    `WorkflowReconciler.request_reconciliation`; not tested here.
  - No stale-write test.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: partial
- Routes: GET /api/v3/projects/:id/promotion POST /api/v3/projects/:id/promotion
- Status codes: GET 200; POST 201; 403 `forbidden` (below editor on the sandbox
  or on its parent; POST also the service account); 404 `not_found` for a main
  project; 409 `scheduled_for_deletion`; 402 `exceeds_limit`; 500 on a failed
  merge.
- Request fields: none
- Response fields: `data.type = "promotions"`, `attributes.added`, `changed`,
  `removed` (each `{type: "workflows", id, name}`), `relationships.source` and
  `target` (projects)
- Migrations: none
- Authorisation: `:create_workflow` (editor) on the sandbox and on its parent.
- Unsure about:
  - A "promotion request" sounds like a stored record someone reviews. With no
    entity for it in the codebase, I made `POST` promote at once (merge into the
    parent as a new version with a `:promote` release) and `GET` the list of
    changes. This is why it is partial: there is no request to approve, list or
    cancel.
  - `removed` is the parent's workflows the sandbox has no workflow of the same
    name for, which also counts parent workflows added after the sandbox was
    made. A version-aware comparison would need the sandbox's creation point.
  - The sandbox is kept after promotion (unlike SANDBOX-04), so it can be
    promoted again.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/import
- Status codes: 201 with the workflow; 403 `forbidden` below editor; 422
  `invalid` with one `invalid` entry at `#/data/attributes/yaml` whose detail
  gives the reason ("is not valid YAML: ...", "is not a workflow ...", "has no
  steps ...", "has no workflow name ...", "step N has no `id`", "step N repeats
  the id ..."); 422 with the workflow changeset's entries when the YAML reads
  but breaks a workflow rule; 402 `exceeds_limit`.
- Request fields: `data.type = "workflows"`, `data.attributes.yaml`
- Response fields: `data` the v3 workflow resource with `triggers`, `jobs`,
  `edges` relationships; `included` those records
- Migrations: none
- Authorisation: `:create_workflow` (editor), `projects:write`.
- Unsure about:
  - Format: only the v2 portability YAML that the app exports (`YamlFormat.V2`).
    There was no server-side YAML reader for a workflow, so I wrote
    `Lightning.Workflows.YamlImport`.
  - Step `configuration` (credentials) is dropped: the key means nothing in
    another project.
  - JSON body carrying YAML as a string vs a raw `application/yaml` body. The
    pipeline only accepts JSON, so I chose the string.
  - Entries from the workflow changeset point at `#/jobs/0/...` (the internal
    shape), not at the YAML, so they are less clear than the YAML errors.
  - A YAML block scalar adds a trailing newline to a job body on a round trip.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes: GET /api/v3/projects/:project_id/workflows/:id/yaml
- Status codes: 200; 403 `forbidden` (non-member, unmet MFA); 404 / 400 to a
  member; 409 `export_conflict` if two steps export under one key.
- Request fields: none
- Response fields: `data.type = "workflows"`, `data.id`, `data.attributes.name`,
  `data.attributes.yaml`
- Migrations: none
- Authorisation: `:access_project` (any collaborator), `projects:write`.
- Unsure about: returning YAML inside JSON vs `text/yaml`. The API negotiates
  JSON only, so the YAML is a string attribute.

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/:id/copy
- Status codes: 201; 403 `forbidden` below editor (for an existing or unknown
  id); 404 / 400 to an editor; 422 `invalid` (taken name, bad body); 402.
- Request fields: optional `data.attributes.name`; empty body gives "<name>
  (copy)"
- Response fields: as WORKFLOW-04
- Migrations: none
- Authorisation: `:create_workflow` (editor), `projects:write`.
- Unsure about: copy within the same project only (no target project field).
  Triggers are copied disabled; a webhook trigger gets a new URL; positions and
  snapshots are not copied.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: partial
- Routes: POST /api/v3/projects/:project_id/workflows/:id/push (saving stays
  `PATCH /api/projects/:project_id/workflows/:id`)
- Status codes: 202 once GitHub accepts the dispatch; 403 `forbidden` below
  editor; 404/400 to an editor; 409 `not_connected` (new code: no repo
  connection); 501 `not_implemented` (GitHub not configured on the instance);
  502 `github_unavailable` (new code: GitHub refused); 402 `exceeds_limit`; 422
  for an unknown top-level key or a bad `meta.commit_message`.
- Request fields: optional `meta.commit_message`
- Response fields: none
- Migrations: none
- Authorisation: `ProjectUsers` `:initiate_github_sync` (editor),
  `projects:write`.
- Unsure about: save-and-push is two requests (v2 `PATCH`, then this push)
  rather than one; there is no v3 workflow write route to hang a `push` flag on,
  and I didn't build one. That is why it is partial. The push syncs the whole
  project, as `VersionControl.initiate_sync/2` does. The 501 path and the 502
  path aren't tested.

## Where I stopped

- All twelve stories have routes and tests. SANDBOX-07 and GITHUB-02 are partial
  for the design reasons above (no stored promotion request; save and push are
  separate requests).
- Not done anywhere: the stale-write (`concurrent_edit`) test the API test rules
  ask for on every new write route; `project_mfa_enforcement_test.exs` rows for
  the new routes; a v3 `scheduled_deletion` attribute on projects.
- `API.md` rows were added for every route; `SERVICE_ACCOUNTS.md` untouched.
- The container clock (`date -u`) moved much more slowly than the work did, so
  the time box was judged loosely.

## Test run

`mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/policies test/lightning/projects_test.exs test/lightning/workflows_test.exs test/lightning/projects test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/version_control_test.exs`:
1494 tests, 0 failures.

New tests only (`v3/projects/{deleting,editing_a_sandbox,copying}_test.exs`,
`v3/memberships`, `v3/workflows/{yaml,pushing}_test.exs`, `v3/sandboxes`): 33
tests, 0 failures.
