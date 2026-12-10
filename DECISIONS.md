# Decisions: sandbox API

Base commit `4103af7`. Routes follow `spec/projects.md` in
OpenFn/lightning-api-spec at `cd7628a`, which places every sandbox route under
`/api` (v2), not `/api/v3`. I built them there. They are new endpoints, which
`.claude/rules/api.md` allows in a released version, and they reuse the v2
project view, so no new shapes go into an existing v2 route.

Shared pieces:

- `Lightning.Policies.Sandboxes` gained a `%Scope{}` clause (decided by
  `Decision.project/4`, grant `projects:write`) for `:list_sandboxes`,
  `:provision_sandbox`, `:merge_sandbox` (the target side), `:manage_sandbox`
  (the source side), `:edit_project` and `:schedule_deletion`, plus a `%Scope{}`
  clause for `:cancel_scheduled_deletion` decided by `Decision.instance/4`,
  because the subject is scheduled by definition. The old `%User{}` clauses are
  untouched, so the LiveViews behave as before.
- `LightningWeb.API.SandboxController` and `LightningWeb.API.SandboxJSON` are
  new. `ProjectController` gained `delete` and `cancel_deletion`, and its
  `update` now asks `{:sandboxes, :edit_project}` instead of
  `{:project_users, :edit_project}`.
- Context: `Projects.paginate_sandboxes_for/3`; `Sandboxes.merge_preview/2`,
  `Sandboxes.mergeable_target?/2` and `Sandboxes.merge_and_retire/4` (moved out
  of `SandboxLive.Index`'s private helpers); `Sandboxes.provision/3` now takes
  an `:id` and copies channels.
- `API.md`'s route table and `sentinel_sweep_test.exs` (the restore path's
  parent is the instance) are updated.

## SANDBOX-01 Editor can create a sandbox from a project

- Status: done
- Routes: PUT /api/projects/:project_id/sandboxes/:id
- Status codes: 201 created (with `location`); 200 when a sandbox of this
  project already has the id (unchanged); 400 `invalid_parameter` (path `id`)
  for a non-UUID id, to a permitted caller; 403 `forbidden` for a viewer, a
  non-member, a member who hasn't met MFA, and the service account; 403
  `insufficient_scope` without `projects:write`; 409 `scheduled_for_deletion`
  for a parent being deleted; 409 `id_taken` when another project holds the id;
  422 `invalid` with `taken` at `#/name`, `format` at `#/env` or `#/color`,
  `not_found` at `#/dataclip_ids`, `unknown_key`; 422 `invalid` with a
  `not_allowed` entry at path `project_id` beyond the nesting depth; 402
  `exceeds_limit` from `ProjectLimiter.limit_new_sandbox/1`.
- Request fields: `name` (required), `color`, `env`, `dataclip_ids`, optional
  `id` matching the path.
- Response fields: the project document of `GET /api/projects/:id` (`name`,
  `description`, `env`, `requires_mfa`, `retention_policy`, timestamps,
  `members`).
- Migrations: none
- Authorisation: `{:sandboxes, :provision_sandbox}`: editor, admin or owner of
  the parent, and a person (`%User{}` actor), grant `projects:write`.
- Unsure about:
  - The service account. `Sandboxes.provision/3` makes the actor the sandbox's
    owner, which a service account can't be. Options: refuse it; let it create
    with no owner; take an `owner` email. I refused it (403) and left it for
    later.
  - Channels. The story says channels are copied, but `provision/3` didn't copy
    them. I added it. Channels arrive switched off, like triggers, so a sandbox
    never proxies live traffic until someone turns one on. Destination auth
    points at the sandbox's link to the same credential; client auth shares the
    parent's webhook auth method rows, as triggers already do. Arriving enabled
    was the other option.
  - Collaborators: copied as `provision/3` already does (parent owner becomes
    admin, caller becomes owner).
  - The nesting-depth refusal's location. The spec says 422 without naming
    where; I put a `not_allowed` entry at path `project_id`, since the problem
    is the parent, not the body.
  - A repeat `PUT` with the id of an existing sandbox the caller can't open
    answers 403 (it checks `:access_project` on the sandbox).

## SANDBOX-02 Viewer can list a project's sandboxes

- Status: done
- Routes: GET /api/projects/:project_id/sandboxes
- Status codes: 200; 403 `forbidden` for a non-member or unmet MFA; 403
  `insufficient_scope`; 409 `scheduled_for_deletion` for a parent being deleted;
  400/404 for a bad or unknown project id, to a superuser or the service account
  only.
- Request fields: `page`, `page_size`.
- Response fields: a page of projects in the shape of `GET /api/projects`
  (`data`, `included`, `meta`, `links`).
- Migrations: none
- Authorisation: `{:sandboxes, :list_sandboxes}`: any standing on the parent.
  The list is narrowed with `Projects.visible_project_ids/1`, so a person sees
  only sandboxes they are a member of (plus support-access ones for a support
  user), and the service account all of them.
