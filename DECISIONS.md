# Decisions

Every new route is under `/api/v3`, since `/api` (v2) is frozen
(`.claude/rules/api.md`). Errors are problem documents through
`FallbackController`. A refused caller gets 403 `forbidden` whether or not the
record exists; only a permitted caller hears 404 or 400 `invalid_parameter`. A
project scheduled for deletion answers 409 `scheduled_for_deletion` to a caller
who may see it, and unmet MFA is 403 `forbidden`, both through
`Lightning.Policies.Decision`. A token without the needed grant is 403
`insufficient_scope` (from `AuthorizeAction`). Those cross-cutting answers are
the same on every route below, so each story lists only its own.

Two ground rules I followed where I was unsure:

- When the codebase already had a route that makes a story true, I did not build
  a second one; I checked the scenarios against it and its tests.
- Where an action records a user in the audit trail (membership changes, sandbox
  merges, copies), the service account is refused with 403, because the context
  functions take a `%User{}`.

## COLLECTION-05 Admin can rename a collection

- Status: done (already in the codebase; nothing new built)
- Routes: PUT /api/projects/:project_id/collections/:id
- Status codes: 200 renamed; 201 when the id is free (creates); 403 `forbidden`
  for editors and below; 404/400 for a permitted caller; 409 `id_taken` for an
  id held by another project's collection; 422 `invalid` for a bad name or a
  duplicate (`taken` entry)
- Request fields: `name` (and optional `id` matching the path)
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `Lightning.Policies.Collections` `:manage_collection`, owner or
  admin; grant `collections:write`
- Unsure about: whether the story wanted a v3 resource-document version of this
  route. Options: add `PUT /api/v3/projects/:project_id/collections/:id`, or
  leave v2. I left v2, because the story is v2.x and the route exists with tests
  (`test/lightning_web/controllers/api/collection_controller_test.exs`).

## PROJECT-03 Admin can edit a project's name and description

- Status: done (route already existed; I added the sandbox scenario test)
- Routes: PUT /api/projects/:id; PUT /api/v3/projects/:id
- Status codes: 200 replaced; 403 `forbidden` for editors and below; 409
  `scheduled_for_deletion`; 422 `invalid` for a bad name
- Request fields: `name`, `description` (v3: under `data.attributes`)
- Response fields: the project document (`name`, `description`, `requires_mfa`,
  `retention_policy`, `env`, `members`, timestamps)
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (admin or owner); grant
  `projects:write`
- Unsure about: the sandbox scenario "changes stay with the sandbox; a merge
  does not carry them". The merge document (`MergeProjects`) never carries the
  sandbox's name or description, so nothing needed building. I proved it with a
  test in `test/lightning_web/controllers/api/v3/sandboxes/merging_test.exs`
  ("an edit to the sandbox stays with it").

## PROJECT-12 Owner can delete a project

- Status: done
- Routes: DELETE /api/v3/projects/:id
- Status codes: 202 a main project is scheduled for deletion; 204 a sandbox is
  deleted at once; 403 `forbidden` for admins and below, strangers, and a
  non-superuser naming an unknown or malformed id; 404/400 for superusers and
  the service account (instance-wide callers); 409 `scheduled_for_deletion` when
  already scheduled
- Request fields: none
- Response fields: 202: the project document plus `meta.scheduled_deletion`
  (when it will be purged); 204: no body
- Migrations: none
- Authorisation: `ProjectUsers` `:delete_project` (owner); grant
  `projects:write`. The service account counts as an owner (`:operator`).
- Unsure about:
  - Scheduled vs immediate: the requirement says "deletion is scheduled", the
    sandbox scenario says "immediate". I schedule a main project
    (`Projects.schedule_project_deletion/1`, which disables triggers and emails
    every collaborator) and delete a sandbox at once
    (`Projects.delete_project/1`, which takes its descendant sandboxes).
  - 202 vs 200 for the scheduled case: 202 because the deletion itself happens
    later.
  - "Collaborators lose access at once": `Decision` already refuses a scheduled
    project with 409, which I tested; I did not change that to 404.
  - "Purging removes its sandboxes, workflows and history" is the existing purge
    path (`Projects.delete_project/1` from the purge worker). My test calls it
    directly rather than running the Oban worker.
  - Whether a sandbox admin (not owner) may delete the sandbox. The UI's
    `Sandboxes` policy lets admins; the story says Owner, so I used
    `:delete_project` (owner) on the sandbox.

