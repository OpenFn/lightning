# Frozen checks: area ADMIN

Black-box ExUnit checks for the ADMIN stories, written against
OpenFn/lightning-api-spec at `cd7628a24bd63ed418c1f43dadab5197cdb7548f` and
run at Lightning base commit `4103af7fadf64609f262cfd40ed23d3576b35f47`.

Run them with `mix test test/experiment_checks/admin`. At base: 45 tests,
26 pass, 19 fail. Every failure at base is a route that doesn't exist yet
(404) or a planned field the live route refuses (ADMIN-03 req:1, 422
`unknown_key` on `support_user`).

Every check drives Lightning over HTTP. Data is set up only with
`Lightning.Factories`, `Repo` inserts of base-commit schemas
(`Lightning.AuthProviders.AuthConfig`), `Lightning.ServiceAccountHelpers` (a
key pair and a signed assertion) and `Lightning.Accounts.generate_api_token/1`
(a personal access token). Service account access tokens are obtained over
HTTP from `POST /api/oauth/token` (`admin_helpers.ex`), so a build that changes
how tokens are issued is still judged from outside. `mix test` prints a
harmless warning that `admin_helpers.ex` matches no test filter; each test file
loads it with `Code.require_file`.

## Tests

| Story | Line | Test | File | Passes at base |
| --- | --- | --- | --- | --- |
| ADMIN-01 | `story` | ADMIN-01 story an administrator searches users by email | admin_01_test.exs | yes |
| ADMIN-01 | `scen:actor.service_account` | ADMIN-01 scen:actor.service_account the service account lists users | admin_01_test.exs | yes |
| ADMIN-01 | `cross:auth.missing_grant` | ADMIN-01 cross:auth.missing_grant a token without users:read is refused | admin_01_test.exs | yes |
| ADMIN-02 | `story` | ADMIN-02 story an administrator creates a user | admin_02_test.exs | yes |
| ADMIN-02 | `scen:actor.service_account` | ADMIN-02 scen:actor.service_account the service account creates a superuser | admin_02_test.exs | yes |
| ADMIN-02 | `cross:auth.missing_grant` | ADMIN-02 cross:auth.missing_grant a token without users:write is refused | admin_02_test.exs | yes |
| ADMIN-03 | `story` | ADMIN-03 story an administrator edits a user's names | admin_03_test.exs | yes |
| ADMIN-03 | `req:1` | ADMIN-03 req:1 the edit includes the instance role and support-user flag | admin_03_test.exs | no |
| ADMIN-03 | `scen:actor.service_account` | ADMIN-03 scen:actor.service_account the service account changes a user's role | admin_03_test.exs | yes |
| ADMIN-03 | `cross:auth.missing_grant` | ADMIN-03 cross:auth.missing_grant a token without users:write is refused | admin_03_test.exs | yes |
| ADMIN-04 | `story` | ADMIN-04 story an administrator deletes a user | admin_04_test.exs | no |
| ADMIN-04 | `req:1` | ADMIN-04 req:1 deletion is scheduled and cancellable; the user is locked out and emailed at once | admin_04_test.exs | no |
| ADMIN-04 | `req:2` | ADMIN-04 req:2 superusers cannot be deleted | admin_04_test.exs | no |
| ADMIN-04 | `cross:auth.missing_grant` | ADMIN-04 cross:auth.missing_grant a token without users:write is refused | admin_04_test.exs | no |
| ADMIN-05 | `story` | ADMIN-05 story an administrator lists every project on the instance | admin_05_test.exs | yes |
| ADMIN-05 | `cross:auth.missing_grant` | ADMIN-05 cross:auth.missing_grant a token without projects:write is refused | admin_05_test.exs | yes |
| ADMIN-06 | `story` | ADMIN-06 story a superuser creates a project owned by another user | admin_06_test.exs | yes |
| ADMIN-06 | `scen:actor.service_account` | ADMIN-06 scen:actor.service_account the service account creates a project for a user | admin_06_test.exs | yes |
| ADMIN-06 | `cross:role.none` | ADMIN-06 cross:role.none a user who isn't a superuser can't create a project | admin_06_test.exs | yes |
| ADMIN-06 | `cross:auth.missing_grant` | ADMIN-06 cross:auth.missing_grant a token without projects:write is refused | admin_06_test.exs | yes |
| ADMIN-07 | `story` | ADMIN-07 story an administrator edits a project they aren't a member of | admin_07_test.exs | yes |
| ADMIN-07 | `cross:role.none` | ADMIN-07 cross:role.none a user who isn't a collaborator can't edit the project | admin_07_test.exs | yes |
| ADMIN-07 | `cross:auth.mfa_missing` | ADMIN-07 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused | admin_07_test.exs | yes |
| ADMIN-07 | `cross:project.scheduled_for_deletion` | ADMIN-07 cross:project.scheduled_for_deletion a project being deleted can't be edited | admin_07_test.exs | yes |
| ADMIN-07 | `cross:auth.missing_grant` | ADMIN-07 cross:auth.missing_grant a token without projects:write is refused | admin_07_test.exs | yes |
| ADMIN-08 | `story` | ADMIN-08 story an administrator schedules a project they aren't a member of for deletion | admin_08_test.exs | no |
| ADMIN-08 | `req:1` | ADMIN-08 req:1 a scheduled deletion can be cancelled | admin_08_test.exs | no |
| ADMIN-08 | `cross:role.none` | ADMIN-08 cross:role.none a user who isn't a collaborator can't delete the project | admin_08_test.exs | no |
| ADMIN-08 | `cross:auth.mfa_missing` | ADMIN-08 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused | admin_08_test.exs | no |
| ADMIN-08 | `cross:project.scheduled_for_deletion` | ADMIN-08 cross:project.scheduled_for_deletion a project already being deleted answers 409 | admin_08_test.exs | no |
| ADMIN-08 | `cross:auth.missing_grant` | ADMIN-08 cross:auth.missing_grant a token without projects:write is refused | admin_08_test.exs | no |
| ADMIN-09 | `story` | ADMIN-09 story a superuser lists the collections of every project | admin_09_test.exs | no |
| ADMIN-09 | `cross:role.none` | ADMIN-09 cross:role.none a user who isn't a collaborator can't reach a project's collection | admin_09_test.exs | yes |
| ADMIN-09 | `cross:auth.mfa_missing` | ADMIN-09 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused | admin_09_test.exs | yes |
| ADMIN-09 | `cross:project.scheduled_for_deletion` | ADMIN-09 cross:project.scheduled_for_deletion a collection in a project being deleted answers 409 | admin_09_test.exs | yes |
| ADMIN-09 | `cross:auth.missing_grant` | ADMIN-09 cross:auth.missing_grant a token without collections:write is refused | admin_09_test.exs | no |
| ADMIN-10 | `story` | ADMIN-10 story a superuser reads and removes the sign-in provider | admin_10_test.exs | no |
| ADMIN-10 | `req:1` | ADMIN-10 req:1 the configuration is checked against the provider before it is saved | admin_10_test.exs | no |
| ADMIN-10 | `cross:auth.missing_grant` | ADMIN-10 cross:auth.missing_grant a token that isn't a superuser's is refused | admin_10_test.exs | no |
| ADMIN-11 | `story` | ADMIN-11 story the service account trades a signed assertion for an access token | admin_11_test.exs | yes |
| ADMIN-11 | `req:1` | ADMIN-11 req:1 the token carries only the grants requested | admin_11_test.exs | yes |
| ADMIN-11 | `req:2` | ADMIN-11 req:2 issuing a token is audited | admin_11_test.exs | yes |
| ADMIN-14 | `story` | ADMIN-14 story a superuser reviews the instance audit trail | admin_14_test.exs | no |
| ADMIN-14 | `req:1` | ADMIN-14 req:1 each event shows who changed what, and when | admin_14_test.exs | no |
| ADMIN-14 | `cross:auth.missing_grant` | ADMIN-14 cross:auth.missing_grant a token without audit:read is refused | admin_14_test.exs | no |