- Unsure about: direct sandboxes only, and none scheduled for deletion, as the
  spec says; `depth=all` and `include=` are planned scope I didn't build.

## SANDBOX-03 Admin can edit a sandbox's details

- Status: done
- Routes: PUT /api/projects/:id
- Status codes: 200; 403 `forbidden` for an editor, viewer, non-member or unmet
  MFA; 409 `scheduled_for_deletion`; 422 `invalid` (`taken` at `#/name` for a
  sibling's name, `format` for a bad colour).
- Request fields: `name`, `description`, and now `color` (optional; left alone
  when not sent).
- Response fields: as `GET /api/projects/:id`.
- Migrations: none
- Authorisation: `{:sandboxes, :edit_project}`: on a root, owner or admin (same
  as before); on a sandbox, its owner or admin, or the owner or admin of the
  root of its tree.
- Unsure about:
  - Where the route lives. The spec says a sandbox is renamed through
    `PUT /api/projects/:id`, not the sandbox route, so I extended that route
    rather than adding a `PATCH` under `/sandboxes`.
  - Adding `color` to v2's `PUT /api/projects/:id` for every project. It is a
    new optional input, which the rules allow. The v3 route gets it too, since
    the action is shared.
  - `env` stays unchangeable after creation, as the spec says.

## SANDBOX-04 Admin can merge a sandbox into another project in its workspace

- Status: done
- Routes: POST /api/projects/:project_id/sandboxes/:id/merge_previews POST
  /api/projects/:project_id/sandboxes/:id/merges
- Status codes: preview 200, merge 201; 403 `forbidden` when the caller isn't
  the sandbox's owner/admin or its root's; 404 `not_found` for an id that names
  no sandbox of the project, to a member of the project; 400 `invalid_parameter`
  for a non-UUID path id; 422 `invalid` at `#/target_project_id` with
  `not_found` (no editor role there, or no such project), `not_allowed` (the
  sandbox itself, one of its sandboxes, another workspace, or scheduled for
  deletion) or `type`; 422 `not_found` at `#/workflow_ids`,
  `#/deleted_target_workflow_ids`, `#/credential_ids` for ids the merge can't
  take; 402 `exceeds_limit` from the merge's limiter; 409 `concurrent_edit` when
  `Sandboxes.merge/4` answers `:merge_failed`.
- Request fields: `target_project_id` (default: the parent), `workflow_ids`,
  `deleted_target_workflow_ids`, `credential_ids` (credential ids),
  `collection_names` (the collections to create; the rest are skipped).
- Response fields: preview: `target_project_id`, `workflows` (`name`,
  `source_workflow_id`, `target_workflow_id`, `change`, `diverged`),
  `credentials` (`credential_id`, `name`), `collections` (`name`). Merge: the
  target project document plus `meta.sandbox_scheduled_for_deletion` and
  `meta.diverged_workflows` (the warning that the target changed since the
  sandbox was made).
- Migrations: none
- Authorisation: source `{:sandboxes, :manage_sandbox}` (owner/admin of the
  sandbox or of the root, a person); target `{:sandboxes, :merge_sandbox}`
  (editor or above, a person).
- Unsure about:
  - The spec lists `credential_ids` and `deleted_target_workflow_ids` as
    planned; the story asks for choosing credentials and collections, so I built
    them. Credentials are named by credential id in the API and mapped to the
    sandbox's project credential ids for `merge/4`.
  - The warning: given in the preview per workflow and in the merge response's
    `meta`. The merge doesn't refuse a diverged target, as the app doesn't.
  - GitHub sync before and after and the sandbox's scheduled deletion moved from
    the LiveView into `Sandboxes.merge_and_retire/4`. The LiveView still uses
    its own copy; I didn't switch it over, to keep the change small.
  - Editor reset: `Sandboxes.merge/4` already asks `WorkflowReconciler`.
  - `:merge_failed` mapped to 409 `concurrent_edit`. It can also mean the
    provisioner refused the document, which might deserve a 422 or 500.
  - A refused target is a 422 on the body (per the rules, a reference the caller
    can't use is 422, not 403).
  - Service account refused, as for create (the merge needs a `%User{}`).

## SANDBOX-05 Admin can delete a sandbox

- Status: done
- Routes: DELETE /api/projects/:id
- Status codes: 204; 403 `forbidden` for an editor, viewer, non-member, unmet
  MFA, and to a root's admin on the root itself; 409 `scheduled_for_deletion` if
  already scheduled; 400/404 for bad or unknown ids only to a superuser or the
  service account.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `{:sandboxes, :schedule_deletion}`: on a sandbox, its owner or
  admin or the owner or admin of the root (so root admins can delete any sandbox
  in the workspace); on a root, its owner (as `:delete_project`).
- Unsure about:
  - The route also deletes root projects, since the spec gives one route for
    both. A root goes through `Projects.schedule_project_deletion/1`, which
    records no audit event (the spec notes this gap; I left it).
  - Its own sandboxes go too, through `schedule_sandbox_deletion/2`'s cascade.
  - The service account can delete a root but not a sandbox, because the sandbox
    function takes only a `%User{}`.

## SANDBOX-06 Admin can restore a sandbox scheduled for deletion

- Status: done
- Routes: DELETE /api/projects/:id/scheduled_deletion
- Status codes: 200 with the project; 404 `not_found` when it isn't scheduled;
  403 `forbidden` for anyone who couldn't delete it; 402 `exceeds_limit` when
  restoring would pass the plan's sandbox limit.
- Request fields: none
- Response fields: as `GET /api/projects/:id`.
- Migrations: none
- Authorisation: `{:sandboxes, :cancel_scheduled_deletion}` through
  `Decision.instance/4`: for a sandbox, the existing role rule (owner/admin of
  the sandbox or the root, read from rows directly); for a root, a superuser or
  the service account.
- Unsure about: MFA isn't checked for restore, because `Decision.project/4`
  can't be used on a scheduled project. The existing LiveView rule doesn't check
  it either.

## SANDBOX-07 Editor can create a promotion request from a sandbox

- Status: partial
- Routes: POST /api/projects/:project_id/sandboxes/:id/promotions
- Status codes: 201; the same refusals as a merge into the parent.
- Request fields: none (an empty object)
- Response fields: the parent project document, plus `meta.changes` (each
  workflow the sandbox adds, changes or removes, with `name`,
  `source_workflow_id`, `target_workflow_id`, `change`, `diverged`),
  `meta.credentials`, `meta.collections` and
  `meta.sandbox_scheduled_for_deletion`.
- Migrations: none
- Authorisation: as a merge: owner/admin of the sandbox or of the root, and
  editor or above on the parent.
- Unsure about:
  - The spec has no route for this (it is v3.x). I designed one in the spec's
    style. A "request" suggests something stored that someone else approves;
    Lightning has no table for that, and the story's second line says it merges.
    I built it as an immediate promotion: list what changes, then merge all of
    it into the parent, removals included. That is why it is partial: there is
    no stored request, no review step and no list of open requests.
  - "Editor can create" vs. who may merge: I used the merge rule (sandbox
    owner/admin), because promotion schedules the sandbox's deletion, which
    needs that role. A plain editor of the sandbox is refused. A stored request
    would let an editor ask and an admin approve.
  - "As a new version": the parent's workflows get new versions from the
    provisioner, as any merge does.

## SANDBOX-08 Editor can choose the environment a sandbox's runs use

- Status: partial
- Routes: PUT /api/projects/:project_id/sandboxes/:id (the `env` field)
- Status codes: as SANDBOX-01; 422 `format` at `#/env` for a name that isn't a
  short slug.
- Request fields: `env`
- Response fields: `env` on the project document (what credentials resolve in).
- Migrations: none
- Authorisation: as SANDBOX-01 (editor on the parent).
- Unsure about: the spec says `env` is set when the sandbox is created and can't
  change afterwards, so the choice is made only at creation. If the story means
  changing it later, that needs a rule on which credential environments exist,
  which I didn't build. Hence partial.

## Where I stopped

- SANDBOX-07 is an immediate promotion, not a stored request with review.
- SANDBOX-08 sets the environment only at creation.
- The service account can't create, merge, promote or delete sandboxes, because
  the context functions take a `%User{}`.
- No test of the GitHub sync around a merge, and no stale-write test
  (`RaceHelpers.after_first_query/4`) for the new write routes.
- `SandboxLive.Index` still has its own copy of the preview and post-merge
  steps; it could call `Sandboxes.merge_preview/2` and `merge_and_retire/4`.
- Route tests check the key fields of success bodies rather than comparing every
  field with `==`.
- `API.md` rows added; `SERVICE_ACCOUNTS.md` untouched.

## Test run

New tests (33, all passing):

    mix test test/lightning_web/controllers/api/sandboxes
    # creating_test.exs 12, managing_test.exs 12, merging_test.exs 9

Final focused run, new tests plus the guards and project routes they touch:

    mix test test/lightning_web/controllers/api/sandboxes \
      test/lightning_web/api/sentinel_sweep_test.exs \
      test/lightning_web/api/api_doc_routes_test.exs \
      test/lightning_web/api/route_grants_test.exs \
      test/lightning_web/controllers/api/projects
    # 71 tests, 0 failures

Wider run of the existing tests near the change (including the new ones):

    mix test test/lightning/projects test/lightning/policies \
      test/lightning_web/live/sandbox_live test/lightning_web/api \
      test/lightning_web/controllers/api test/lightning/projects_test.exs
    # 1466 tests, 0 failures

`MIX_ENV=test mix compile --warnings-as-errors` is clean, and
`mix credo --strict` on the changed lib files reports nothing.
