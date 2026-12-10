# DECISIONS: area COLLAB (managing collaborators)

Built from base commit `4103af7`, against the API spec at `cd7628a`
(`spec/projects.md`: "List a project's members", "Add a member or change their
role", "Invite someone new to a project", "Remove a member"). Every route below
is one the spec already gives; none was designed from scratch.

Code: `LightningWeb.API.ProjectMemberController` and `ProjectMemberJSON`, new
context functions in `Lightning.Projects` (`paginate_project_users/2`,
`fetch_project_member/2`, `change_project_user_role/3`, `check_removable/2`,
`remove_project_user/2`), a new policy action `:change_project_user_role` in
`Lightning.Policies.ProjectUsers`. Tests are in
`test/lightning_web/controllers/api/project_members/`.

Decisions that apply to every story:

- **Version.** The spec names the routes under `/api` (Private status, no
  `/api/v3`). The repo's `.claude/rules/api.md` says `/api` is v2 and frozen for
  _new shapes_, but also that _new endpoints_ are allowed in a released version.
  I read these as new endpoints and routed them under `/api` exactly as the spec
  gives them, with v2-style flat bodies (`Request.check/3`). I did not add
  `/api/v3` copies. Options seen: `/api` only (chosen, matches spec); `/api/v3`
  only (matches the repo rule's spirit, contradicts spec paths); both (more
  work, and needs a `V3.ProjectMemberJSON`).
- **Resource type name.** The spec says `"type": "project_members"`; the repo
  rule's list of type names has `project-memberships` (used for includes on v3
  projects). I followed the spec, since these are the spec's own routes.