## Untestable lines

| Story | Line | Why |
| --- | --- | --- |
| ADMIN-02 | `req:1` New user is emailed (app only) | Marked "app only", and the spec says `POST /api/users` doesn't email users it creates. No API route can make the line true. |
| ADMIN-04 | `scen:*` none listed | ADMIN-04 lists no scenarios. The story and requirements are driven by the service account, the only caller the spec lets delete users. |
| ADMIN-05, ADMIN-07, ADMIN-08, ADMIN-09, ADMIN-10, ADMIN-14 | `scen:actor.service_account` | Not listed for these stories, so no test. The service account still drives several of them, because the spec gives it the route. |
| ADMIN-06 | `cross:auth.mfa_missing`, `cross:project.scheduled_for_deletion` | Creating a project has no existing project whose MFA rule or deletion state could apply. `cross:role.none` is kept: a non-superuser's token is refused. |
| ADMIN-08 | `req:1`, second half: "carried out at once" | Immediate purges are a misfit (notes/misfits.md, Immediate purges); no route deletes a project at once. The test covers cancelling only. |
| ADMIN-11 | `cross:auth.missing_grant` | The token endpoint is how a token is obtained; it isn't done with a token. Asking for a grant the endpoint doesn't issue is covered by ADMIN-11 req:1's reading instead. |
| ADMIN-12 | all lines (`story`, `cross:auth.missing_grant`) | The spec has no route to refresh the adaptor catalogue. |
| ADMIN-13 | all lines (`story`, `cross:auth.missing_grant`) | The spec has no route to refresh adaptor icons. |
| ADMIN-16 | all lines (`story`, `cross:auth.missing_grant`) | The spec has no field or route for usage metrics; notes/api-gaps.md lists it as a gap (`GET /api/instance` has no such field). |
| ADMIN-01..05, 10, 11, 14 | `cross:role.none`, `cross:auth.mfa_missing`, `cross:project.scheduled_for_deletion` | These stories aren't project-scoped (users, the project list, the sign-in provider, tokens, the audit trail), so the project cross-cutting scenarios don't apply. |

