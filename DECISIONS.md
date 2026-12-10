# Decisions: SANDBOX area

Built from `OpenFn/lightning-api-spec` at `cd7628a2`, on Lightning `4103af7f`.
Every route is under `/api` (v2), not `/api/v3`, because the spec names `/api`
paths for every sandbox route and `.claude/rules/api.md` allows new endpoints in
a released version. Two v3-only stories (07, 08) are there too, for the same
reason. The rules' alternative, a `/api/v3` scope with a `V3.*JSON` view, was
the other option; I chose the spec's paths.

Shared changes behind several stories:

- `Lightning.Policies.Sandboxes` gained a `%Scope{}` clause, so the API asks it
  through `Permissions.permit/4` and `Decision.project/4` (grant
  `projects:write`, MFA, standing, then 409 for a project scheduled for
  deletion). The rules read Scope facts (`Scope.holds_role?/2`) plus the
  existing root-project cascade. The old `%User{}` clauses are unchanged, so the
  LiveViews behave as before.
- Only a `%User{}` actor passes a sandbox rule. `Lightning.Projects.Sandboxes`
  takes a `User` as actor everywhere, so the service account gets 403 on every
  sandbox write. It can list sandboxes.
- `LightningWeb.API.Target.project_by/3` picks the permission from the project,
  so `DELETE` and `PUT /api/projects/:id` follow the sandbox rules for a sandbox
  and the project rules for a root.
- Merge preview and merge orchestration moved out of the LiveView's private
  helpers into `Sandboxes.merge_preview/2`, `Sandboxes.mergeable_target?/2` and
  `Sandboxes.merge_and_retire/4`. The LiveView still uses its own copies; I
  didn't switch it over.

## SANDBOX-01 Editor can create a sandbox from a project

- Status: done
- Routes:
  - PUT /api/projects/:project_id/sandboxes/:id
- Status codes: 201 created; 200 when that sandbox already exists under this
  parent (unchanged); 403 `forbidden` (viewer, non-member, unmet MFA, service
  account, missing or malformed parent id to a non-instance-wide caller); 403
  `insufficient_scope` (no `projects:write`); 409 `scheduled_for_deletion`
  (parent scheduled); 400 `invalid_parameter` (`:id` not a UUID, to a permitted
  caller); 409 `id_taken` (id held by any other project); 422 `invalid` with
  `taken` at `#/name`, `required` at `#/name`, `unknown_key`, `format` at
  `#/color`, `not_found` at `#/dataclip_ids`, and `not_allowed` at path
  `project_id` beyond the nesting depth; 402 `exceeds_limit` from
  `ProjectLimiter.limit_new_sandbox/1`.
- Request fields: `name` (required), `color` (hex), `env`, `dataclip_ids` (named
  dataclips to copy).
- Response fields: the sandbox as `GET /api/projects/:id` gives it (`type`,
  `id`,
  `attributes.name/description/env/requires_mfa/retention_policy/inserted_at/updated_at/members`,
  `links`).
- Migrations: none. `Sandboxes.provision/3` now takes an optional `:id`, so the
  client's id is used.
- Authorisation: `AuthorizeAction {:sandboxes, :provision_sandbox}` for the
  grant; `Target.project` on the parent with `:provision_sandbox` (owner, admin
  or editor on the parent, MFA met, a `User`).
- Unsure about:
  - Workflows, credential links, collaborators, settings, named dataclips, empty
    collections and disabled triggers all come from the existing `provision/3`;
    I tested each but didn't change how they are copied.
  - Nesting depth: spec says 422 without an entry. I chose a `not_allowed` entry
    at path `project_id`, since it's about the parent, not the body.
  - A repeat `PUT` with a different body answers 200 unchanged, as the spec
    says, rather than renaming.
  - Name uniqueness is checked against all siblings, scheduled ones included,
    matching the database constraint.

## SANDBOX-02 Viewer can list a project's sandboxes

- Status: done
- Routes:
  - GET /api/projects/:project_id/sandboxes
- Status codes: 200; 403 `forbidden` (no standing, unmet MFA, unknown id); 403
  `insufficient_scope`; 409 `scheduled_for_deletion`.
