# Decisions

Every new route sits under `/api/v3`, since `/api` (v2) is frozen. Three stories
(COLLECTION-05, PROJECT-03, CREDENTIAL-07) were already served by existing
routes; for those I added tests for the scenarios that weren't pinned and built
nothing new. All refusals are problem documents through `FallbackController`, in
the order `.claude/rules/api.md` sets. Every route's `API.md` row is in place.

New response codes: `member_protected` (409), `target_diverged` (409),
`not_a_sandbox` (409), `no_changes` (409), `not_connected` (409),
`github_refused` (502). New entry code: `diverged`. New policy action:
`ProjectUsers :copy_project` (owner).

Cross-cutting, for every project-scoped route below:

- `role.none`: 403 `forbidden`, the same for an existing, unknown or malformed
  id (the API's rule, AIP-211). The map says "not found"; the repo's rules say
  403, and I followed the repo.
- `auth.mfa_missing`: 403 `forbidden` through `Decision`, as every route does.
- `project.scheduled_for_deletion`: 409 `scheduled_for_deletion`, the repo's
  existing answer for a project in the path, not 404.
- `auth.missing_grant`: 403 `insufficient_scope` from `AuthorizeAction`; every
  new route needs `projects:write`.

## COLLECTION-05 Admin can rename a collection

- Status: done (existing route)
- Routes: PUT /api/projects/:project_id/collections/:id
- Status codes: 200 renamed; 201 when the id is free (creates); 403 `forbidden`
  for editor/viewer/non-member; 404 none; 400 `invalid_parameter` malformed id;
  409 `id_taken` id held by another project's collection; 409 `concurrent_edit`;
  422 `invalid` (`taken` for a duplicate name); 409 `scheduled_for_deletion`.
- Request fields: `name`, optional `id` (must match the path)
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `Policies.Collections :manage_collection`, owner or admin,
  grant `collections:write`.
- Unsure about: whether v3 needs its own rename route. Options: leave the v2
  `PUT`, or add a v3 `PATCH` with a resource document. I left it, since the
  story is a v2.x story and the route and its tests already cover every line.

## PROJECT-03 Admin can edit a project's name and description

- Status: done (existing routes, plus a test for the sandbox scenario)
- Routes: PUT /api/projects/:id PUT /api/v3/projects/:id
- Status codes: 200 replaced; 201 created at a free id; 403 `forbidden` (editor,
  viewer, non-member, unmet MFA); 404 for an instance-wide caller on an unknown
  id; 409 `scheduled_for_deletion`; 422 `invalid`.
- Request fields: `name`, `description` (v3: under `data.attributes`)
- Response fields: the project resource (`name`, `description`, `env`,
  `requires_mfa`, `retention_policy`, `members`, ...)
- Migrations: none
- Authorisation: `ProjectUsers :edit_project` (owner, admin), `projects:write`.
- Unsure about: the sandbox scenario. A merge carries workflows, credentials and
  collections, never the project's own name or description, so the behaviour was
  already true. I pinned it with a test in `v3/merges/merging_test.exs` (rename
  the sandbox, merge it, the parent keeps its name and description).

## PROJECT-12 Owner can delete a project

- Status: done
- Routes: DELETE /api/v3/projects/:id
- Status codes: 202 a main project scheduled for deletion (body: the project);
  204 a sandbox deleted at once; 403 `forbidden` for admin, editor, viewer,
  non-member, for an existing, unknown or malformed id; 409
  `scheduled_for_deletion` for a project already scheduled.
- Request fields: none
- Response fields: 202 gives the project resource as it was; 204 no body.
- Migrations: none
- Authorisation: `ProjectUsers :delete_project` (owner only), `projects:write`.
- Unsure about:
  - The response for a scheduled deletion. Options: 202 with the project, 204,
    or 200 with a `scheduled_deletion` attribute. I chose 202 since the purge
    happens later. The project view doesn't show the purge date; adding it would
    be a new v3 attribute.
  - "Collaborators lose access at once": after scheduling, every API route
    answers 409 `scheduled_for_deletion` for that project (the repo's rule),
    not 404. Triggers are disabled and every collaborator is emailed by the
    existing `Projects.schedule_project_deletion/1`.
  - "Purging removes its sandboxes, workflows and history": the existing purge
    job (`ProjectHook.handle_delete_project/1`) already does this; I didn't
    touch it.
  - Sandbox deletion: decided on owner of the sandbox itself. The `Sandboxes`
    policy also lets a root owner/admin delete any sandbox (`:delete_sandbox`);
    the API doesn't honour that cascade, because the story says "Owner" and the
    Scope-based policy can't see the root.

## PROJECT-13 Owner can copy a project

- Status: done
- Routes: POST /api/v3/projects/:project_id/copies
- Status codes: 201 with the copy and `location`; 403 `forbidden` for
  non-owners, non-members and the service account (existing, unknown or
  malformed id); 422 `invalid` for a missing or invalid name; 409
  `scheduled_for_deletion`.
- Request fields: `data.attributes.name` (required),
  `data.attributes.description` (defaults to the original's)
- Response fields: the project resource
- Migrations: none
- Authorisation: new `ProjectUsers :copy_project`, owner only, `projects:write`.
  The service account is refused in the controller, since the copy needs a
  person to own it.
- Unsure about what a copy carries. I chose (in `Lightning.Projects.Copy`):
  workflows with every trigger off and no custom webhook path; collections by
  name, empty; credential links only to credentials the copier owns (a job using
  someone else's comes across without one); the copier as sole owner. No
  channels, no other members, no version history. The copy is made by exporting
  the provisioning document, giving every record a new id, and importing it
  through `Provisioner`, so it follows the same rules as provisioning. Options I
  passed on: copying every member (a copy is a new project of the copier's), and
  keeping triggers on (would run twice).

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (existing route, plus one test)
- Routes: PUT /api/credentials/:id
- Status codes: 200 replaced; 201 created at a free id; 403 `forbidden` for a
  non-owner, including a superuser who doesn't own it; 409
  `scheduled_for_deletion`; 400 `invalid_parameter` for a malformed id; 422
  `invalid`; 503 `not_ready` while the adaptor catalogue loads.
- Request fields: `name`, `schema`, `credential_bodies`, `project_credentials`,
  optional `owner`, `id`
- Response fields: the credential without secrets
- Migrations: none
- Authorisation: `Policies.Credentials :edit_credential`: the owner, or the
  service account (`Scope.operator?/1`). A superuser has no bypass.
- Unsure about: nothing beyond whether v3 needs its own shape, which I left for
  the same reason as COLLECTION-05. Added the test "a superuser may edit only a
  credential they own"; service account and scheduled-for-deletion were already
  tested.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes: DELETE /api/v3/projects/:project_id/members/:id
- Status codes: 204 removed; 403 `forbidden` for editor, viewer, non-member
  (existing, unknown or malformed id); 404 `not_found` for an admin naming an
  unknown membership or one in another project; 400 `invalid_parameter` for a
  malformed id; 409 `member_protected` for the owner, the caller's own
  membership, or (in a sandbox) an admin or owner of a parent project; 409
  `scheduled_for_deletion`.
- Request fields: none
- Response fields: none (204)
- Migrations: none
- Authorisation: `ProjectUsers :remove_project_user` (owner, admin),
  `projects:write`. The service account may remove (operator holds every role).
- Unsure about:
  - The id in the path. Options: the user's id or the membership's id. I chose
    the membership id, since the API already exposes memberships as
    `project-memberships` resources (`include=members`, `/me/memberships`).
  - The status for a protected member. Options: 403 (permission), 422 (no body)
    or 409 (state of the record in the URL). I chose 409 with one code for all
    three cases.
  - New context function `Projects.remove_project_user/2` returns an error
    instead of raising like `delete_project_user!/2`, and takes a user or the
    service account. It reuses the membership multi, so credentials the member
    owns are unlinked and the removal is audited.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done
- Routes: POST /api/v3/projects/:project_id/merges
- Status codes: 200 merged (body: the target project); 403 `forbidden` for an
  editor/viewer of the sandbox, non-member, the service account; 409
  `not_a_sandbox` for a project in main (after the body is read); 409
  `target_diverged` with a `diverged` entry per workflow unless confirmed; 422
  `invalid` for a missing target or one the caller can't use (`not_found` at
  `#/data/attributes/target_id`); 402 for a plan limit; 500 if the merge fails
  inside.
- Request fields: `data.attributes.target_id` (required), `workflow_ids`,
  `credential_ids`, `collection_names`; `meta.confirm_diverged`
- Response fields: the target project resource
- Migrations: none
- Authorisation: admin/owner on the sandbox (`ProjectUsers :edit_project`
  through `Target.project`), editor on the target (`:create_workflow`, the same
  roles as `Sandboxes :merge_sandbox`), and the target in the same workspace.
  Scheduling the sandbox's deletion asks `:delete_sandbox` again.
- Unsure about:
  - "Warns when the target changed": an API can't warn and wait, so I refuse
    with 409 `target_diverged` listing the workflows, and the client re-sends
    with `meta.confirm_diverged: true`. Option passed on: merge anyway and
    report the divergence in the response.
  - The `not_a_sandbox` check comes after the body is read, against the rule's
    order, because the sentinel sweep expects a malformed body from an owner to
    answer 400 before anything about the record. A 403 there would have been
    wrong too (it's not permission).
  - New `Sandboxes.merge_and_retire/4` does the GitHub sync before and after,
    the merge, and schedules the sandbox for deletion, as the sandboxes page
    does. The LiveView still has its own copy of those steps; I didn't refactor
    it onto the new function.
  - Editors' open workflows are reset by the existing
    `WorkflowReconciler.request_reconciliation/1` inside `Sandboxes.merge/4`.
    Not tested at the API level.
  - The GitHub sync before and after is not tested here (needs GitHub mocks for
    two dispatches); `merge_and_retire/4` calls the same
    `VersionControl.initiate_sync/2` the page does.
  - Workflow selection: left out, every workflow comes and target workflows the
    sandbox lacks are removed (as `Sandboxes.merge/4` does with no selection).
    With `workflow_ids`, only those come and nothing is removed.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: done
- Routes: POST /api/v3/projects/:project_id/promotions
- Status codes: 201 promoted; 200 for a dry run; 403 `forbidden` for a viewer of
  the sandbox, non-member, service account, or a sandbox editor who isn't an
  editor of the parent; 409 `not_a_sandbox`; 409 `no_changes`; 422 for a bad
  `meta.dry_run`.
- Request fields: optional body;
  `{"data": {"type": "promotions"}, "meta": {"dry_run": true}}` lists without
  merging.
- Response fields: `data.type: promotions`, `attributes.dry_run`,
  `attributes.changes[]` (`name`, `change`: added/changed/removed,
  `workflow_id`), `relationships.source` (sandbox), `relationships.target`
  (parent)
- Migrations: none
- Authorisation: editor on the sandbox and on its parent
  (`ProjectUsers :create_workflow`).
- Unsure about:
  - What a "promotion request" is. There is no request entity in the repo, and
    the story's requirements say creating it lists the changes and merges them.
    Options: a stored request that someone approves later (needs a table and a
    review story), or an immediate promotion. I chose immediate, with a dry run
    for the listing, and no migration.
  - "Changed" is the existing version-hash comparison
    (`MergeProjects.diverged_workflows/2`); "removed" is a parent workflow the
    sandbox no longer has that existed when the sandbox was made (the sandboxes
    page uses the same rule).
  - "As a new version": each workflow brought across gets a `:promote`
    `WorkflowRelease` through `Sandboxes.merge/4`'s `record_release`. Removals
    produce no release.
  - The sandbox stays after a promotion, unlike SANDBOX-04, matching
    `Projects.promote_workflow/2`.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/yaml
- Status codes: 201 with the workflow and `location`; 403 `forbidden` for a
  viewer or non-member; 422 `invalid` with an entry at `#/data/attributes/yaml`
  whose detail says why (not YAML, not a mapping, no `steps`, a step with no id,
  a `next` naming a missing step); other graph and field errors under
  `#/data/attributes/yaml/...`; 402 plan limit.
- Request fields: `data.attributes.yaml` (required), `data.attributes.name`
  (overrides the YAML's)
- Response fields: the v3 `workflows` resource with triggers, jobs and edges in
  `included`
- Migrations: none
- Authorisation: `ProjectUsers :create_workflow` (editor+), `projects:write`.
- Unsure about:
  - The format. I read the v2 portability format, the one the export gives, with
    a new `YamlFormat.V2Import`. The v1 format isn't accepted.
  - Credentials named in YAML (`configuration:`) are dropped; each job comes in
    without one. Matching by owner and name was the other option.
  - An edge from a trigger is enabled exactly when its trigger is. The API's
    graph rules allow one enabled trigger edge, so the repo's own canonical
    fixture, with a disabled cron trigger and an enabled webhook both pointing
    at the first job, only imports if I do that. Even then, any workflow with
    two triggers is refused by the existing `GraphRules` (one enabled edge from
    triggers, counted after `Edge.changeset` enables trigger edges). The test
    strips the cron step from the fixture. I left `GraphRules` alone.
  - The body is JSON carrying YAML text, not a raw `application/yaml` body, so
    errors and the request reader stay the same as every other route.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes: GET /api/v3/projects/:project_id/workflows/:id/yaml
- Status codes: 200; 403 `forbidden` for a non-member (existing, unknown or
  malformed id); 404 for a member naming an unknown workflow; 400
  `invalid_parameter` malformed id; 409 `export_conflict` if the serializer
  refuses (duplicate keys).
- Request fields: none
- Response fields: `data.type: workflow-yaml`, `data.id` (the workflow's),
  `attributes.yaml`, `relationships.workflow`
- Migrations: none
- Authorisation: `ProjectUsers :access_project` (any member), `projects:write`.
- Unsure about: raw YAML versus JSON. Options: answer `application/yaml`, or
  wrap the text in a resource. I wrapped it so the Accept and error rules stay
  as they are, and so the import takes the same document back.

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/:id/copies
- Status codes: 201 with the copy and `location`; 403 `forbidden` for viewer or
  non-member; 404 / 400 for a member's unknown or malformed id; 422 `invalid`
  (`taken` at `#/data/attributes/name` for a name in use).
- Request fields: `data.attributes.name` (optional; default `"<name> copy"`)
- Response fields: the v3 `workflows` resource with included graph
- Migrations: none
- Authorisation: `ProjectUsers :create_workflow` (editor+), `projects:write`.
- Unsure about: the copy's triggers. Options: copy them as they are, or start
  them disabled. I chose disabled, so the copy never runs beside the original,
  and the webhook copy gets a new URL with no custom path. Copies stay in the
  same project; copying into another project is the project copy or the YAML
  route.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done
- Routes: POST /api/v3/projects/:project_id/workflows/:id/github-syncs
- Status codes: 202 saved and the sync dispatched (body: the workflow); 403
  `forbidden` for a viewer or non-member; 404/400 for a member's unknown or
  malformed id; 501 `not_implemented` when the instance has no GitHub app; 409
  `not_connected` when the project has no repo; 409 `being_edited` when the
  workflow is open in the editor; 422 `invalid` (missing `commit_message`, or
  workflow errors under `#/data/attributes/workflow/...`); 402 plan limit; 502
  `github_refused` when GitHub refuses (the save stands).
- Request fields: `data.attributes.commit_message` (required),
  `data.attributes.workflow` (optional; what the v2 workflow `PATCH` takes)
- Response fields: the v3 `workflows` resource with included graph
- Migrations: none
- Authorisation: `ProjectUsers :edit_workflow` and `:initiate_github_sync` (both
  editor+), `projects:write`.
- Unsure about:
  - Shape: one request that saves and pushes (as the editor's "save and sync")
    versus a separate push route after the v2 `PATCH`. I chose one request.
  - Order: the repo connection is checked before the save, so a project with no
    repo saves nothing. The editor saves first and then fails; I thought an API
    client is better served by nothing happening.
  - A push GitHub refuses leaves the save in place (502). Rolling the save back
    was the other option, but the editor doesn't either.
  - `instance.feature_off` maps to 501 `not_implemented`, the closest existing
    code. Not tested, because the test config always has a GitHub app.

## Where I stopped

All twelve stories have routes and tests. What I didn't get to:

- The sandboxes LiveView still runs its own merge steps instead of calling
  `Sandboxes.merge_and_retire/4`.
- No stale-write (`concurrent_edit`) tests for the new write routes, which
  `.claude/rules/api-tests.md` asks for on every write route.
- No `who may reach it` rows for unmet MFA on the new routes; MFA goes through
  `Decision` like every other route, and the shared MFA sweep passes.
- SANDBOX-04 isn't tested for the GitHub sync before and after or the editor
  reset; the GitHub-disabled (501) branch of GITHUB-02 isn't tested.
- COLLECTION-05 and CREDENTIAL-07 have no v3 routes (see each story).

## Test run

New test files (plus the credentials refusals file, which gained one test):

```
mix test test/lightning_web/controllers/api/v3/members \
  test/lightning_web/controllers/api/v3/projects/deleting_test.exs \
  test/lightning_web/controllers/api/v3/projects/copying_test.exs \
  test/lightning_web/controllers/api/v3/merges \
  test/lightning_web/controllers/api/v3/promotions \
  test/lightning_web/controllers/api/v3/workflows/yaml_and_copies_test.exs \
  test/lightning_web/controllers/api/v3/github_syncs \
  test/lightning_web/controllers/api/credentials/refusals_test.exs
```

66 tests, 0 failures.

New and nearby existing tests together (every API controller test, the API
guards: route docs, versions, codes, sentinel sweep; the MFA sweep; policies;
projects and sandboxes; workflows; the sandboxes LiveView; version control):

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning/policies test/lightning/projects \
  test/lightning/projects_test.exs test/lightning/workflows_test.exs \
  test/lightning/workflows test/lightning_web/live/sandbox_live \
  test/lightning/version_control_test.exs
```

1981 tests, 0 failures.

Existing tests I changed: `codes_test.exs` gained a row per new code, and the
operator table in `project_user_permissions_test.exs` classifies the new
`:copy_project` action as allowed. Neither was weakened.
