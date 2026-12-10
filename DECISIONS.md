# Decisions: COLLAB (managing collaborators)

All five stories are served by one controller,
`LightningWeb.API.ProjectMemberController`, and one view,
`LightningWeb.API.ProjectMemberJSON`. The routes follow the spec's "Projects"
page (members and invitations) at the pinned spec commit.

Choices that apply to every story:

- Version. The spec gives these routes under `/api`, not `/api/v3`. The repo's
  rules say `/api` is frozen for new request or response shapes but allow new
  endpoints there. These are new endpoints, their bodies are flat objects like
  the other v2 write routes, and their responses use the same
  `{data, included, links}` resource document that `GET /api/projects/:id`
  already returns on `/api`. So I built them under `/api` at the spec's paths
  and did not add `/api/v3` copies. Options seen: `/api` only (chosen, matches
  the spec), `/api/v3` only (matches the repo rule more strictly but not the
  spec's paths), or both (more work, and a v3 view the spec doesn't describe).
- Resource type name. The spec's example uses `project_members`. The repo's
  rules list `project-memberships` as the type for a membership included in a
  project. I followed the spec (`project_members`) because this is the member's
  own resource, keyed by user id, not the join record. Flagged as a likely point
  of disagreement.
- Token grant: `projects:write` for every route, checked first by
  `AuthorizeAction` (403 `insufficient_scope`). This covers the cross-cutting
  `auth.missing_grant`.
- `role.none` (not a collaborator): 403 `forbidden`, the same body for an
  existing, unknown or malformed project id, through `Target.project/3`.
  Superusers and the service account hear 404 / 400 for an unknown or malformed
  project id, as the spec's "who hears 404" table says.
