# Decisions: area COLLAB (managing collaborators)

All five stories are served by one controller,
`LightningWeb.API.ProjectMemberController`, and one view,
`LightningWeb.API.ProjectMemberJSON`, over new context functions in
`Lightning.Projects` (`paginate_project_members/2`, `get_project_member/2`,
`add_project_member/5`, `change_project_member_role/3`,
`invite_project_member/3`, `remove_project_member/2`). Tests are in
`test/lightning_web/controllers/api/project_members/`.

Decisions that apply to every story:

- **Version.** The spec names these routes under `/api`, not `/api/v3`. The
  repo's rules freeze v2 for _changed_ shapes but allow _new endpoints_ there.
  The spec's request bodies are flat objects (v2's style) and the responses are
  the same `{data, included, links}` document the v2 project view already
  answers, so I built them at `/api/...` exactly as the spec names them and did
  not add `/api/v3` twins. Adding v3 twins later means a `V3.ProjectMemberJSON`
  and reading the bodies with `Request.document/3`.
- **Token grant.** Every route needs `projects:write` (the `ProjectUsers`
  policy's grant). A person's token holds every grant.
- **Cross-cutting scenarios.** `role.none` answers 403 `forbidden` (the spec's
  errors page says a non-member hears 403, not 404; "the project is not found"
  in the story map reads as "told nothing", which 403 is). `auth.mfa_missing` is
  403 `forbidden`, as the spec says. `project.scheduled_for_deletion` is 409
  `scheduled_for_deletion` to a caller who may see it, per the spec's order of
  checks, not 404. `auth.missing_grant` is 403 `insufficient_scope` naming
  `projects:write`. Each is tested in `who_may_reach_it_test.exs`.
- **Actor.** The service account can now be the actor of membership writes:
  `Projects.update_project_with_users/4` and `add_project_users/4` no longer
  pattern-match `%User{}` (audit already records either kind of actor).

## COLLAB-01 Viewer can see who is in a project and their roles

- Status: done
- Routes: GET /api/projects/:project_id/members
- Status codes: 200; 403 `forbidden` (not a collaborator, including a superuser
  who isn't one; unmet MFA; any id to such a caller); 403 `insufficient_scope`
  (token without `projects:write`); 404 `not_found` and 400 `invalid_parameter`
  (unknown or malformed project id, superusers and the service account only);
  409 `scheduled_for_deletion`.
- Request fields: query `page`, `page_size` (conventions' paging).
- Response fields: `data[]` of
  `{type: "project_members", id (user id), attributes: {email, first_name, last_name, role, failure_alert, digest}, relationships: {}, links.self}`,
  `included: []`, `links` (self, first, last, next, prev).
- Migrations: none
- Authorisation: `AuthorizeAction {:project_users, :access_project}` for the
  grant, then `Target.project/3` with the same rule (any standing: viewer and
  up, the service account, a support user on a project that allows it).
- Unsure about:
  - Whether to include `meta` (totals). Conventions say only runs, work orders
    and log lines carry it, so I left it out.
  - Sort tie-break: the spec says "sorted by first name"; I added last name and
    user id as tie-breakers so pages are stable.
  - `links.self` on each member points to `/api/projects/:pid/members/:uid`,
    which has PUT and DELETE but no GET. The spec shows that link, so I kept it.

## COLLAB-02 Admin can add an existing user to a project

- Status: done
- Routes: PUT /api/projects/:project_id/members/:user_id
- Status codes: 201 added; 200 when the user is already a member with that role
  (nothing written); 403 `forbidden` (caller isn't owner/admin, or a superuser
  who isn't owner/admin trying to add); 404 `not_found` (no such user, to a
  permitted caller); 400 `invalid_parameter` (malformed user id, to a permitted
  caller); 422 `invalid` with `one_owner` at `#/role` for `"owner"`,
  `not_allowed` at `#/role` for any other unknown role, `required` at `#/role`,
  `unknown_key` for other keys; 402 `exceeds_limit` when the plan has no seat
  (`ProjectLimiter.request_new_user/2`).
- Request fields: `role` (required: admin, editor, viewer), `notify` (boolean,
  default true, only applied on add).
- Response fields: the member, `{data: <member>, included: [], links.self}`.
- Migrations: none
- Authorisation: grant via
  `AuthorizeAction {:project_users, :add_project_user}`; then the caller must
  hold either `:add_project_user` (owner, admin, service account) or the new
  `:change_project_user_role` (superuser, service account) on the project to get
  past 403; adding itself then requires `:add_project_user`.
- Unsure about:
  - "Each added user is emailed": done through the existing `project_addition`
    email job when `notify` is true (default). The spec lets the caller turn it
    off with `notify: false`; I followed the spec.
  - An unknown role's entry code is `not_allowed`, because that is what the
    shared `Errors` mapping gives `validate_inclusion`. I didn't invent a new
    code.

## COLLAB-03 Admin can invite someone without an account to a project

- Status: done
- Routes: POST /api/projects/:project_id/invitations
- Status codes: 201; 403 `forbidden` (not owner/admin); 403
  `insufficient_scope`; 409 `scheduled_for_deletion`; 422 `invalid` with `taken`
  at `#/email` (says nothing about the account), `format`, `required`,
  `one_owner` at `#/role`, `not_allowed` at `#/role`, `unknown_key`; 402
  `exceeds_limit`.
- Request fields: `email`, `first_name`, `last_name`, `role` (all required; role
  admin, editor or viewer).
- Response fields: the new member, same shape as COLLAB-02.
- Migrations: none
- Authorisation: `{:project_users, :add_project_user}` (owner, admin, service
  account), grant then `Target.project/3`.
- Unsure about:
  - The spec allows the service account to invite, but the invitation email
    printed `inviter.first_name`, which the service account doesn't have. I
    changed the email to say "An administrator has invited you" when the inviter
    isn't a person.
  - Email validation: I used the same light rule as user registration's message
    ("must have the @ sign and no spaces", max 160) rather than calling the user
    changeset, so every body error lands in one 422 before any write. A race
    where someone registers the email between the check and the write also
    answers the `taken` entry.
  - No `location` header: there is no GET for a single member.

## COLLAB-04 Superuser can change a collaborator's role

- Status: done
- Routes: PUT /api/projects/:project_id/members/:user_id (same route as
  COLLAB-02)
- Status codes: 200; 403 `forbidden` to the project's owner and admins (and
  anyone else not a superuser or the service account) when the role differs; 422
  `invalid` with `one_owner` at `#/role` when changing the owner's role or
  making someone owner (scenario `role.owner: Refused`); 409 `concurrent_edit`
  when the membership is removed mid-write; plus the COLLAB-02 refusals.
- Request fields: `role` (required); `notify` accepted and ignored.
- Response fields: the member, as COLLAB-02.
- Migrations: none
- Authorisation: new policy action `:change_project_user_role` in
  `Lightning.Policies.ProjectUsers`, rule `Scope.instance_wide?/1` (superuser or
  the service account), grant `projects:write`. Added to the operator
  classification test as allowed.
- Unsure about:
  - The story's scenario `role.owner: Refused` could mean "an owner actor is
    refused" or "the owner role is refused". I read both into it: the project
    owner as caller gets 403, and the owner's role can't be changed (422
    `one_owner`), which also enforces "a project always keeps exactly one
    owner". Ownership transfer is out of scope, as the spec says.
  - The note "might want to change to admin in v3?": not acted on; the rule
    lives in one policy clause, so moving it to admins is a one-line change.
  - Sending a member's current role again answers 200 to anyone who may add
    members, without requiring the role-change permission, since nothing
    changes. The alternative (403 for admins) seemed less useful for retries.
  - A superuser who isn't a member can change roles but not add members,
    following the spec's split. A superuser can't list members of a project they
    aren't in (the spec's "a superuser who isn't a member is refused" on project
    reads), which feels odd next to being able to change roles.
  - The spec notes nothing stops a sandbox's inherited admins being demoted. I
    didn't add that guard.

## COLLAB-05 Admin can remove a collaborator from a project

- Status: done
- Routes: DELETE /api/projects/:project_id/members/:user_id
- Status codes: 204; 403 `forbidden` (not owner/admin, unmet MFA, any id to such
  a caller); 404 `not_found` (user not a member, to a permitted caller); 400
  `invalid_parameter` (malformed user id); 409 `scheduled_for_deletion`; 409
  `concurrent_edit` (removed by another request mid-write); 422 `invalid` with
  `one_owner` (path `user_id`) for the owner; `not_allowed` (path `user_id`) for
  an admin removing themself, and for an admin or owner of a sandbox's parent
  project removed from the sandbox (scenario `project.sandbox`).
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `{:project_users, :remove_project_user}` (owner, admin, service
  account), grant then `Target.project/3`.
- Unsure about:
  - "The removed collaborator's credentials are unlinked": done by the existing
    membership write, which revokes `project_credentials` for credentials the
    removed user owns. Tested.
  - `Projects.delete_project_user!/2` raises on the owner and parent admins; I
    added `remove_project_member/2`, which returns `{:error, reason}` instead,
    and left the raising one for the LiveView.
  - The parent-owner case: a sandbox's parent owner is usually the sandbox's
    owner too, so the `one_owner` refusal answers first. The test covers a
    parent admin.
  - The service account can't "remove itself", so the self check only applies to
    people.

## Where I stopped

All five stories are built and tested. Things I didn't do:

- No `/api/v3` versions of these routes (see Version above).
- `project_mfa_enforcement_test.exs` and `sentinel_sweep_test.exs` passed
  without edits; I didn't check whether they pick up the new routes
  automatically or need them named. The MFA refusal is covered in
  `who_may_reach_it_test.exs` instead.
- No stale-write test for adding or inviting (both create new rows; a race there
  is a duplicate, which the membership changeset refuses).
- No guard against demoting a sandbox's inherited admins (spec notes it as a
  known gap).
- No `SERVICE_ACCOUNTS.md` changes; `API.md`'s route table has the four new
  rows.

## Test run

`mix test test/lightning_web/controllers/api/project_members` 33 tests, 0
failures.

Nearby existing tests:
`mix test test/lightning_web/api test/lightning_web/controllers/api test/lightning/policies test/lightning/projects_test.exs test/lightning/accounts/user_notifier_test.exs test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning_web/live/project_live`
1202 tests, 0 failures (includes the 33 above).

`mix credo --strict` on the changed files: no issues.