- **Cross-cutting scenarios**, the same for all five stories:
  - `role.none`: 403 `forbidden` (the spec's "not found" for a stranger is the
    403 that hides whether a project exists; only a superuser or the service
    account hears 404 for an unknown project id).
  - `auth.mfa_missing`: 403 `forbidden` (the API's form of "sent to set up
    MFA"), via `Decision.project/4`.
  - `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` to a caller
    with permission, 403 to a stranger, as `spec/errors.md` orders the checks.
    The feature map says "not found"; the spec says 409. I followed the spec.
  - `auth.missing_grant`: 403 `insufficient_scope` for a token without
    `projects:write`, via `AuthorizeAction`.
- **Pre-existing context functions took `%User{}` actors only.** I widened
  `update_project_with_users/4`, `add_project_users/4` and
  `delete_project_user!/2` to `Lightning.Actor.t()` so the service account
  (which the spec allows) can act; the audit code already handled it.

## COLLAB-01 Viewer can see who is in a project and their roles

- Status: done
- Routes: GET /api/projects/:project_id/members
- Status codes: 200; 403 `forbidden` (not a member, unmet MFA, superuser who
  isn't a member, stranger whatever the id); 403 `insufficient_scope`; 404
  `not_found` and 400 `invalid_parameter` for an unknown or malformed project
  id, only to a superuser or the service account; 409 `scheduled_for_deletion`
  to a member.
- Request fields: query `page` (default 1), `page_size` (default 10, max 100).
- Response fields: `data[]` of
  `{type: "project_members", id: <user id>, attributes: {email, first_name, last_name, role, failure_alert, digest}, relationships: {}, links: {self}}`;
  `included: []`; `links: {self, first, last, next, prev}`.
- Migrations: none
- Authorisation: `ProjectUsers :access_project` (any role, or support access),
  grant `projects:write`, through `AuthorizeAction` then `Target.project/3`.
- Unsure about:
  - Paging `meta`. The spec's example shows only `links` and the conventions say
    `meta` is for runs, work orders and log lines, so I left `meta` out.
  - Sort order. Spec says "sorted by first name"; I added last name and id as
    tie-breakers so pages are stable.
  - A superuser who isn't a member: refused 403, as `GET /api/projects/:id`
    refuses them. They can change roles (COLLAB-04) but can't list members.
    That's an odd pairing; I kept the existing read rule rather than widen it.

## COLLAB-02 Admin can add an existing user to a project

- Status: done
- Routes: PUT /api/projects/:project_id/members/:user_id
- Status codes: 201 (added); 403 `forbidden` (editor, viewer, stranger, unmet
  MFA, and a superuser who isn't an owner/admin when the user isn't a member
  yet); 403 `insufficient_scope`; 400 `invalid_parameter` (path `user_id` not a
  UUID); 404 `not_found` (no such user); 409 `scheduled_for_deletion`; 422
  `invalid` with `one_owner` at `#/role` for `role: owner`, `required` /
  `not_allowed` at `#/role`, `unknown_key` for other keys; 402 `exceeds_limit`
  when the plan has no seat (`ProjectLimiter.request_new_user/2`).
- Request fields: `role` (required: `admin`, `editor`, `viewer`), `notify`
  (boolean, default `true`, only used when adding).
- Response fields: `data` (one member, as in COLLAB-01), `included: []`.
- Migrations: none
- Authorisation: `ProjectUsers :add_project_user` (owner, admin, or the service
  account), grant `projects:write`.
- Unsure about:
  - "Each added user is emailed": done through the existing `project_addition`
    Oban job, sent unless `notify: false`. The story says _each_ added user is
    emailed; the spec gives a `notify` opt-out. I kept the spec's opt-out,
    defaulting to emailing.
  - An unknown role value (e.g. `boss`) is a 422 `not_allowed` entry (the repo's
    mapping for an inclusion error).
  - Two requests adding the same user at once: the second would fail on the
    unique membership and surface as a 422 rather than being rerun as a role
    change. Not handled or tested.

## COLLAB-03 Admin can invite someone without an account to a project

- Status: done
- Routes: POST /api/projects/:project_id/invitations
- Status codes: 201; 403 `forbidden` (editor, viewer, stranger, superuser who
  isn't an admin, unmet MFA); 403 `insufficient_scope`; 409
  `scheduled_for_deletion`; 422 `invalid` (`taken` at `#/email` when the email
  has an account, naming nothing about it; `required`, `format`, `one_owner`,
  `not_allowed`, `unknown_key`); 402 `exceeds_limit`.
- Request fields: `email`, `first_name`, `last_name`, `role` (all required; role
  `admin`, `editor` or `viewer`).
- Response fields: the new member, as in COLLAB-02.
- Migrations: none
- Authorisation: `ProjectUsers :add_project_user`, grant `projects:write`.
- Unsure about:
  - The existing `invite_collaborators/3` builds the email from
    `inviter.first_name`. The service account has no name, so I changed
    `UserNotifier.deliver_project_invitation_email/5` to say "An administrator"
    for an inviter without a first name. Options: refuse the service account
    (contradicts spec), or this fallback (chosen).
  - The email format check is a simple "has an @ and no spaces"; I didn't reuse
    the registration changeset's checks, since `invite_collaborators` runs those
    on insert and a failure there is reported as a `taken` entry (the race where
    someone registers the email between check and insert).
  - No `location` header on the 201; the spec doesn't ask for one.

## COLLAB-04 Superuser can change a collaborator's role

- Status: done
- Routes: PUT /api/projects/:project_id/members/:user_id (same route as
  COLLAB-02)
- Status codes: 200 (changed, or unchanged when the same role is sent again,
  with no second audit event); 403 `forbidden` (a project owner or admin, the
  `role.owner` scenario, and any other non-superuser); 403 `insufficient_scope`;
  404 / 400 for the project id (superuser and service account only), 404 for an
  unknown user; 409 `scheduled_for_deletion`; 409 `concurrent_edit` when the
  membership is removed mid-write; 422 `invalid` with `one_owner` at `#/role`
  when changing the owner's role or making anyone owner.
- Request fields: `role` (`admin`, `editor`, `viewer`); `notify` is accepted and
  ignored.
- Response fields: the member, as in COLLAB-02.
- Migrations: none
- Authorisation: new policy action `ProjectUsers :change_project_user_role`,
  rule `Scope.instance_wide?/1` (superuser or the service account), grant
  `projects:write`. No project role grants it. The operator recurrence test in
  `project_user_permissions_test.exs` now lists it as allowed for the service
  account, and a new test pins that owner/admin/editor/viewer are refused and a
  non-member superuser is allowed.
- Unsure about:
  - One route doing two things with two different rules. Permission is decided
    before the user id is read: a caller who holds neither rule gets 403
    whatever the id. A caller who holds only one learns which applies after the
    lookup and gets 403 if it's the other (e.g. an admin PUTting an existing
    member). When both rules refuse, the more informative refusal wins, so a
    superuser still hears 409 for a scheduled project.
  - The story's note ("might want to change to admin in v3?"): I kept
    superuser-only, as the spec and today's app do.
  - "A project always keeps exactly one owner": enforced by refusing any change
    that touches ownership (422 `one_owner`). There is no ownership transfer
    route.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes: DELETE /api/projects/:project_id/members/:user_id
- Status codes: 204; 403 `forbidden` (editor, viewer, stranger, superuser who
  isn't an admin, unmet MFA, whatever the user id); 403 `insufficient_scope`;
  400 `invalid_parameter` (malformed `user_id`, to a permitted caller); 404
  `not_found` (user isn't a member); 409 `scheduled_for_deletion`; 409
  `concurrent_edit` (removed by another request mid-write); 422 `invalid` with a
  `one_owner` entry at `path: user_id` for the owner, and a `not_allowed` entry
  at `path: user_id` for an admin removing themself or for an admin/owner of a
  sandbox's parent project.
- Request fields: none
- Response fields: none (204)
- Migrations: none
- Authorisation: `ProjectUsers :remove_project_user` (owner, admin, service
  account), grant `projects:write`; then `Projects.check_removable/2`.
- Unsure about:
  - "Credentials are unlinked": the existing membership multi revokes the
    `project_credentials` rows for credentials the removed user owns in this
    project. The credential itself and its links to other projects stay. The
    test pins both.
  - "Nor can admins remove themselves": I applied it to any _user_ removing
    themself (only owners and admins can remove at all, and the owner can't be
    removed), so in practice it is admins.
  - The sandbox scenario says admins and owners of the parent; the existing
    `Sandboxes.parent_admin?/2` covers every ancestor, not only the direct
    parent. I reused it.
  - Removal is through a new non-raising `Projects.remove_project_user/2` rather
    than `delete_project_user!/2`, which raises on the owner and on parent
    admins.

## Where I stopped

All five stories are done, with route tests for success, refusals, who may reach
each route, and stale writes for the role change and the removal. Not done:

- No `/api/v3` versions of these routes (see "Version" above).
- No stale-write test for adding (PUT that creates) or for invitations; the
  concurrent-add race isn't handled (see COLLAB-02).
- `project_mfa_enforcement_test.exs` now names the members `GET`; it sweeps only
  `GET`s, so the write routes' unmet-MFA rows live in each route's own "who may"
  table. `sentinel_sweep_test.exs` walks the router and passed without edits.
- Notification preferences route (`PUT .../members/:user_id/notifications`) is
  in the spec but not in these stories, so not built.

## Test run

New tests only (members routes, plus the policy file that gained a test):

```
mix test test/lightning_web/controllers/api/project_members/ \
  test/lightning/policies/project_user_permissions_test.exs
```

80 tests, 0 failures.

New tests together with the existing suites near the change (the members API,
`Lightning.Projects`, every policy test, accounts and the user notifier, all API
module and controller tests, the project LiveView):

```
mix test test/lightning_web/controllers/api/project_members \
  test/lightning/projects_test.exs test/lightning/policies \
  test/lightning/accounts test/lightning_web/api \
  test/lightning_web/controllers/api \
  test/lightning_web/live/project_live_test.exs \
  test/lightning/accounts/user_notifier_test.exs
```

1366 tests, 0 failures. Then
`mix test test/lightning_web/controllers/project_mfa_enforcement_test.exs` after
adding the members route to it: 13 tests, 0 failures.

One existing test had to change, and it was meant to: the operator recurrence
test in `project_user_permissions_test.exs` fails on purpose until each new
policy action is classified, so `change_project_user_role` was added to its
"allowed for the service account" list. No test was skipped or weakened.
`MIX_ENV=test mix compile --warnings-as-errors` is clean, and
`mix credo --strict` finds nothing in the new files.
