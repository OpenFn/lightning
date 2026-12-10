# Frozen checks: area COLLAB (Managing collaborators)

Base commit: `4103af7fadf64609f262cfd40ed23d3576b35f47`. Spec:
`OpenFn/lightning-api-spec` at `cd7628a24bd63ed418c1f43dadab5197cdb7548f`
(`spec/projects.md`, `spec/errors.md`, `spec/authentication.md`,
`spec/conventions.md`).

Run: `mix test test/experiment_checks/collab`. At base: 33 tests, 0 pass, 33
fail. Every failure is the same cause: the member routes don't exist yet, so
each request gets 404 `not_found` from the unknown-route handler. No test fails
at base from its own setup.

Routes judged (all **Private** in the spec):

| Story     | Route                                                                         |
| --------- | ----------------------------------------------------------------------------- |
| COLLAB-01 | `GET /api/projects/:project_id/members`                                       |
| COLLAB-02 | `PUT /api/projects/:project_id/members/:user_id` (user not yet a member: 201) |
| COLLAB-03 | `POST /api/projects/:project_id/invitations`                                  |
| COLLAB-04 | `PUT /api/projects/:project_id/members/:user_id` (existing member: 200)       |
| COLLAB-05 | `DELETE /api/projects/:project_id/members/:user_id`                           |

## Tests