## PROJECT-13 Owner can copy a project

- Status: done
- Routes: POST /api/v3/projects/:project_id/copy
- Status codes: 201 created (with `location`); 403 `forbidden` for admins and
  below, strangers, unknown or malformed ids, and the service account; 409
  `scheduled_for_deletion`; 422 `invalid` for a bad `name`
- Request fields: optional body, a `projects` resource document with `name`
  (default `<original>-copy`) and `description` (default the original's)
- Response fields: the new project document
- Migrations: none
- Authorisation: new `ProjectUsers` action `:copy_project`: owner, and the actor
  must be a person; grant `projects:write`
- Unsure about:
  - What a copy contains. I copy workflows, jobs, triggers (all disabled, so the
    copy can't start runs or share a cron schedule) and edges, plus
    `retention_policy` and `requires_mfa`. I do not copy credentials,
    collections, channels, collaborators or history. Credentials belong to their
    owners, and the caller may not own them all; the copy's jobs have no
    credential.
  - How: the controller builds a provisioning document
    (`ProvisioningJSON.as_json/1`) and `Projects.copy_project/3` replaces every
    UUID in it and imports it as a new project
    (`Provisioner.import_document/4`), which makes the caller the owner.
    Replacing UUIDs by regex over the encoded document is blunt but complete.
  - Default name: projects have a slug-like name format, so `" (copy)"` is
    refused; I used `-copy`.
  - Path param named `:project_id` rather than `:id`, so the route-sweep tests
    treat it as a project route.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (already in the codebase; nothing new built)
- Routes: PUT /api/credentials/:id
- Status codes: 200 replaced; 201 for a free id; 403 `forbidden` for a
  non-owner, including a superuser who doesn't own it; 409
  `scheduled_for_deletion` for a credential scheduled for deletion (to a caller
  who may edit it); 422 `invalid`
- Request fields: as the existing route (name, schema, body, project links,
  owner on create)
- Response fields: as the existing route
- Migrations: none
- Authorisation: `Lightning.Policies.Credentials` `:edit_credential`, owner or
  operator (so the service account is allowed); grant `credentials:write`
- Unsure about: nothing new. The three scenarios are already covered by
  `test/lightning_web/controllers/api/credentials/who_may_reach_it_test.exs`
  (superuser refused, scheduled refused) and `writing_test.exs` (service
  account). Same question as COLLECTION-05 about a v3 version; same answer.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes: DELETE /api/v3/projects/:project_id/memberships/:id
- Status codes: 204 removed; 403 `forbidden` for editors and below (same for
  real, unknown and malformed ids), for removing the owner, for an admin
  removing themselves, for removing a parent admin/owner from a sandbox, and for
  the service account; 404 unknown membership and 400 malformed id for an admin;
  409 `scheduled_for_deletion`
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `ProjectUsers` `:remove_project_user` (admin or owner); the
  record rules live in `Projects.remove_project_user/2`
- Unsure about:
  - Path id: the membership id (the `id` of a `project-memberships` resource, as
    `include=members` returns), not the user id. A user id would read more
    naturally, but the membership is the resource being deleted.
  - 403 vs 409/422 for the forbidden removals (owner, self, parent admin).
    Nobody may do them, so I treated them as "you may not do this" (403). They
    are decided after the lookup, so a permitted admin learns the membership
    exists first.
  - Self-removal: I refuse any self-removal (an owner is refused as owner
    anyway; editors and viewers never pass the admin rule).
  - "Credentials are unlinked": `Projects.delete_project_user!/2` already does
    it; tested.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done
- Routes: POST /api/v3/projects/:project_id/merge (`:project_id` is the sandbox)
- Status codes: 200 merged (target project document); 403 `forbidden` for a
  sandbox editor or below, a stranger, and the service account; 409
  `not_a_sandbox` for a project with no parent; 409 `target_diverged` (new code)
  with one `diverged` entry per changed workflow unless `meta.accept_divergence`
  is true; 409 `scheduled_for_deletion`; 422 `invalid` with a `not_found` entry
  for a target outside the workspace, unknown or malformed, a `no_access` entry
  when the caller isn't editor on the target, `required` when missing; 402
  `exceeds_limit` when the merge's plan limit refuses it (not tested); 500
  `internal` when the merge itself fails (already logged by `Sandboxes.merge/4`)
- Request fields: `data.type: "sandbox-merges"`, `data.attributes`:
  `target_project_id` (required), `workflow_ids`, `credential_ids`,
  `collections` (names; each optional, default all); `meta.accept_divergence`
- Response fields: the target project document
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` on the sandbox (admin or owner),
  then `Sandboxes` `:merge_sandbox` on the target (editor or above)
- Unsure about:
  - "Warns when the target changed". An API can't show a warning before a click,
    so I refuse with 409 and list the diverged workflows, and let the client
    repeat with `meta.accept_divergence: true`. The other option was to merge
    and put the warning in `meta`, which warns too late.
  - The selection of collections: the context takes names to skip; the API takes
    names to bring, and I translate.
  - GitHub before/after: done through `VersionControl.push_project/2` around
    `Sandboxes.merge/4`, as the LiveView does. A failed push doesn't stop the
    merge (as in the LiveView).
  - Resetting workflows open in the editor: `Sandboxes.merge/4` already requests
    reconciliation for merged workflows; I didn't test it separately.
  - Merge target "in its workspace": same root project, not the sandbox itself.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: partial
- Routes: GET /api/v3/projects/:project_id/promotion; POST
  /api/v3/projects/:project_id/promotion
- Status codes: GET 200; POST 200 (parent project document with
  `meta.promoted`); 403 `forbidden` for a viewer of the sandbox, a stranger, an
  editor of the sandbox who isn't editor on the parent, and (POST) the service
  account; 409 `not_a_sandbox`; 409 `scheduled_for_deletion`
- Request fields: none
- Response fields: GET: a `sandbox-promotions` resource with
  `attributes.workflows.{added, removed, changed}` (workflow names) and
  `attributes.collections.added`, and relationships `sandbox` and `parent`
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_workflow` on the sandbox (editor or
  above), and `Sandboxes` `:merge_sandbox` on the parent for the POST
- Unsure about:
  - Biggest uncertainty of the set: "promotion request" may mean a reviewable
    request someone else approves. Nothing in the repo stores such requests, and
    a review flow would need a table and more routes. I built it as an immediate
    promotion: the POST merges at once. That is why it is partial.
  - "Merges the changes into the parent as a new version, including what the
    sandbox removed": the POST calls `Sandboxes.merge/4` with every sandbox
    workflow selected, `deleted_target_workflow_ids` for parent workflows the
    sandbox no longer has, and `record_release: :promote`, which records a
    release (a new version) on the parent's workflows. The sandbox stays.
  - "Changed" uses `MergeProjects.diverged_workflows(parent, sandbox)`, which
    compares version history, so a change that doesn't alter a workflow's hash
    (for example `concurrency`) isn't listed.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/import
- Status codes: 201 created (with `location`); 403 `forbidden` for viewers and
  strangers; 422 `invalid` with one entry at `#/data/attributes/yaml` (`invalid`
  code with the reason, e.g. "is not valid YAML: ...", "is not a YAML mapping",
  "has no steps list", "has a step without an id"; `required` when missing;
  `type` when not a string); 422 for graph or field errors; 402 `exceeds_limit`
- Request fields: `data.type: "workflows"`, `data.attributes.yaml`
- Response fields: the workflow resource with its triggers, jobs and edges in
  `included` (`V3.WorkflowJSON`)
- Migrations: none
- Authorisation: `ProjectUsers` `:create_workflow` (editor or above)
- Unsure about:
  - Format: the v2 (CLI-aligned) workflow YAML that `YamlFormat.V2` writes, so
    export and import round-trip. Lightning had no Elixir reader for it (the
    editor parses YAML in the browser), so I wrote
    `Lightning.Workflows.Portability.from_yaml/1`.
  - Credentials (`configuration`) in the YAML are ignored; the imported jobs
    have none.
  - Field errors from the workflow changeset point at `#/jobs/...` paths of the
    converted body, not at lines of the YAML.
  - JSON body with YAML inside, rather than a raw `application/yaml` body,
    because the API pipelines accept only JSON.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes: GET /api/v3/projects/:project_id/workflows/:id/yaml
- Status codes: 200; 403 `forbidden` for strangers (any id); 404 unknown and 400
  malformed id for a viewer
- Request fields: none
- Response fields: `data.type: "workflow-yaml"`, `data.id` (the workflow's),
  `data.attributes.yaml`, `data.relationships.workflow`
- Migrations: none
- Authorisation: `ProjectUsers` `:access_project` (any role)
- Unsure about: JSON wrapper vs a raw YAML body. The pipeline only negotiates
  JSON, so I wrapped it. Type name `workflow-yaml` is new.

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/:id/copy
- Status codes: 201 created (with `location`); 403 `forbidden` for viewers and
  strangers; 404/400 for a permitted caller; 422 `invalid` with a `taken` entry
  for a name already used; 402 `exceeds_limit`
- Request fields: optional `data.attributes.name` (default "<name> (copy)", made
  unique with `Workflows.unique_workflow_name/3`)
- Response fields: the new workflow with triggers, jobs and edges
- Migrations: none
- Authorisation: `ProjectUsers` `:create_workflow` (editor or above)
- Unsure about: copying into the same project only (no target project option);
  every trigger of the copy is disabled, and webhook triggers get new ids and so
  new URLs; job credentials are kept, since they are the same project's.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/:id/sync
- Status codes: 200 saved and pushed; 403 `forbidden` for viewers and strangers;
  404/400 for a permitted caller; 409 `being_edited` when open in the editor;
  409 `not_connected` (new code) when the project has no GitHub connection,
  before anything is saved; 422 `invalid` for the body, with
  `#/meta/commit_message` `required`; 402 `exceeds_limit` for the sync limit;
  502 `sync_failed` (new code) when the save worked but the push didn't
- Request fields: `data.type: "workflows"`, `data.attributes`: `name`, `jobs`,
  `triggers`, `edges` (all optional, as PATCH reads them); `meta.commit_message`
  (required)
- Response fields: the saved workflow with triggers, jobs and edges
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_workflow` (editor or above)
- Unsure about:
  - Whether "save" means sending changes or committing what's in the
    collaborative editor's session. The API has no editor session, so the
    request carries the changes; a workflow open in the editor is refused (409
    `being_edited`) as `PATCH` does.
  - A failed push after a successful save is 502 with the save kept, rather than
    rolling the save back.
  - `instance.feature_off` (GitHub not configured) shows up as `not_connected`,
    since no project can have a connection then.

## New codes

`not_connected` (409), `not_a_sandbox` (409), `target_diverged` (409),
`sync_failed` (502), and the entry code `diverged`. Each has its row in
`test/lightning_web/api/codes_test.exs`, and `API.md` has a row per route.

## Where I stopped

- All 12 stories have routes and tests, except SANDBOX-07, which is partial: it
  promotes at once instead of creating a request someone reviews.
- Not written: the stale-write test (`Lightning.RaceHelpers`) that
  `.claude/rules/api-tests.md` asks of every writing route, for the seven new
  write routes; and the `project_mfa_enforcement_test.exs` sweep entries for
  them (the MFA refusal comes from `Decision` and the existing sweep passes, but
  I didn't add rows).
- Not tested end to end: the purge worker after scheduling (I called
  `Projects.delete_project/1` directly), and editor sessions being reset after a
  merge (left to `Sandboxes.merge/4`'s existing reconciliation).
- `mix dialyzer` and `mix sobelow` were not run.

## Test run

New tests:

    mix test test/lightning_web/controllers/api/v3/memberships \
      test/lightning_web/controllers/api/v3/projects/deleting_test.exs \
      test/lightning_web/controllers/api/v3/projects/copying_test.exs \
      test/lightning_web/controllers/api/v3/sandboxes \
      test/lightning_web/controllers/api/v3/workflows/yaml_and_copy_test.exs \
      test/lightning_web/controllers/api/v3/workflows/save_and_sync_test.exs

38 tests, 0 failures.

Nearby existing tests, with the new ones:

    mix test test/lightning_web/controllers/api test/lightning_web/api \
      test/lightning/policies test/lightning/projects_test.exs \
      test/lightning/version_control_test.exs \
      test/lightning_web/controllers/project_mfa_enforcement_test.exs \
      test/lightning/projects

1379 tests, 0 failures.
