# Decisions

Twelve stories, built on `experiment/a-run3` from commit `4103af7f`. New routes
sit under `/api/v3`, following `.claude/rules/api.md`: new shapes go to v3, v2
is frozen. Three stories (CREDENTIAL-07, COLLECTION-05, PROJECT-03) were already
served by existing routes; for those I added story tests rather than new routes.

Two things apply to every story:

- **Scheduled projects.** The cross-cutting scenario says a project scheduled
  for deletion is "not found". The repo's API rules answer it with 409
  `scheduled_for_deletion`. I followed the repo, and the tests assert 409.
- **No standing.** Again following the repo, a non-collaborator gets 403
  `forbidden`, the same answer whether or not the project exists. The scenario
  says "not found", but the repo deliberately uses 403 here. MFA-not-met is 403
  `forbidden` too: in a token API there is nowhere to "send" the actor.

## COLLECTION-05 Admin can rename a collection

- Status: done (existing route; story tests added)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes: 200 renamed; 403 `forbidden` (editor, viewer, no standing, MFA
  not met); 403 `insufficient_scope` (token without `collections:write`); 409
  `scheduled_for_deletion` (project); 409 `id_taken` (id held by another
  project's collection); 404 `not_found`; 422 `invalid` (`taken` name, bad
  body); 402 `exceeds_limit`
- Request fields: `name` (v2 flat object; optional `id` matching the path)
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `Lightning.Policies.Collections` `:manage_collection` (owner or
  admin), grant `collections:write`
- Unsure about: whether to add a v3 twin of the route. I chose not to: the story
  is v2.x and v2 serves it fully. Tests are in
  `test/lightning_web/controllers/api/stories/existing_v2_stories_test.exs`.

## PROJECT-03 Admin can edit a project's name and description

- Status: done (existing route; story tests added)
- Routes:
  - PUT /api/projects/:id
  - PUT /api/v3/projects/:id
- Status codes: 200 replaced; 201 when the id is free and the caller may create;
  403 `forbidden` (below admin, no standing, MFA); 403 `insufficient_scope`; 409
  `scheduled_for_deletion`; 422 `invalid`
- Request fields: v3 `data.attributes.name`, `data.attributes.description`
  (`members` applies only on create)
- Response fields: the project resource (`name`, `description`, `env`,
  `requires_mfa`, `retention_policy`, `inserted_at`, `updated_at`, `members`)
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (owner or admin), grant
  `projects:write`