| Story     | Line                                   | Test                                                                                                              | File                 | Passes at base |
| --------- | -------------------------------------- | ----------------------------------------------------------------------------------------------------------------- | -------------------- | -------------- |
| COLLAB-01 | `story`                                | COLLAB-01 story a viewer lists the project's members with their roles                                             | `collab_01_test.exs` | no             |
| COLLAB-01 | `cross:role.none`                      | COLLAB-01 cross:role.none a non-collaborator is refused as if the project weren't there                           | `collab_01_test.exs` | no             |
| COLLAB-01 | `cross:auth.mfa_missing`               | COLLAB-01 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused                                | `collab_01_test.exs` | no             |
| COLLAB-01 | `cross:project.scheduled_for_deletion` | COLLAB-01 cross:project.scheduled_for_deletion listing members of a project being deleted is refused              | `collab_01_test.exs` | no             |
| COLLAB-01 | `cross:auth.missing_grant`             | COLLAB-01 cross:auth.missing_grant a service account token without projects:write is refused                      | `collab_01_test.exs` | no             |
| COLLAB-02 | `story`                                | COLLAB-02 story an admin adds an existing user to the project                                                     | `collab_02_test.exs` | no             |
| COLLAB-02 | `req:1`                                | COLLAB-02 req:1 a user cannot be added as owner                                                                   | `collab_02_test.exs` | no             |
| COLLAB-02 | `req:2`                                | COLLAB-02 req:2 each added user is emailed                                                                        | `collab_02_test.exs` | no             |
| COLLAB-02 | `cross:role.none`                      | COLLAB-02 cross:role.none a non-collaborator cannot add members                                                   | `collab_02_test.exs` | no             |
| COLLAB-02 | `cross:auth.mfa_missing`               | COLLAB-02 cross:auth.mfa_missing an admin without MFA on an MFA project is refused                                | `collab_02_test.exs` | no             |
| COLLAB-02 | `cross:project.scheduled_for_deletion` | COLLAB-02 cross:project.scheduled_for_deletion adding to a project being deleted is refused                       | `collab_02_test.exs` | no             |
| COLLAB-02 | `cross:auth.missing_grant`             | COLLAB-02 cross:auth.missing_grant a service account token without projects:write is refused                      | `collab_02_test.exs` | no             |
| COLLAB-03 | `story`                                | COLLAB-03 story an admin invites someone without an account to the project                                        | `collab_03_test.exs` | no             |
| COLLAB-03 | `req:1`                                | COLLAB-03 req:1 creates their account, adds them to the project at once, and emails them a link to set a password | `collab_03_test.exs` | no             |
| COLLAB-03 | `cross:role.none`                      | COLLAB-03 cross:role.none a non-collaborator cannot invite                                                        | `collab_03_test.exs` | no             |
| COLLAB-03 | `cross:auth.mfa_missing`               | COLLAB-03 cross:auth.mfa_missing an admin without MFA on an MFA project is refused                                | `collab_03_test.exs` | no             |
| COLLAB-03 | `cross:project.scheduled_for_deletion` | COLLAB-03 cross:project.scheduled_for_deletion inviting to a project being deleted is refused                     | `collab_03_test.exs` | no             |
| COLLAB-03 | `cross:auth.missing_grant`             | COLLAB-03 cross:auth.missing_grant a service account token without projects:write is refused                      | `collab_03_test.exs` | no             |
| COLLAB-04 | `story`                                | COLLAB-04 story a superuser changes a collaborator's role                                                         | `collab_04_test.exs` | no             |
| COLLAB-04 | `scen:role.owner`                      | COLLAB-04 scen:role.owner a project owner who is not a superuser is refused                                       | `collab_04_test.exs` | no             |
| COLLAB-04 | `req:1`                                | COLLAB-04 req:1 a project always keeps exactly one owner                                                          | `collab_04_test.exs` | no             |
| COLLAB-04 | `cross:role.none`                      | COLLAB-04 cross:role.none a non-collaborator who is not a superuser is refused                                    | `collab_04_test.exs` | no             |
| COLLAB-04 | `cross:auth.mfa_missing`               | COLLAB-04 cross:auth.mfa_missing a superuser without MFA on an MFA project is refused                             | `collab_04_test.exs` | no             |
| COLLAB-04 | `cross:project.scheduled_for_deletion` | COLLAB-04 cross:project.scheduled_for_deletion changing a role on a project being deleted is refused              | `collab_04_test.exs` | no             |
| COLLAB-04 | `cross:auth.missing_grant`             | COLLAB-04 cross:auth.missing_grant a service account token without projects:write is refused                      | `collab_04_test.exs` | no             |
| COLLAB-05 | `story`                                | COLLAB-05 story an admin removes a collaborator from the project                                                  | `collab_05_test.exs` | no             |
| COLLAB-05 | `req:1`                                | COLLAB-05 req:1 the owner cannot be removed, nor can admins remove themselves                                     | `collab_05_test.exs` | no             |
| COLLAB-05 | `req:2`                                | COLLAB-05 req:2 the removed collaborator's credentials are unlinked from the project                              | `collab_05_test.exs` | no             |
| COLLAB-05 | `scen:project.sandbox`                 | COLLAB-05 scen:project.sandbox admins and owners of the parent project cannot be removed from a sandbox           | `collab_05_test.exs` | no             |
| COLLAB-05 | `cross:role.none`                      | COLLAB-05 cross:role.none a non-collaborator cannot remove members                                                | `collab_05_test.exs` | no             |
| COLLAB-05 | `cross:auth.mfa_missing`               | COLLAB-05 cross:auth.mfa_missing an admin without MFA on an MFA project is refused                                | `collab_05_test.exs` | no             |
| COLLAB-05 | `cross:project.scheduled_for_deletion` | COLLAB-05 cross:project.scheduled_for_deletion removing from a project being deleted is refused                   | `collab_05_test.exs` | no             |
| COLLAB-05 | `cross:auth.missing_grant`             | COLLAB-05 cross:auth.missing_grant a service account token without projects:write is refused                      | `collab_05_test.exs` | no             |

## Untestable lines

No line was left without a test: the spec gives a route for every story,
requirement and scenario in scope. Two lines are only partly checkable from
outside:

- **COLLAB-03 req:1**, "emails them a link to set a password". The check
  confirms an email reaches the invitee and that it carries a link (`http` in
  the text or HTML body). Whether the link really lets them set a password can't
  be judged without calling Lightning's token functions, which the black-box
  rule rules out.
- **COLLAB-04 note** ("might want to change to admin in v3?") is a note, not a
  line, so it has no test. The checks follow the spec as written: only a
  superuser (or the service account) changes roles.

