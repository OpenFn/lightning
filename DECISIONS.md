# Decisions: sandbox API (area SANDBOX)

Built on `4103af7`, against `OpenFn/lightning-api-spec@cd7628a`
(`spec/projects.md`, `spec/conventions.md`, `spec/errors.md`,
`notes/register.md`).

All routes sit in the v2 `/api` scope, under `person_or_service_account_api`, in
one controller, `LightningWeb.API.SandboxController`. The spec names `/api`
paths, and `.claude/rules/api.md` allows new endpoints in a released version.
The response shape is the existing v2 project document
(`LightningWeb.API.ProjectJSON`), so nothing new needed `/api/v3`.

Permission for every route goes through a new `%Scope{}` clause in
`Lightning.Policies.Sandboxes`, decided by `Lightning.Policies.Decision` (grant
`projects:write`, then standing, MFA, rule, scheduled deletion). The old
`%User{}` clauses are untouched, so the LiveView keeps its answers.

Cross-cutting scenarios, for every route below:

- `role.none`: 403 `forbidden`, the same for an existing, unknown or malformed
  project id (tested on list and create).
- `auth.mfa_missing`: 403 `forbidden` (tested on list, create, delete).
- `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` to a caller who
  could otherwise act (tested on create and delete). The spec's error order says
  409, while the story map says "the project is not found"; I followed the spec.
- `auth.missing_grant`: `AuthorizeAction` refuses a token without
  `projects:write` with 403 `insufficient_scope` before any lookup. Covered by
  the existing sweeps in `test/lightning_web/api/`, not by a test of my own.

## SANDBOX-01 Editor can create a sandbox from a project

- Status: done
- Routes: PUT /api/projects/:project_id/sandboxes/:id
- Status codes: 201 created (with `location`); 200 when this parent already has
  a sandbox with the id (unchanged); 403 `forbidden` (viewer, non-member, unmet
  MFA, unknown or malformed parent id to a non-superuser); 409
  `scheduled_for_deletion` (parent scheduled); 400 `invalid_parameter` (sandbox
  id not a UUID, to a permitted caller); 409 `id_taken` (id held by another
  project); 422 `invalid` (`required` at `#/name`, `format` at `#/color`,
  `taken` at `#/name` for a sibling's name, `unknown_key`, and `not_allowed` at
  path `project_id` beyond the nesting depth); 402 `exceeds_limit` (plan's
  sandbox limit, via `ProjectLimiter.limit_new_sandbox/1`).
- Request fields: `name` (required), `color` (`#rrggbb`), `env`, `dataclip_ids`
  (array of UUIDs), optional `id` matching the path.
- Response fields: the project document: `id`, `type`, `links`, `attributes`
  (`name`, `description`, `env`, `requires_mfa`, `retention_policy`,
  `inserted_at`, `updated_at`, `members` of `{email, role}`).
- Migrations: none.
- Authorisation: `Sandboxes` policy `:provision_sandbox` on the parent, via
  `Target.project/3`: editor, admin or owner, people only.
- Unsure about:
  - Service account. The spec allows it with `projects:write`, but
    `Sandboxes.provision/3` records a `%User{}` actor. Options: widen the
    context to `Lightning.Actor`, or refuse. I refused in the rule (403) to keep
    the change small; it is the first thing to fix next.
  - Channels. `provision/3` didn't copy them, but the story says it should. I
    copy each channel's name, destination and enabled switch. Its auth methods
    point at the parent's webhook auth methods and project credentials, so I
    left them out. Copying them with remapped ids is the fuller answer.
  - Client id. `provision/3` let Lightning pick the id; I pass the path id
    through so `PUT` is idempotent, as the spec wants.
  - Nesting depth: the spec says 422 `invalid` but names no entry. A body can't
    fix it, so I put the entry at `path: project_id` with `not_allowed`.
  - A repeat `PUT` with a different body answers 200 with the sandbox unchanged,
    as the spec says, not a rename.

## SANDBOX-02 Viewer can list a project's sandboxes

- Status: done
- Routes: GET /api/projects/:project_id/sandboxes
- Status codes: 200; 403 `forbidden` (non-member, unmet MFA, unknown or
  malformed id to a non-superuser); 404/400 to a superuser or the service
  account for an unknown/malformed id; 409 `scheduled_for_deletion`.
- Request fields: query `page`, `page_size`.
- Response fields: `data` (project resource objects, no `members`),
  `included: []`, `meta` (`total_entries`, `total_pages`, `page_number`,
  `page_size`), `links` (`self`, `first`, `last`, `next`, `prev`).
- Migrations: none.
- Authorisation: `ProjectUsers` `:access_project` on the parent (any member).
  The list itself is `Projects.paginate_sandboxes_for/3`, which keeps only
  sandboxes in `visible_project_ids/1`: a person's memberships, every project
  for the service account.