- Request fields: `page`, `page_size`.
- Response fields: a page as `GET /api/projects` gives it (`data`, `included`,
  `meta`, `links`).
- Migrations: none.
- Authorisation: `{:project_users, :access_project}` on the parent. The list
  itself is `Projects.paginate_sandboxes_for/3`: a person sees only direct, live
  sandboxes they have a membership row on; the service account sees all.
- Unsure about:
  - "Collaborates on" read as a membership row. A support user or a root admin
    with no row on the sandbox doesn't see it. The alternative was to list
    everything the caller could open (root cascade, support access).
  - `depth=all`, `include=scheduled` and `include=permissions` are planned scope
    and not built.

## SANDBOX-03 Admin can edit a sandbox's details

- Status: done
- Routes:
  - PUT /api/projects/:id (existing route, extended)
- Status codes: 200; 403 `forbidden` (editor, admin of an intermediate parent,
  unmet MFA); 422 `invalid` with `taken` at `#/name` for a sibling's name, and
  `format` for a bad colour; other codes as the existing route.
- Request fields: `name`, `description`, and new optional `color`. (`members`,
  `notify` only apply on create, as before.)
- Response fields: as `GET /api/projects/:id`.
- Migrations: none.
- Authorisation: for a sandbox, `{:sandboxes, :update_sandbox}`: owner or admin
  of the sandbox, or of the root project (cascade). A root project keeps
  `{:project_users, :edit_project}`.
- Unsure about:
  - Spec says this is the route (`PUT /api/projects/:id`). Adding `color` to a
    v2 body is a new optional input, which the rules allow. `color` applies to
    root projects too.
  - `env` is not editable here: the spec says it can't change after creation.
    SANDBOX-08 adds a separate route for it, which contradicts that line; see
    there.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done
- Routes:
  - POST /api/projects/:project_id/sandboxes/:id/merge_previews
  - POST /api/projects/:project_id/sandboxes/:id/merges