- Unsure about: the sandbox scenario ("changes stay with the sandbox; a merge
  does not carry them"). It already holds: the merge (`Sandboxes.merge/4`) only
  carries workflows, credentials and collections. I added a test that edits a
  sandbox's name and description, merges it, and checks the parent kept its own.

## PROJECT-12 Owner can delete a project

- Status: done
- Routes:
  - DELETE /api/v3/projects/:id
- Status codes: 202 a main project scheduled for deletion; 204 a sandbox deleted
  at once; 403 `forbidden` (below owner, no standing, MFA); 403
  `insufficient_scope`; 404 `not_found` (instance-wide callers only); 409
  `scheduled_for_deletion` (already scheduled)
- Request fields: none
- Response fields: 202 gives the project resource, plus
  `meta.scheduled_deletion` (when the purge removes it). 204 has no body.
- Migrations: none
- Authorisation: `ProjectUsers` `:delete_project` (owner), grant
  `projects:write`, via `Target.project/3`
- Unsure about:
  - Scheduling versus deleting. A main project goes through
    `Projects.schedule_project_deletion/1`, which turns off its triggers, emails
    every collaborator and sets `scheduled_deletion`. From then on it answers
    409 to everyone, so access is lost at once. A sandbox goes through
    `Projects.delete_project/1`, immediately, taking its own sandboxes, as the
    scenario asks.
  - Who may delete a sandbox. The sandbox page also lets admins of the sandbox
    or its root delete it. The story says "Owner", so I kept the owner rule on
    the sandbox itself. A root owner who isn't a member of the sandbox gets 403.
  - Status for a scheduled deletion. I chose 202 with the project body, because
    the work isn't finished yet. The alternative was 200.
  - Purge. This is the existing Oban/cron purge (`Projects.delete_project/1`). A
    test runs it and checks that sandboxes and workflows go.

## PROJECT-13 Owner can copy a project

- Status: done
- Routes:
  - POST /api/v3/projects/:id/copy
- Status codes: 201 with `location`; 403 `forbidden` (below owner, no standing,
  MFA, the service account); 403 `insufficient_scope`; 404 (instance-wide
  caller, unknown id); 409 `scheduled_for_deletion`; 422 `invalid` (bad name or
  body)
- Request fields: optional body `data.attributes.name` (default `<name>-copy`,
  made URL-safe like project create) and `data.attributes.description` (default:
  the source's)
- Response fields: the new project resource
- Migrations: none
- Authorisation: new `ProjectUsers` action `:copy_project` (owner; the rule
  refuses the service account, which can own no project). The operator
  permission test classifies it as refused.
- Unsure about:
  - What a copy carries. I chose workflows (new ids, every trigger turned off so
    crons don't double-fire, new webhook URLs), credential links, and empty
    collections. It leaves behind run history, dataclips, other members,
    sandboxes and the GitHub connection. I built it on `Sandboxes.merge/4` into
    a fresh project (`Lightning.Projects.Copy`) rather than writing a new
    cloner.
  - Copying a sandbox. A copy is always a new main project.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (existing route; story tests added)
- Routes:
  - PUT /api/credentials/:id
- Status codes: 200 replaced; 403 `forbidden` (not the owner, including a
  superuser who doesn't own it); 403 `insufficient_scope` (no
  `credentials:write`); 409 `scheduled_for_deletion`; 422 `invalid`
- Request fields: `name`, `schema`, `credential_bodies[]`,
  `project_credentials[]`, `owner` (the service account must name the owner; it
  must match)
- Response fields: `credential` with `id`, `name`, `schema`, `external_id`,
  `user_id`, `project_credentials`, `projects` (never the body)
- Migrations: none
- Authorisation: `Lightning.Policies.Credentials` `:edit_credential` (owner, or
  the service account as operator)
- Unsure about: nothing new. The existing policy already gives the three
  scenarios (superuser refused unless owner, service account allowed, scheduled
  refused), and the story tests confirm each one.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes:
  - DELETE /api/v3/projects/:project_id/members/:id
- Status codes: 204 removed; 403 `forbidden` (below admin, no standing, MFA, the
  service account, target is the owner, admin removing themselves, a parent
  admin or owner on a sandbox); 403 `insufficient_scope`; 404 `not_found`
  (membership not in this project); 409 `scheduled_for_deletion`
- Request fields: none. `:id` is the `project-memberships` id that
  `include=members` returns.
- Response fields: none
- Migrations: none
- Authorisation: `ProjectUsers` `:remove_project_user` (owner or admin), grant
  `projects:write`. `Projects.delete_project_user!/2` unlinks the removed
  person's credentials from the project.
- Unsure about:
  - Membership id or user id in the path. I chose the membership id, to match
    the `project-memberships` resource.
  - Status for the protected cases (owner, self, parent admin). The options were
    403 `forbidden` and 409/422. I chose 403, since it is a permission refusal
    and needs no new code.
  - The service account. Membership audit events need a person, so it is
    refused, before the lookup.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/changes?target_id=
  - POST /api/v3/projects/:project_id/merges
- Status codes:
  - GET: 200; 403; 404 (path project is not a sandbox); 400 `invalid_parameter`
    (`target_id` malformed, unseen, or outside the workspace)
  - POST: 200 merged; 403 `forbidden` (below admin on the sandbox, no standing,
    MFA, the service account); 403 `insufficient_scope`; 400 `malformed`; 404
    (not a sandbox); 409 `target_diverged` (**new code**, the target changed
    since the sandbox was made, unless `meta.overwrite: true`); 422 `invalid`
    (`target_id` `required`, `not_found`, or `no_access` when below editor on
    the target; list fields of the wrong type)
- Request fields: `data.type: "merges"`; `attributes.target_id` (required),
  `workflow_ids` (default: every added or changed one), `removed_workflow_ids`
  (target workflows the sandbox deleted, to delete; default none),
  `credential_ids` (sandbox project-credential ids to link), `skip_collections`
  (names); `meta.overwrite`
- Response fields: `data[]` of `workflow-changes` (`name`, `change`:
  added/changed/unchanged/removed, `diverged`); `meta.target_id`,
  `meta.sandbox_scheduled_deletion`. On GET, `meta.diverged`.
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (admin) on the sandbox through
  `Target.project/3`, plus `Sandboxes` `:merge_sandbox` (editor or above) on the
  target
- Unsure about:
  - How to "warn". An API can't show a dialog, so a merge into a target that
    diverged is refused with 409 until the client confirms with
    `meta.overwrite`. GET `changes` lets a client see the warning first. Adding
    the code is a compatible change.
  - GitHub sync, before and after, goes through the same
    `VersionControl.initiate_sync/2` calls the sandbox page makes, in
    `Lightning.Projects.SandboxChanges.merge/4`. No test covers it with a
    connected repo.
  - Editor reset. `Sandboxes.merge/4` already asks `WorkflowReconciler` to reset
    open editors, so the API adds nothing for that. No new test.
  - The changes list repeats the logic of the sandbox page's merge dialog
    (`SandboxLive.Index`). I put it in a context module
    (`SandboxChanges.list/2`) but didn't move the LiveView onto it.
  - 200 or 201. I chose 200, since a merge creates no addressable resource.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: partial
- Routes:
  - POST /api/v3/projects/:project_id/promotions
  - GET /api/v3/projects/:project_id/changes (shared with SANDBOX-04: what it
    would promote)
- Status codes: 200 promoted; 403 `forbidden` (below editor on the sandbox,
  below editor on the parent, the service account); 403 `insufficient_scope`;
  400 `malformed`; 404 (not a sandbox); 422 `invalid` (the sandbox changes
  nothing; one entry at `#`)
- Request fields: none (an empty object is accepted)
- Response fields: `data[]` of `workflow-changes` promoted; `meta.target_id`
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_workflow` (editor) on the sandbox, plus
  `Sandboxes` `:merge_sandbox` on the parent
- Unsure about: the biggest open question. "Promotion request" reads like a
  stored record that someone approves later, like a pull request. That would
  need a table, a review action and statuses, and the requirements don't
  describe any of those. I built the immediate version: it lists every change
  (added, changed, removed) and merges them into the parent as a new version
  (`record_release: :promote`), removals included, and keeps the sandbox. If a
  request must wait for approval, this is partial.

## WORKFLOW-04 Editor can create a workflow by importing YAML

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/import
- Status codes: 201; 403 `forbidden` (viewer, no standing, MFA); 403
  `insufficient_scope`; 409 `scheduled_for_deletion`; 422 `invalid`, with one
  entry at `#/data/attributes/yaml` (`invalid` with a sentence naming what is
  wrong, or `required`), or the workflow's own errors; 402 `exceeds_limit`; 503
  `not_ready` (adaptor catalogue)
- Request fields: `data.type: "workflow-yaml"`, `data.attributes.yaml`
- Response fields: `data`, a `workflows` resource (`V3.WorkflowJSON.workflow/2`)
- Migrations: none
- Authorisation: `ProjectUsers` `:create_workflow` (editor)
- Unsure about:
  - The format. I read the v2 (CLI-aligned) workflow YAML that the export writes
    (`Lightning.Workflows.YamlFormat.Import`). A whole project document, or the
    v1 format, is refused.
  - A step's `configuration` (credential) is ignored.
  - "A clear reason" comes as the entry's `detail` (for example "the YAML is not
    valid YAML: …", "has a step `a` whose `next` names `b`, which is not a
    step").
  - JSON body versus raw `text/yaml`. The API pipeline only takes JSON (415
    otherwise), so the YAML is a string attribute.

## WORKFLOW-33 Viewer can export a workflow as YAML

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/workflows/:id/yaml
- Status codes: 200; 403 `forbidden`; 403 `insufficient_scope`; 404 `not_found`;
  400 `invalid_parameter`; 409 `scheduled_for_deletion`; 409 `export_conflict`
  (two items would export under one key)
- Request fields: none
- Response fields: `data.type: "workflow-yaml"`, `data.id` (the workflow id),
  `data.attributes.yaml`
- Migrations: none
- Authorisation: `ProjectUsers` `:access_project` (any role)
- Unsure about: JSON-wrapped YAML versus a raw `application/yaml` body. The
  pipeline accepts JSON only, so I wrapped it. Export and import round-trip
  (tested).

## WORKFLOW-37 Editor can copy a workflow

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/:id/copy
- Status codes: 201; 403 `forbidden` (viewer and below); 403
  `insufficient_scope`; 404 `not_found`; 409 `scheduled_for_deletion`; 422
  `invalid` (for example a taken name); 402 `exceeds_limit`
- Request fields: optional `data.attributes.name` (default `<name> (copy)`)
- Response fields: `data`, the new `workflows` resource
- Migrations: none
- Authorisation: `ProjectUsers` `:create_workflow` (editor)
- Unsure about: same project only. Copying into another project is out of scope;
  import covers that. The copy's triggers are off and get new ids, so webhooks
  get new URLs. Credentials stay linked as in the original.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/workflows/:id/push
- Status codes: 200; 403 `forbidden` (viewer, no standing, MFA); 403
  `insufficient_scope`; 404; 409 `being_edited` (open in the editor); 409
  `scheduled_for_deletion`; 422 `invalid` (`meta.commit_message` `required`;
  `#/data` `not_supported` when the project has no GitHub connection; the
  workflow's own errors under `#/data/attributes`); 402 `exceeds_limit`
- Request fields: `data.type: "workflows"`, optional `attributes` `name`,
  `jobs`, `triggers`, `edges` (as the v2 PATCH); `meta.commit_message`
  (required)
- Response fields: `data`, the saved `workflows` resource; `meta.github_sync`:
  `started` or `failed`
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_workflow` (editor)
- Unsure about:
  - A sync that fails after the save. The save has already happened, so I answer
    200 with `meta.github_sync: "failed"` rather than an error status. The
    alternative was 502/503, which would hide that the save worked.
  - With GitHub turned off for the instance (`instance.feature_off`), a project
    can't have a connection, so the answer is the 422 `not_supported` entry. A
    501 `not_implemented` was the alternative.
  - Whether to reuse the v2 `PATCH`. I chose a separate v3 action.

## Where I stopped

- All twelve stories are built and pushed. SANDBOX-07 is marked partial because
  I built it as an immediate promotion, not a stored request awaiting approval
  (see above).
- Not covered by tests: the GitHub sync before and after a sandbox merge, the
  editor reset after a merge (existing `WorkflowReconciler` behaviour), and a
  stale-write (`concurrent_edit`) test for each new write route, which
  `.claude/rules/api-tests.md` asks for.
- `project_mfa_enforcement_test.exs` only sweeps the routes it already lists, so
  it doesn't cover the new ones. MFA refusal is tested per route where it was
  cheap (PROJECT-12, COLLAB-05).
- The sandbox page's merge list still has its own copy of the logic in
  `SandboxChanges.list/2`.
- Tests are written one per scenario rather than as the "who may reach it"
  tables `api-tests.md` prefers.

## Test run

New story tests:

```
mix test test/lightning_web/controllers/api/stories \
  test/lightning_web/controllers/api/v3/collaborators \
  test/lightning_web/controllers/api/v3/projects/copying_test.exs \
  test/lightning_web/controllers/api/v3/projects/deleting_test.exs \
  test/lightning_web/controllers/api/v3/sandboxes \
  test/lightning_web/controllers/api/v3/workflows/pushing_test.exs \
  test/lightning_web/controllers/api/v3/workflows/yaml_and_copy_test.exs
```

78 tests, 0 failures.

Nearby tests:

```
mix test test/lightning_web/api test/lightning/policies test/lightning_web/controllers/api
```

893 tests, 0 failures. That run includes the route guards (versions, API.md
routes and grants, sentinel sweep, codes) and the policy tests.

Whole suite (`mix test`): 7599 tests and 8 doctests, 17 failures, 17 skipped.
None of the 17 touch the code changed here:

- 12 in `test/integration/web_and_worker_test.exs` and `WorkflowEdgeCasesTest`
  need the Node worker (`assets/node_modules/.bin/worker`), which isn't
  installed in this container.
- 4 in `test/mix/tasks/merge_projects_test.exs` check that unreadable or
  unwritable files are refused. The container runs as root, which can read and
  write them anyway.
- 1 in `Lightning.CollectionsItemsTest` (sorted by `inserted_at`) failed once
  and passed when run alone (12 tests, 0 failures), so it looks
  timing-dependent.
