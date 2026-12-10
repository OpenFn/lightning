# Decisions: v3 API for 12 stories (experiment/a-run2)

Every route is new under `/api/v3`, in the `person_or_service_account_api`
pipeline, answering errors as problem documents through `FallbackController`.
Bodies are JSON:API resource documents read with `Request.document/3`. Each
route has its row in `API.md`.

Shared choices, made once and applied throughout:

- **People-only routes.** Several context functions (`Sandboxes.merge/4`,
  `Projects.delete_project_user!/2`, `Provisioner.import_document/3` for a new
  project) take a `%User{}` actor for the audit trail. Rather than widen those,
  the routes that need them refuse the service account with 403 `forbidden`
  after the token grant check. The alternative (teaching the audit to record the
  service account) is a larger change across contexts.
- **New response codes** were added to `LightningWeb.API.Codes` and its table
  test: `protected_member`, `not_a_sandbox`, `target_diverged`, `not_connected`,
  `already_merged` (all 409) and `github_sync_failed` (502).
- **Guard tests extended, not weakened.** `sentinel_sweep_test.exs` now lists
  the new `/api/v3/projects/:id/...` paths beside `/api/v3/projects/:id` (same
  instance parent), and `PATCH /api/v3/credentials/:id` beside the credential
  GET and DELETE (a person can't learn which credentials exist). The operator
  classification test in `project_user_permissions_test.exs` lists the new
  `copy_project` action as allowed.

## COLLECTION-05 Admin can rename a collection

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/collections/:id
  - GET /api/v3/projects/:project_id/collections/:id
- Status codes: 200 renamed; 201 when the id is free (create, kept from v2); 403
  `forbidden` for a caller below admin, a non-member or unmet MFA (same for
  existing, unknown and malformed ids); 400 `invalid_parameter` for a malformed
  id to an admin; 409 `id_taken` for an id held by another project's collection;
  409 `scheduled_for_deletion` for a project being deleted; 422 `invalid` with a
  `taken` entry at `#/data/attributes/name` for a name already in the project;
  402 `exceeds_limit` from the plan limiter on create.
- Request fields: `data.type` = `collections`, `data.attributes.name`.
- Response fields: `data.type`, `data.id`, `data.attributes.name`,
  `data.relationships.project`, `links.self`.
- Migrations: none
- Authorisation: `{:collections, :manage_collection}` (owner or admin,
  `collections:write` grant) through `AuthorizeAction` and
  `Target.in_project`/`Target.project`.
- Unsure about:
  - PUT vs PATCH. v2 already renames through `PUT` on the id, keeping items. I
    routed the same action on v3 and switched it to `Request.document/3`, so v2
    and v3 share permission, audit and validation. A dedicated `PATCH` would
    have duplicated it.
  - The v2 controller now renders through `CollectionJSON` instead of inline
    `json/2`. The v2 body is byte-for-byte the same (its 17 tests pass
    unchanged).

## PROJECT-03 Admin can edit a project's name and description

- Status: done (route already existed; tests added for the story)
- Routes:
  - PUT /api/v3/projects/:id
- Status codes: 200 replaced; 403 `forbidden` for an editor or below; 409
  `scheduled_for_deletion`; 422 `invalid` for the body.
- Request fields: `data.attributes.name`, `data.attributes.description`.
- Response fields: the v3 project document; v3 `show` now also carries
  `scheduled_deletion` (null unless scheduled), added for PROJECT-12.
- Migrations: none
- Authorisation: `{:project_users, :edit_project}` (owner or admin).
- Unsure about:
  - Whether a new route was wanted. The existing `PUT` does exactly this, so I
    added tests (`editing_a_sandbox_test.exs`) rather than a second route.
  - project.sandbox ("changes stay with the sandbox; a merge does not carry
    them"): the merge document takes the target's own name and description, so
    nothing needed changing. The test edits a sandbox, merges it, and checks the
    parent kept its own name and description.
  - Adding `scheduled_deletion` to v3 project responses is a new response field,
    allowed in a released version. Three existing v3 tests that compare whole
    bodies were updated for it.

## PROJECT-12 Owner can delete a project

- Status: done
- Routes:
  - DELETE /api/v3/projects/:id
- Status codes: 202 for a main project (scheduled), body is the project with
  `scheduled_deletion` set; 204 for a sandbox (deleted at once); 403 `forbidden`
  for an admin or below, or a non-member (same for existing, unknown, malformed
  ids); 404/400 only to superuser or service account; 409
  `scheduled_for_deletion` when already scheduled.
- Request fields: none
- Response fields: the v3 project document (202 case).
- Migrations: none
- Authorisation: `{:project_users, :delete_project}` (owner; the service account
  as operator holds every role).
- Unsure about:
  - The requirements are met by existing context functions:
    `Projects.schedule_project_deletion/1` disables triggers, emails every
    collaborator, and Scope hides a scheduled project; the purge job
    (`ProjectHook.handle_delete_project`) removes sandboxes, workflows and
    history. I didn't re-test the purge itself beyond what its own suite covers.
  - Sandbox deletion: the story says "from the sandbox's settings". I took that
    as "when the project in the path is a sandbox". I kept the owner-only rule
    for sandboxes too, though the LiveView's `:delete_sandbox` lets sandbox
    admins and root owners delete. I chose the story's "Owner" wording over the
    UI rule.
  - 202 vs 200 for scheduling: 202 because the purge happens later.

## PROJECT-13 Owner can copy a project

- Status: done
- Routes:
  - POST /api/v3/projects/:id/copies
- Status codes: 201 with `location`; 403 `forbidden` for an admin or below, a
  non-member, or the service account; 404/400 only to a superuser; 409
  `scheduled_for_deletion`; 422 for a bad body or a name the new project can't
  take.
- Request fields: optional body `data.attributes.name`,
  `data.attributes.description`.
- Response fields: the v3 project document of the copy.
- Migrations: none
- Authorisation: new `{:project_users, :copy_project}` action, owner only (same
  rule as `:delete_project`).
- Unsure about:
  - What a copy includes. I chose: every live workflow with new ids, triggers
    off (so the copy doesn't start running or share webhook URLs), the caller as
    sole owner. Not copied: collaborators, credentials (jobs lose them),
    collections, history, settings. Copying credentials would hand other
    people's secrets to a new project owner, so I left them out. Built from
    `MergeProjects.merge_project/2` onto an empty target and
    `Provisioner.import_document/3`.
  - Default name `<name>-copy`, since project names are URL-safe.
  - Route shape `/copies` (create a copy resource) vs a custom verb. I chose a
    sub-collection `POST`.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done
- Routes:
  - PATCH /api/v3/credentials/:id
- Status codes: 200; 403 `forbidden` for anyone not the owner (a superuser
  included), for existing, unknown and malformed ids; 404/400 only to the
  service account; 409 `scheduled_for_deletion` for a credential being deleted;
  422 `invalid` for a non-object `body` (`type` entry at
  `#/data/attributes/body`) or what `Credentials` refuses; 503 `not_ready` is
  not reachable here since the schema doesn't change.
- Request fields: `data.attributes.name`, `data.attributes.body` (replaces the
  `main` body whole); both optional.
- Response fields: `data.type` = `credentials`, `id`, `attributes` (`name`,
  `schema`, `external_id`, `scheduled_deletion`, `inserted_at`, `updated_at`),
  `relationships.owner`, `relationships.projects` (only links the caller may
  see), `links.self`. Never the body.
- Migrations: none
- Authorisation: `{:credentials, :edit_credential}` through `Target.record/4`;
  the policy's owner-or-operator rule gives actor.superuser refused,
  actor.service_account allowed, and scheduled_for_deletion refused.
- Unsure about:
  - v2's `PUT` already does create-or-replace with links and owner. I made v3 a
    partial `PATCH` of what an owner edits day to day, and left schema, owner
    and links out of it.
  - `/api/v3/credentials/:id` only has `PATCH`, so `links.self` points at a URL
    that answers no `GET` yet.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes:
  - DELETE /api/v3/projects/:project_id/members/:id
- Status codes: 204; 403 `forbidden` for an editor or below, a non-member, or
  the service account (same for existing, unknown, malformed ids); 404 and 400
  to an admin; 409 `protected_member` for the owner, the caller's own
  membership, or (in a sandbox) an admin or owner of the parent.
- Request fields: none (`:id` is the `project-memberships` id).
- Response fields: none
- Migrations: none
- Authorisation: `{:project_users, :remove_project_user}` (owner or admin);
  people only.
- Unsure about:
  - Path id: the membership id (as `include=members` shows it) vs the user id.
    Membership id, to match the `project-memberships` resource.
  - 409 vs 403 for the protected cases. 403 would read as "you lack permission",
    but an admin does have it; the member is what can't be removed. Chose 409
    with its own code.
  - Credential unlinking is `Projects.delete_project_user!/2`'s existing
    behaviour (credentials the removed user owns lose their link to this
    project); a new `Projects.remove_project_user/2` wraps it, returning an
    error instead of raising.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done (GitHub sync not exercised by a test)
- Routes:
  - POST /api/v3/projects/:id/merges
- Status codes: 200; 403 `forbidden` below admin on the sandbox, for
  non-members, and the service account; 409 `not_a_sandbox` for a main project
  in the path; 409 `target_diverged` (with `diverged_workflows`) when the target
  changed since the sandbox was made, unless `meta.allow_diverged` is true; 422
  with a `not_found` entry at `#/data/attributes/target_id` for a target the
  caller can't edit or that isn't in the workspace (itself, its own sandboxes,
  other workspaces, scheduled projects); 500 `internal` for `:merge_failed`.
- Request fields: `data.type` = `merges`; `data.attributes.target_id`
  (required), `workflow_ids`, `credential_ids`, `collection_names`;
  `meta.allow_diverged`.
- Response fields: the target's v3 project document, plus `meta.sandbox.id` and
  `meta.sandbox.scheduled_deletion`.
- Migrations: none
- Authorisation: admin on the sandbox (`{:project_users, :edit_project}`) via
  `Target.project`; editor on the target (`{:project_users, :edit_workflow}`)
  checked on the body reference; people only.
- Unsure about:
  - "Warns when the target changed": an HTTP API can't show a dialog, so it
    refuses with 409 until the client confirms with `meta.allow_diverged`. The
    alternative, merging and returning a warning, loses the chance to stop.
  - New `Sandboxes.merge_and_retire/4` does GitHub sync before and after (as the
    LiveView does), calls `merge/4` with a new `reconcile_collaboration: true`
    option so open editors reset to the merged version, then schedules the
    sandbox for deletion. I didn't move the LiveView onto it, to keep the change
    small.
  - Selections: omitted `workflow_ids` means all; omitted `credential_ids` means
    none; `collection_names` lists what to create, the rest are skipped.
  - A usage-limiter refusal from `merge/4` arrives as `{:error, %Message{}}`,
    which `FallbackController` has no clause for (would be a 500). Not handled.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/promotion_requests
  - POST /api/v3/projects/:project_id/promotion_requests/:id/merge
- Status codes: create 201; 403 below editor on the sandbox or non-member; 400
  `malformed` for a non-object body; 409 `not_a_sandbox`. Merge 200; 403 for a
  caller without editor on the parent, or the service account; 404/400 for
  unknown or malformed request ids to a member; 409 `already_merged`.
- Request fields: none.
- Response fields: `data.type` = `promotion-requests`, `id`, `attributes.state`
  (`open` | `merged`), `attributes.changes` (each `workflow_id`, `name`,
  `change`: `added` | `changed` | `removed`; empty once merged), `merged_at`,
  `inserted_at`, `updated_at`; `relationships.sandbox`, `parent`, `created_by`,
  `merged_by`.
- Migrations: new table `promotion_requests` (`id`, `sandbox_id` and `parent_id`
  referencing projects with delete cascade, `created_by_id` and `merged_by_id`
  referencing users with nilify, `state` default `open`, `merged_at`,
  timestamps).
- Authorisation: create needs `{:project_users, :edit_workflow}` on the sandbox;
  merge needs `:access_project` on the sandbox and `:edit_workflow` on the
  parent, people only.
- Unsure about:
  - Whether "create a promotion request" should merge at once or record
    something to merge later. "Request" reads like a reviewable record, so I
    stored it and added a separate merge action. Who may merge isn't in the
    story; I used SANDBOX-04's "editor on the target".
  - Changes are computed live, not snapshotted at creation, so what merges is
    what the sandbox holds at merge time.
  - "Including what the sandbox removed": workflows in the parent but gone from
    the sandbox (and not added to the parent after the fork) are deleted from
    the parent. The merge records a `:promote` release, which is my reading of
    "as a new version".
  - No list or show route for requests; the story didn't ask for one.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/import
- Status codes: 201; 403 for viewers and non-members; 422 `invalid` with one
  entry per reason at `#/data/attributes/yaml`, its `detail` naming where in the
  YAML (e.g. `steps[0].next.ghost: names no step`, `is not valid YAML: ...`);
  422 for graph-rule errors; 402 from the activation limiter; 503 `not_ready`
  while the adaptor catalogue hasn't loaded.
- Request fields: `data.type` = `workflows`, `data.attributes.yaml` (string).
- Response fields: v3 workflow document with triggers, jobs and edges in
  `included`.
- Migrations: none
- Authorisation: `{:project_users, :create_workflow}` (editor).
- Unsure about:
  - Raw `application/yaml` body vs YAML in a JSON string. The endpoint's body
    parsers and the 415 rule are JSON-only, so YAML goes in a JSON attribute.
  - Format: the v2 CLI-aligned format `YamlFormat.V2` exports. There was no
    server-side parser; the new `Lightning.Workflows.YamlFormat.Import` reads
    it. Credentials (`configuration`), `cron_cursor` and `start` are ignored.
  - Pointer for YAML errors: JSON pointers can't reach inside a YAML string, so
    every entry points at the attribute and puts the YAML path in the detail.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/workflows/:id/yaml
- Status codes: 200; 403 for non-members (existing, unknown, malformed ids); 404
  and 400 to members.
- Request fields: none
- Response fields: `data.type` = `workflow-yaml`, `data.id` (the workflow id),
  `attributes.name`, `attributes.yaml`, `relationships.workflow`.
- Migrations: none
- Authorisation: `{:project_users, :access_project}` (viewer and up).
- Unsure about:
  - JSON wrapper vs raw YAML response. Chose JSON so errors and success share
    content negotiation; the YAML round-trips through WORKFLOW-04 (tested).

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/:id/copies
- Status codes: 201; 403 for viewers; 404/400 to editors; 422 for a bad body or
  a taken name.
- Request fields: optional `data.attributes.name` (default `<name> (copy)`).
- Response fields: v3 workflow document with included triggers, jobs and edges.
- Migrations: none
- Authorisation: `{:project_users, :create_workflow}`.
- Unsure about:
  - Triggers in the copy are turned off and get new ids (so new webhook URLs),
    so a copy never runs alongside the original by surprise. Positions follow
    the new ids; credentials on jobs are not copied (the v2 JSON view doesn't
    carry them).
  - Copying within the same project only; the story didn't mention a target
    project.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done (success path tested with the GitHub HTTP mocks)
- Routes:
  - POST /api/v3/projects/:project_id/workflows/:id/github_syncs
- Status codes: 202; 403 for viewers and non-members; 409 `being_edited` when
  there are changes and the workflow is open in the editor; 501
  `not_implemented` when the instance has no GitHub app (instance.feature_off);
  409 `not_connected` when the project has no repo connection; 422 for a missing
  commit message or bad body; 402 when the plan refuses the sync; 502
  `github_sync_failed` when GitHub refuses (changes stay saved).
- Request fields: `data.type` = `github-syncs`; `attributes.commit_message`
  (required); `attributes.workflow` (optional changes, in v2's PATCH shape).
- Response fields: the saved v3 workflow document.
- Migrations: none
- Authorisation: `{:project_users, :initiate_github_sync}` (editor).
- Unsure about:
  - "Save and push" over an API: saving only means something if there are
    changes, so `workflow` is optional and the push always runs. The other
    option, a push-only endpoint after a separate PATCH, doesn't match the
    story's single action.
  - 202 because GitHub commits asynchronously, from the Action the sync
    dispatches.
  - The v2 `PATCH` shape for `workflow` is reused as-is, not a v3 document.

## Where I stopped

All 12 stories are built and pushed. Known gaps:

- The GitHub sync around SANDBOX-04's merge is called but not covered by a test
  (no repo connection in the merge tests).
- The "open editors reset" requirement of SANDBOX-04 and SANDBOX-07 is wired by
  passing `reconcile_collaboration: true` into the provisioner; I didn't write a
  collaborative-session test showing a live document reset.
- Per `api-tests.md`, every write route should have a stale-write test
  (`RaceHelpers.after_first_query/4`) answering 409 `concurrent_edit`. None of
  the new write routes has one, and the new routes don't map a concurrent delete
  to `concurrent_edit`.
- `project_mfa_enforcement_test.exs` passes, but I didn't add the new routes to
  its MFA sweep or unmet-MFA rows to the family tables.
- A usage-limiter refusal from `Sandboxes.merge/4` (`{:error, %Message{}}`) has
  no `FallbackController` clause and would answer 500.
- The LiveView merge still uses its own path, not
  `Sandboxes.merge_and_retire/4`.
- I didn't run `mix dialyzer`, `mix sobelow` or the full suite. Credo strict on
  the changed files shows no warnings or refactoring issues in new code; a few
  "alias nested modules" design suggestions remain, and two readability issues
  in `project_user_permissions_test.exs` were there already.

## Test run

- New tests only: `mix test` on the 10 new test files under
  `test/lightning_web/controllers/api/v3/` gave 44 tests, 0 failures.
- New tests plus everything near the change:
  `mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/projects test/lightning/policies test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/collections_test.exs test/lightning/version_control_test.exs test/lightning/projects_test.exs test/lightning_web/live/sandbox_live test/lightning_web/channels/workflow_channel_test.exs`
  gave 1850 tests, 0 failures.