- Status codes: preview 200, merge 201; 403 `forbidden` (no standing on
  `:project_id`, or not owner/admin of the sandbox or its root); 404 `not_found`
  (`:id` isn't a direct sandbox of `:project_id`); 400 `invalid_parameter` /
  `malformed`; 422 `invalid` with `not_found` at `#/target_project_id` (target
  the caller isn't editor+ on, or unknown), `not_allowed` there (target is the
  sandbox, its descendant, scheduled, or another workspace), `type`, and
  `not_found` at `#/workflow_ids/N`, `#/deleted_target_workflow_ids/N`,
  `#/credential_ids/N`, `#/collections/N` for choices the merge can't bring
  across; 402 from the limiter; 409 `concurrent_edit` when `Sandboxes.merge/4`
  answers `:merge_failed`.
- Request fields: `target_project_id` (default parent), `workflow_ids` (default
  all the sandbox's), `deleted_target_workflow_ids` (default none),
  `credential_ids` (credential ids, default all sandbox-only ones),
  `collections` (names to create, default all missing ones).
- Response fields: preview: `target_project_id`, `workflows[]` (`name`,
  `source_workflow_id`, `target_workflow_id`, `change`, `diverged`),
  `credentials[]` (`project_credential_id`, `credential_id`, `name`),
  `collections[]`, `warnings[]` (`code: "diverged"`, `workflow`, `detail`).
  Merge: the target as `GET /api/projects/:id`, plus `meta.sandbox_deletion`
  (`scheduled` / `not_scheduled`) and `meta.warnings`.
- Migrations: none.
- Authorisation: standing on `:project_id`, then `{:sandboxes, :delete_sandbox}`
  on the sandbox (the source side), then `{:sandboxes, :merge_sandbox}` on the
  target (editor+). GitHub sync before and after, scheduling deletion and editor
  reset come from `Sandboxes.merge_and_retire/4` and `Sandboxes.merge/4`
  (`WorkflowReconciler`).
- Unsure about:
  - Order of checks: the spec wants permission on the path's project first. I
    check standing on `:project_id`, then the id, then the sandbox rule. So a
    sandbox admin with no row on the parent is refused, though the sandbox rule
    alone would let them in. The alternative was to check the sandbox rule
    first, which breaks the 400/404 order the sentinel sweep holds.
  - The source side uses `:delete_sandbox` (owner/admin), as the policy's docs
    say the merge button and cleanup do. The spec says "owner or admin of the
    sandbox".
  - "Warns when the target changed": `diverged` per workflow plus a `warnings`
    list on both preview and merge. The merge doesn't refuse on divergence.
  - Credentials are chosen by credential id, mapped internally to
    project-credential ids, since the spec's preview lists `credential_id`.
  - Choosing deletions and credentials is "planned additional scope" in the
    spec; the story requires choosing, so I built it.
  - Editor reset and GitHub sync are not separately tested here; they come from
    existing code paths.

## SANDBOX-05 Admin can delete a sandbox

- Status: done
- Routes:
  - DELETE /api/projects/:id
- Status codes: 204; 403 `forbidden` (editor, non-member, unmet MFA, unknown or
  malformed id to a non-instance-wide caller); 403 `insufficient_scope`; 409
  `scheduled_for_deletion` when already scheduled; 404/400 to a superuser or the
  service account for unknown/malformed ids.
- Request fields: none.
- Response fields: none.
- Migrations: none.
- Authorisation: `Target.project_by/3`: `{:sandboxes, :delete_sandbox}` for a
  sandbox (owner/admin of it, or owner/admin of the root),
  `{:project_users, :delete_project}` for a root project. Work by
  `Sandboxes.schedule_sandbox_deletion/2`, which takes the subtree.
- Unsure about:
  - The route also deletes root projects now (owners), through
    `Projects.schedule_project_deletion/1`, which records no audit event. The
    spec says the route should pass the actor; that function takes none, so I
    left it.
  - Root admins who aren't members of the sandbox can delete it (tested).

## SANDBOX-06 Admin can restore a sandbox scheduled for deletion

- Status: done
- Routes:
  - DELETE /api/projects/:id/scheduled_deletion
- Status codes: 200 with the sandbox; 404 `not_found` when it isn't scheduled;
  403 `forbidden` (editor, stranger, unknown id, any root project); 403
  `insufficient_scope`; 402 from `ProjectLimiter.limit_new_sandbox/1`.
- Request fields: none.
- Response fields: as `GET /api/projects/:id`.
- Migrations: none.
- Authorisation: `{:sandboxes, :cancel_scheduled_deletion}`, decided outside
  `Decision.project/4` because that refuses a scheduled project: grant, then the
  existing owner/admin rule on the sandbox or root. Work by
  `Sandboxes.cancel_scheduled_sandbox_deletion/2`, subtree included.
- Unsure about:
  - Restoring a root project (superuser or service account in the spec) isn't
    built; the policy refuses a root, so it's 403. Out of this area's stories.
  - A caller refused by the rule hears 403 even when the sandbox doesn't exist,
    as for any project; only instance-wide callers hear 404.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: done
- Routes:
  - PUT /api/projects/:project_id/promotion_requests/:id
  - GET /api/projects/:project_id/promotion_requests/:id
  - POST /api/projects/:project_id/promotion_requests/:id/merges
- Status codes: `PUT` 201 created, 200 when it exists; `GET` 200; merge 201. 403
  `forbidden` (viewer on the sandbox for `PUT`; not editor+ on the parent for
  merge; no standing); 403 `insufficient_scope`; 400 `invalid_parameter`; 404
  `not_found` (unknown request, or any request on a root project); 409
  `id_taken` (id held by another sandbox's request); 422 `invalid` with
  `not_allowed` at path `project_id` when the project isn't a sandbox, and
  `not_allowed` at path `id` when the request is already merged; 409
  `concurrent_edit` for `:merge_failed`.
- Request fields: none (an empty object).
- Response fields: `type: "promotion-requests"`, `id`, `attributes.state`
  (`open`/`merged`), `sandbox_id`, `target_project_id`, `changes[]` (`name`,
  `source_workflow_id`, `target_workflow_id`, `change` of
  `new`/`changed`/`deleted`, `diverged`), `merged_at`, `inserted_at`,
  `links.self`.
- Migrations: new table `sandbox_promotion_requests` (`id`, `sandbox_id` →
  projects cascade, `target_project_id` → projects cascade, `created_by_id`,
  `merged_by_id` → users nilify, `state` string default `open`, `changes` jsonb,
  `merged_at`, timestamps).
- Authorisation: `PUT`: new `:create_promotion_request` action in
  `Lightning.Policies.Sandboxes`, owner/admin/editor on the sandbox. `GET`:
  `{:project_users, :access_project}`. Merge: standing on the sandbox, then
  `{:sandboxes, :merge_sandbox}` on the parent.
- Unsure about:
  - The spec has no promotion request. I designed it as a stored record under
    the sandbox (`project_id` is the sandbox), since "create a request" implies
    something to review later. The alternative was a stateless preview, which
    the merge preview already covers.
  - "As a new version": the merge passes `record_release: :promote`, so each
    workflow brought across gets a `WorkflowRelease` of kind `promote` with the
    sandbox as source (tested).
  - "Including what the sandbox removed": every `deleted` workflow is passed as
    `deleted_target_workflow_ids` (tested).
  - The merge recomputes changes from the sandbox as it stands at merge time,
    not the list stored at creation. Stored `changes` is a snapshot for review.
  - Merging doesn't schedule the sandbox for deletion, unlike SANDBOX-04, so a
    sandbox can be promoted more than once.
  - An already-merged request answers 422 at path `id`. 409 was the other
    option, but none of the existing 409 codes fit.
  - No list route for a sandbox's requests.

## SANDBOX-08 Editor can choose the environment a sandbox's runs use

- Status: done
- Routes:
  - PUT /api/projects/:id/environment
- Status codes: 200 with the sandbox; 403 `forbidden` (viewer, stranger, any
  root project, unknown or malformed id to non-instance-wide callers); 403
  `insufficient_scope`; 409 `scheduled_for_deletion`; 422 `invalid` with
  `required`, `format` at `#/env`, or `unknown_key`.
- Request fields: `env` (required slug, `^[a-z0-9][a-z0-9_-]{0,31}$`).
- Response fields: as `GET /api/projects/:id` (`attributes.env` shows the
  choice).
- Migrations: none.
- Authorisation: new `:choose_environment` action in
  `Lightning.Policies.Sandboxes`: owner/admin/editor on the sandbox, and the
  project must be a sandbox.
- Unsure about:
  - The spec says `env` is set at creation and can't change afterwards. The
    story (v3) says an editor chooses it. I followed the story with its own
    sub-resource route in the style of `/data_retention` and `/mfa_requirement`.
  - "Environment" read as the credential environment (`project.env`, what
    `Lightning.Projects.Environment.fetch/1` resolves). Nothing checks that the
    credentials have that environment; runs then fail with
    `environment_not_configured`, as they would today.
  - A root project is 403, not 422, because the rule refuses it before the id is
    parsed.

## Where I stopped

All eight stories have routes and tests. What isn't done:

- The service account can't create, edit, merge, delete or restore sandboxes
  (403), because `Lightning.Projects.Sandboxes` takes only a `User` actor. The
  spec lists the service account for these routes.
- No `concurrent_edit` stale-write test for the new write routes, which
  `.claude/rules/api-tests.md` asks for. No who-may-reach-it table tests in the
  rules' exact `assert_problem` style either; my tests match on `code` and
  entries.
- Merge: GitHub sync and the editor reset are inherited from existing code and
  not tested through the route.
- The sandbox LiveView still uses its private merge helpers rather than the new
  context functions.
- Restoring a root project through `DELETE /api/projects/:id/scheduled_deletion`
  isn't built.
- `project_mfa_enforcement_test.exs` and `SERVICE_ACCOUNTS.md` weren't updated
  for the new routes.
- I didn't run `mix dialyzer`, `mix sobelow` or the whole suite.

## Test run

- `mix test test/lightning_web/controllers/api/sandboxes`: 55 tests, 0 failures.
- `mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/policies test/lightning/sandboxes_test.exs test/lightning/projects_test.exs test/lightning/projects test/lightning_web/live/sandbox_live`:
  1618 tests, 0 failures.
- `mix credo --strict` on the changed and new files: no issues.