- `auth.mfa_missing`: a member who hasn't met the project's MFA requirement gets
  403 `forbidden` (Decision's MFA check). The feature map says "sent to set up
  MFA instead", which is a web-app redirect; an API can only refuse.
- `project.scheduled_for_deletion`: the feature map says "the project is not
  found", but the spec's order of checks says 409 `scheduled_for_deletion` to a
  caller who may otherwise act. I followed the spec (409). Strangers still
  get 403.
- Actor. The context functions took `%User{}` only. I widened
  `update_project_with_users/4`, `add_project_users/4` and
  `delete_project_user!/2` to `Lightning.Actor.t()` so the service account can
  act (the audit trail already records either). The invitation email used
  `inviter.first_name`; for the service account it now says "An administrator".

## COLLAB-01 Viewer can see who is in a project and their roles

- Status: done
- Routes:
  - GET /api/projects/:project_id/members
- Status codes: 200 with a page of members. 403 `insufficient_scope` (token
  without `projects:write`); 403 `forbidden` (not a member, unmet MFA, or a
  superuser who isn't a member); 404 `not_found` / 400 `invalid_parameter`
  (unknown / malformed project id, only to superusers and the service account);
  409 `scheduled_for_deletion` (member, project being deleted).
- Request fields: query `page` (default 1), `page_size` (default 10, at most
  100), read with `Filters.page/1`.
- Response fields: `data[]` of
  `{type: "project_members", id (user id), attributes: {email, first_name, last_name, role, failure_alert, digest}, relationships: {}, links: {self}}`;
  `included: []`; `meta: {total_entries, total_pages, page_number, page_size}`;
  `links: {self, first, last, next, prev}`.
- Migrations: none
- Authorisation: `ProjectUsers` `:access_project` (any role, or support access
  on a project that allows it; the service account), via `AuthorizeAction` then
  `Target.project/3`.
- Unsure about:
  - Sort order. Spec says by first name; I add user id as a tie-break so pages
    are stable.
  - Whether to add `meta` to the page. The spec's conventions say only runs,
    work orders and log lines return `meta`; the projects list in this repo
    returns it too, so I returned it. Options: omit (strict reading) or include
    (matches the sibling list). Chose include.
  - A superuser who isn't a member is refused (403), as for
    `GET /api/projects/:id` in the spec. The feature map's `actor.superuser`
    scenario isn't listed for this story, so I kept the spec's rule.

## COLLAB-02 Admin can add an existing user to a project

- Status: done
- Routes:
  - PUT /api/projects/:project_id/members/:user_id
- Status codes: 201 with the member when added. 403 `insufficient_scope`; 403
  `forbidden` (editor, viewer, stranger, unmet MFA, or a superuser who is not an
  owner/admin trying to add); 400 `invalid_parameter` with `path: user_id`
  (malformed user id, to a permitted caller); 404 `not_found` (no such user);
  409 `scheduled_for_deletion`; 422 `invalid` with a `one_owner` entry at
  `#/role` for `role: "owner"`, `not_allowed` for an unknown role, `required`
  for a missing role, `unknown_key` for other keys; 402 `exceeds_limit` when
  `ProjectLimiter.request_new_user/2` refuses.
- Request fields: `role` (required; `admin`, `editor` or `viewer`), `notify`
  (boolean, default `true`, only applied when adding).
- Response fields: one member, same shape as a list entry, in
  `{data, included, links: {self}}`.
- Migrations: none
- Authorisation: `ProjectUsers` `:add_project_user` (owner, admin, service
  account). The plug checks the grant; `Target.project/3` checks the role.
- Unsure about:
  - "Each added user is emailed". The context sends the existing
    `project_addition` email (through Oban) unless `notify: false`. The story
    says each user is emailed with no opt-out; the spec has `notify`. I followed
    the spec, default on.
  - Order of checks when the caller may change roles but not add (a superuser
    who isn't an admin): the user is looked up first (404 if missing), then 403
    if they aren't a member. A stricter reading would refuse before the lookup,
    but which permission applies depends on whether the user is a member.
  - Sandboxes: inherited parent admins can be demoted on a sandbox through this
    route (the spec notes the context doesn't stop it). Not in this story's
    scenarios; left as is.

## COLLAB-03 Admin can invite someone without an account to a project

- Status: done
- Routes:
  - POST /api/projects/:project_id/invitations
- Status codes: 201 with the new member. 403 `insufficient_scope`; 403
  `forbidden` (editor, viewer, stranger, unmet MFA); 409
  `scheduled_for_deletion`; 422 `invalid` with `required`, `format` (email),
  `one_owner` / `not_allowed` (role), `taken` at `#/email` (email already has an
  account, naming nothing about it), `unknown_key`; 402 `exceeds_limit`.
- Request fields: `email`, `first_name`, `last_name`, `role` (all required; role
  `admin`, `editor` or `viewer`).
- Response fields: one member, same shape as a list entry.
- Migrations: none
- Authorisation: `ProjectUsers` `:add_project_user`.
- Unsure about:
  - Email validation. I used a light check (an `@`, no spaces, at most 160
    characters, lower-cased) in a schemaless changeset in the controller, rather
    than the full user registration changeset, so the 422 lists every problem at
    once. Registration itself still validates.
  - No `Location` header on the 201, since the member's URL is the `PUT`/
    `DELETE` route and there is no `GET` for one member. Options: add a
    `GET /members/:user_id` (not in the spec), or point `Location` at a URL that
    only takes PUT/DELETE. Chose neither; the body's `links.self` names it.
  - If the email is registered between the check and the insert,
    `invite_collaborators/3` returns `:user_registration_failed`, which I map to
    the same `taken` 422.

## COLLAB-04 Superuser can change a collaborator's role

- Status: done
- Routes:
  - PUT /api/projects/:project_id/members/:user_id
- Status codes: 200 with the member (also when the role is unchanged, which
  writes nothing). 403 `forbidden` to a project owner or admin (scenario
  `role.owner`: refused), editor, viewer or stranger; 404 / 400 for the user id
  as in COLLAB-02; 422 `invalid` with `one_owner` at `#/role` when the body
  would make someone owner or change the owner's role.
- Request fields: `role` (required; `admin`, `editor` or `viewer`); `notify`
  accepted and ignored.
- Response fields: one member.
- Migrations: none
- Authorisation: new `ProjectUsers` action `:change_project_user_role`, rule
  `Scope.instance_wide?/1` (superuser or service account), whatever role they
  hold in the project. Grant `projects:write`. MFA and scheduled deletion still
  apply through `Decision`.
- Unsure about:
  - The note "might want to change to admin in v3?". I built what the story and
    spec say today (superuser only). Moving it to admins would mean adding
    `:change_project_user_role` to `@admin_actions`.
  - Whether the service account may change roles. The spec opens the route to it
    with `projects:write`, so the rule allows it and the operator test
    classifies the action as allowed.
  - New context function `Projects.change_project_user_role/3` returns a
    changeset with a `one_owner` error on `:role`; the controller checks the
    same thing first so it can report it with the body's other errors.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes:
  - DELETE /api/projects/:project_id/members/:user_id
- Status codes: 204, no body. 409 `concurrent_edit` when another request removed
  the member mid-write. 403 `insufficient_scope`; 403 `forbidden` (editor,
  viewer, stranger, a superuser who isn't an owner/admin, unmet MFA), the same
  for any user id; 400 `invalid_parameter` `path: user_id`; 404 `not_found`
  (user isn't a member, or doesn't exist); 409 `scheduled_for_deletion`; 422
  `invalid` with `one_owner` at `path: user_id` (removing the owner),
  `not_allowed` at `path: user_id` (an admin removing themself, or anyone
  removing an admin or owner of the sandbox's parent from a sandbox; scenario
  `project.sandbox`).
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `ProjectUsers` `:remove_project_user` (owner, admin, service
  account), via `AuthorizeAction` then `Target.in_project/5`.
- Unsure about:
  - Credentials are unlinked by the existing membership multi
    (`revoke_credentials_for_removed`): it deletes the project_credentials rows
    for credentials the removed user owns in this project only. Tested that a
    link to another project is kept.
  - An owner removing themself gets `one_owner`, not `not_allowed`; the owner
    check comes first.
  - A superuser who isn't an owner or admin can't remove members. The story says
    "Admin"; I didn't extend it to superusers.

## Where I stopped

All five stories are built and tested. Not done:

- Stale-write tests for PUT and POST. `.claude/rules/api-tests.md` asks every
  writing route for a `concurrent_edit` test using
  `RaceHelpers.after_first_query/4`. Only DELETE has one: a member removed by
  another request after the lookup answers 409 `concurrent_edit` (new
  `Projects.remove_project_user/2` checks the row still exists). A narrower
  window remains between that check and the write. PUT (add or change role) and
  POST (invite) have no stale-write test or 409 mapping:
  `update_project_with_users/4` raises on a failed step other than the project
  update, so a lost race there could surface as a 500.
- `sentinel_sweep_test.exs` and `project_mfa_enforcement_test.exs` sweep routes
  from the router and passed with the new routes, but I didn't add the new
  routes to any hand-written list in them, if one exists.
- No `/api/v3` copies of the routes (see Version above).
- `mix dialyzer` and `mix sobelow` not run (time). `mix credo --strict` on the
  changed lib files: no issues. Build has no compile warnings.

## Test run

New tests:

```
mix test test/lightning_web/controllers/api/project_members test/lightning/policies/project_user_permissions_test.exs
```

Result: 74 tests, 0 failures (41 new route tests across four files, plus the
policy file with its new role-change test and the operator classification).

Nearby existing tests:

```
mix test test/lightning/policies test/lightning_web/api test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/projects_test.exs test/lightning/projects test/lightning/accounts/user_notifier_test.exs test/lightning_web/controllers/api
```

Result: 1338 tests, 0 failures.