## Ambiguous readings chosen

1. **`cross:role.none` says "the project is not found"**, but the spec answers a
   non-member 403 `forbidden` ("whether or not the project exists"; errors.md,
   "Who hears 404": 404 goes only to callers with permission on the project).
   Chose 403 `forbidden`, the spec's wording, which also doesn't reveal the
   project exists.
2. **`cross:project.scheduled_for_deletion` says "the project is not found"**,
   but errors.md order of checks step 4 and the Get-a-project section say a
   member gets 409 `scheduled_for_deletion`. Chose 409 `scheduled_for_deletion`.
3. **`cross:auth.mfa_missing` says the actor "is sent to set up MFA"**. Over the
   API that is 403 `forbidden` (errors.md: `forbidden` is "also sent when the
   project requires MFA you haven't set up"). Set up with `requires_mfa: true`
   on the project and an actor with `mfa_enabled: false`.
4. **`cross:auth.missing_grant`**: all five routes take a service account token
   with `projects:write`. Used a service account token holding only
   `collections:write`; expected 403 `insufficient_scope` with `scope` naming
   `projects:write` in the body and a
   `WWW-Authenticate: Bearer error="insufficient_scope", scope="projects:write"`
   header. Also asserted nothing changed in the database.
5. **COLLAB-04 `scen:role.owner: Refused`** read as "a project owner (not a
   superuser) tries to change a role", per "A project's owner and admins can't
   change roles; they get 403 `forbidden`". Expected 403 `forbidden`.
6. **COLLAB-04 actor**: a superuser who is _not_ a member of the project, since
   the spec gives role changes to superusers as such. For `cross:role.none` on
   this story the actor is a plain user who is not a member (a non-member
   superuser is the story's own actor). For `cross:auth.mfa_missing` the actor
   is that non-member superuser without MFA, reading the MFA rule as applying to
   every person's token.
7. **COLLAB-04 req:1 "exactly one owner"** checked both ways the spec names:
   demoting the owner and promoting a member to owner each answer 422 `invalid`
   with a `one_owner` entry at pointer `#/role`, and neither changes a role.
8. **COLLAB-02 req:1 "Cannot be added as owner"**: 422 `invalid` with
   `one_owner` at pointer `#/role` (the spec's wording for a body that "would
   make the user the owner"), and no membership row.
9. **COLLAB-02 req:2 "Each added user is emailed"**: `notify` left out, so its
   default `true` applies. The email is observed through Swoosh's test adapter,
   which sends `{:email, email}` to the test process (and its `$callers`). A
   build that delivers mail from an unlinked process (e.g. an Oban job not run
   inline) would fail this check even though it emails. The check waits up to 2
   s.
10. **COLLAB-05 req:1** checked both halves in one test: the owner removed by an
    admin answers 422 `one_owner` with `path: "user_id"`; an admin removing
    themself answers 422 `not_allowed` with `path: "user_id"`.
11. **COLLAB-05 req:2 "credentials are unlinked"** read as:
    `project_credentials` rows linking this project to credentials whose
    `user_id` is the removed user are gone, and a credential owned by someone
    else stays linked.
12. **COLLAB-05 `scen:project.sandbox`**: a sandbox (`parent_id` set) whose
    members include the parent's admin and the parent's owner (both as `admin`
    in the sandbox). The sandbox's owner removing either answers 422 `invalid`
    with a `not_allowed` entry, `path: "user_id"`, and both stay members.
13. **COLLAB-01 story**: asserted each member appears once with
    `type: "project_members"`, `id` equal to the user id, and `email` and `role`
    attributes, and that there are exactly four entries. Sort order and paging
    links aren't checked (they aren't in the story).
14. **Actors are confirmed users** (`confirmed_at` set) so `auth.unconfirmed`,
    which isn't in scope, can't interfere.
15. **Response shape for writes**: the spec says the member comes back "in the
    same shape as one entry of the list", read as `{"data": {...entry...}}`.