- Unsure about: direct sandboxes only, as the spec says; `depth=all`,
  `include=scheduled` and `include=permissions` are planned scope, not built.

## SANDBOX-03 Admin can edit a sandbox's details

- Status: done
- Routes: PATCH /api/projects/:project_id/sandboxes/:id
- Status codes: 200; 403 `forbidden` (sandbox editor or viewer, non-member,
  service account); 404 `not_found` (no such sandbox under the parent, to a
  member of the parent); 400 `invalid_parameter` (malformed id, to a member of
  the parent); 422 `invalid` (`format` at `#/color`, `taken` at `#/name`,
  `unknown_key`).
- Request fields: `name`, `color`.
- Response fields: the project document, as above.
- Migrations: none.
- Authorisation: `Sandboxes` `:update_sandbox` on the sandbox itself: its owner
  or admin, or an owner or admin of the workspace root.
- Unsure about:
  - Route. The spec points renames at `PUT /api/projects/:id`, which takes only
    name and description, needs `:edit_project` on the sandbox, and lists colour
    and the root-admin cascade as planned. Changing that v2 route's permission
    felt riskier than a new one, so I designed `PATCH .../sandboxes/:id` (the
    spec's style for a partial change) over `Sandboxes.update_sandbox/3`.
    `PUT /api/projects/:id` still works for a sandbox's own owner or admin.
  - A sandbox admin needn't be a member of the parent, so permission is judged
    on the sandbox. A missing sandbox is 404 only to a caller who may open the
    parent, 403 to everyone else.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done (GitHub sync and editor reset not tested)
- Routes: POST /api/projects/:project_id/sandboxes/:id/merge_previews; POST
  /api/projects/:project_id/sandboxes/:id/merges
- Status codes: preview 200, merge 201; 403 `forbidden` (not owner or admin of
  the sandbox, or of the root); 404/400 for a missing or malformed sandbox to a
  member of the parent; 400 `malformed` (body not an object); 422 `invalid` with
  an entry at `#/target_project_id`: `not_found` (no project you can see),
  `no_access` (below editor on the target), `not_allowed` (the sandbox itself,
  one of its sandboxes, outside its workspace, or scheduled); `unknown_key`,
  `type`; 402 `exceeds_limit` (limiter); 409 `concurrent_edit` when `merge/4`
  answers `:merge_failed`.
- Request fields: `target_project_id` (defaults to the parent), `workflow_ids`,
  `deleted_target_workflow_ids`, `credential_ids` (credential ids, mapped to the
  sandbox's project-credential rows), `collection_names` (which new collections
  to create; default all).
- Response fields: preview: `data.target_project_id`, `data.workflows[]`
  (`name`, `source_workflow_id`, `target_workflow_id`, `change` new / changed /
  unchanged / deleted, `diverged`), `data.credentials[]` (`credential_id`,
  `name`), `data.collections[]` (names). Merge: the target project document, and
  header `x-sandbox-scheduled-for-deletion: true|false`.
- Migrations: none.
- Authorisation: `:delete_sandbox` on the source (owner or admin of the sandbox
  or root), then `:merge_sandbox` on the target (editor or above). People only.
- Unsure about:
  - The "warns when the target changed" requirement is the preview's `diverged`
    flag. The merge itself doesn't refuse a diverged target; the app doesn't
    either.
  - Where to say whether scheduling the deletion worked. The spec lists it as
    planned with no shape. A body field would change the v2 project document, so
    I used a response header. A v3 merge resource would be cleaner.
  - GitHub sync before and after, and scheduling deletion, moved from the
    LiveView into `Sandboxes.merge_and_retire/4`; the LiveView still has its own
    copy (not refactored to call it). Editor reset is `merge/4`'s own
    `WorkflowReconciler` call. Neither GitHub sync nor the editor reset has an
    API test.
  - `:merge_failed` mapped to 409 `concurrent_edit`. It may also cover other
    failures; a 500 might be more honest.
  - The merge has no stale-write test, which `.claude/rules/api-tests.md` asks
    for.

## SANDBOX-05 Admin can delete a sandbox

- Status: done
- Routes: DELETE /api/projects/:id
- Status codes: 204; 403 `forbidden` (sandbox editor or viewer, non-member,
  unmet MFA); 404/400 to a superuser or service account for an unknown or
  malformed id; 409 `scheduled_for_deletion` (already scheduled).
- Request fields: none.
- Response fields: none.
- Migrations: none.
- Authorisation: `Sandboxes` `:delete`. On a sandbox: its owner or admin, or an
  owner or admin of the root (tested on a grandchild). On a root project: owner,
  or the service account. Its own sandboxes are scheduled too
  (`schedule_sandbox_deletion/2` takes the subtree).
- Unsure about: the same route deletes root projects (owners), because the spec
  gives one route for both; `schedule_project_deletion/1` takes no actor so that
  path records no audit event. A superuser deleting any project is planned scope
  and not built.

## SANDBOX-06 Admin can restore a sandbox scheduled for deletion

- Status: done
- Routes: DELETE /api/projects/:id/scheduled_deletion
- Status codes: 200 with the project; 404 `not_found` when not scheduled; 403
  `forbidden` (viewer, editor, non-member).
- Request fields: none.
- Response fields: the project document.
- Migrations: none.
- Authorisation: `Sandboxes` `:restore`: on a sandbox, the same people who may
  delete it; on a root, a superuser or the service account. `Decision`'s
  scheduled-deletion refusal is turned into a pass for this one action.
- Unsure about: restoring a sandbox whose parent is still scheduled is allowed
  by the context function; I didn't add a refusal. Restoring a root project
  (superuser or service account) is built but not tested.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: done (designed, not in the spec)
- Routes: POST /api/projects/:project_id/sandboxes/:id/promotion_requests
- Status codes: 201; 403 `forbidden` (below editor on the sandbox, or below
  editor on the parent); 404/400 for a missing or malformed sandbox to a member
  of the parent; 422 `invalid` with an `unchanged` entry at path `id` when the
  sandbox changes nothing, or `unknown_key` for any body key; 402
  `exceeds_limit`; 409 `concurrent_edit` on `:merge_failed`.
- Request fields: none (an empty object or no body).
- Response fields: `data.type` `promotion-requests`,
  `data.attributes.source_project_id`, `target_project_id`, `changes[]` (the
  preview's rows other than `unchanged`).
- Migrations: none.
- Authorisation: `Sandboxes` `:promote_sandbox` (new: editor or above on the
  sandbox, people only), then `:merge_sandbox` on the parent.
- Unsure about:
  - What a "request" is. Options: a stored request someone else approves (new
    table, new review flow), or an action that promotes at once. The
    requirements say it merges into the parent as a new version, so I built the
    second: no table, the merge records a `:promote` workflow release. If a
    review step is meant, this is the largest gap in the area.
  - Removals: workflows in the parent, made before the sandbox, that the sandbox
    no longer has are deleted in the parent (`deleted_target_workflow_ids`).
    Collections and credentials are not part of a promotion.
  - The sandbox stays live, unlike a merge.
  - Promotion targets only the parent; the story says "against its parent".

## SANDBOX-08 Editor can choose the environment a sandbox's runs use

- Status: done (designed, against the spec)
- Routes: PUT /api/projects/:id/environment (and `env` on create)
- Status codes: 200; 403 `forbidden` (viewer, non-member, any root project); 422
  `invalid` (`required` or `format` at `#/env`, `unknown_key`).
- Request fields: `env`, a short slug such as `staging`.
- Response fields: the project document (`env` in its attributes).
- Migrations: none.
- Authorisation: `Sandboxes` `:choose_environment` (new: editor or above on the
  sandbox, people only; refused on a root).
- Unsure about:
  - The spec says `env` is set when a sandbox is created and can't be changed
    afterwards. But `Projects.Environment` fails closed for a sandbox with no
    `env`, so a sandbox created without one can't resolve credentials, and the
    story gives the choice to editors, while editing details is admin-only. I
    followed the story: a separate settings route in the style of
    `PUT /api/projects/:id/data_retention`. If the spec is right, the route
    should go and `env` on create is the whole story.
  - Nothing checks the name against the environments credentials define.

## Where I stopped

All eight stories have routes and passing tests. What's unfinished:

- The service account is refused every sandbox write (create, edit, merge,
  promote, environment, sandbox delete and restore), against the spec, because
  the context functions record a `%User{}` actor.
- No stale-write (`concurrent_edit`) tests for the new write routes.
- No tests for GitHub sync around a merge or promotion, or for the editor reset
  of open workflows.
- `Sandboxes` policy only gained a `%Scope{}` clause; its `%User{}` clauses were
  not folded into the Scope rules as `.claude/rules/policies.md` describes, and
  no policy-level unit tests were added.
- The LiveView still holds its own merge flow rather than calling
  `Sandboxes.merge_and_retire/4`.
- No `/api/v3` versions of these routes, and the new response fields (`color`,
  `parent_id`, `scheduled_deletion`) aren't in the project document.

## Test run

New tests:

    mix test test/lightning_web/controllers/api/sandboxes/

32 tests, 0 failures.

New and nearby existing tests:

    mix test test/lightning/policies/ test/lightning/projects/ \
      test/lightning/projects_test.exs test/lightning/sandboxes_test.exs \
      test/lightning_web/live/sandbox_live \
      test/lightning_web/controllers/api/ test/lightning_web/api/ \
      test/lightning_web/controllers/project_mfa_enforcement_test.exs

1607 tests, 0 failures.