## Ambiguous readings chosen

1. **"Superuser" over the API.** The stories say a superuser does each thing,
   but the spec gives several routes only to the service account: every
   `/api/users` route ("A personal access token, a superuser's included, gets
   403 `forbidden`"), every project on `GET /api/projects`, and replacing or
   deleting a project the caller isn't owner/admin of. I chose: the story test
   uses a superuser's personal access token where the spec admits one
   (ADMIN-06 create, ADMIN-08 cancel, ADMIN-09, ADMIN-10, ADMIN-14), and the
   service account otherwise. Planned "superuser token" scope is not tested.
2. **ADMIN-03 req:1 support-user flag.** `support_user` on `PATCH /api/users/:id`
   and in the user object is *planned additional scope*. The requirement names
   it explicitly, so the check asserts it. It fails at base for that reason.
3. **ADMIN-04 req:1 "locked out at once".** Read as: the user's existing
   personal access token is refused right after the delete. Asserted as 401
   (any 401 code); the spec says tokens are revoked, and a revoked token is a
   bad token (401 `invalid_token`). Also asserted: `disabled` is true,
   `scheduled_deletion` is set, a second delete is 409
   `scheduled_for_deletion`, an email reaches the user (Swoosh test adapter,
   delivered in the request's process), and cancelling clears
   `scheduled_deletion` and `disabled`.
4. **ADMIN-04 req:2.** 422 `invalid` with a `not_allowed` entry at `path`
   `id`, exactly as users.md states.
5. **Cross-cutting `role.none` and `project.scheduled_for_deletion` say "the
   project is not found".** The spec's order of checks answers a non-member 403
   `forbidden` ("You may not do this, or it might not exist"), and a project
   being deleted 409 `scheduled_for_deletion`. The checks follow errors.md, not
   a literal 404.
6. **Cross-cutting `auth.mfa_missing` says "sent to set up MFA".** Over the API
   that is 403 `forbidden` (errors.md: "Also sent when the project requires MFA
   you haven't set up"). The actor is a project owner without MFA, since a
   superuser who isn't a member is refused whatever their MFA.
7. **`auth.missing_grant` on routes that take only a superuser's personal
   access token** (ADMIN-10 `/api/auth_provider`). There is no grant to leave
   out, so the check uses a service account token with every issuable grant
   and expects 403 `forbidden` ("to a token kind the route isn't open to").
8. **ADMIN-14 `auth.missing_grant`.** `audit:read` is a planned grant. A
   service account token without it expects 403 `insufficient_scope` with
   `scope` `audit:read`, as for any other missing grant.
9. **ADMIN-09.** "Manage collections across all projects": the story check
   uses `GET /api/collections` with a superuser's token. Deleting any
   collection as a superuser has no route (notes/api-gaps.md). The project
   cross-cutting checks use the per-project collection routes: a non-member
   and an owner without MFA reading a collection (403), and the service
   account creating one in a project being deleted (409).
10. **ADMIN-10 req:1 "Configuration can be tested before saving".** The spec
    says the route fetches the discovery document before it saves, and has no
    way to test without saving. Read as: a configuration that fails the check
    is refused with 422 `discovery_failed` at `#/discovery_url` and nothing is
    saved. The check uses an unreachable HTTPS URL (`127.0.0.1:1`). The story
    check reads and removes an existing provider, because a successful `PUT`
    needs a reachable HTTPS discovery document the test can't serve.
11. **ADMIN-11 req:2 "audited".** Asserted as exactly one `audit_events` row
    with event `token_issued`, actor type `service_account`, whose metadata or
    changes name each granted scope.
12. **Bodies.** The checks assert the fields the spec shows and the statuses
    and `code`s from errors.md, not whole bodies, so a build may add fields the
    spec lists as planned without failing.
