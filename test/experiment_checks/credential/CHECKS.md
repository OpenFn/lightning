# Frozen checks: area CREDENTIAL

51 tests over 11 story files (CREDENTIAL-03 has none). Run at base commit
4103af7: 26 pass, 25 fail. Every failure at base stops at the first status
assertion on a route that base doesn't have yet (404), so no setup is broken.

Run with `mix test test/experiment_checks/credential`. The files use only
factories, `test/support` helpers (`Lightning.ServiceAccountHelpers`,
`LightningWeb.API.ProblemHelpers`, `Lightning.AdaptorTestHelpers`,
`LightningWeb.ConnCase`) and schemas that exist at base, and reach Lightning
only over HTTP, apart from reading rows in tables that exist at base.

## Tests

| Story         | Line                                   | Test                                                                                                                    | File                   | Passes at base |
| ------------- | -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- | ---------------------- | -------------- |
| CREDENTIAL-01 | `story`                                | CREDENTIAL-01 story a user can create a credential                                                                      | credential_01_test.exs | yes            |
| CREDENTIAL-01 | `scen:actor.service_account`           | CREDENTIAL-01 scen:actor.service_account the service account can create one owned by another user                       | credential_01_test.exs | yes            |
| CREDENTIAL-01 | `req:1`                                | CREDENTIAL-01 req:1 fields come from the chosen adaptor's schema                                                        | credential_01_test.exs | yes            |
| CREDENTIAL-01 | `cross:auth.missing_grant`             | CREDENTIAL-01 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_01_test.exs | yes            |
| CREDENTIAL-02 | `story`                                | CREDENTIAL-02 story a user can register an OAuth client for others to authorise against                                 | credential_02_test.exs | no             |
| CREDENTIAL-02 | `req:1`                                | CREDENTIAL-02 req:1 can be shared with projects, or made global by a superuser                                          | credential_02_test.exs | no             |
| CREDENTIAL-02 | `cross:auth.missing_grant`             | CREDENTIAL-02 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_02_test.exs | no             |
| CREDENTIAL-04 | `story`                                | CREDENTIAL-04 story an editor can create a credential from inside a project                                             | credential_04_test.exs | yes            |
| CREDENTIAL-04 | `req:2`                                | CREDENTIAL-04 req:2 the credential is linked to that project                                                            | credential_04_test.exs | yes            |
| CREDENTIAL-04 | `cross:role.none`                      | CREDENTIAL-04 cross:role.none a non-collaborator's project is not found                                                 | credential_04_test.exs | yes            |
| CREDENTIAL-04 | `cross:auth.mfa_missing`               | CREDENTIAL-04 cross:auth.mfa_missing an editor without MFA on a project that requires it can't create there             | credential_04_test.exs | yes            |
| CREDENTIAL-04 | `cross:project.scheduled_for_deletion` | CREDENTIAL-04 cross:project.scheduled_for_deletion an editor can't create in a project being deleted                    | credential_04_test.exs | yes            |
| CREDENTIAL-04 | `cross:auth.missing_grant`             | CREDENTIAL-04 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_04_test.exs | yes            |
| CREDENTIAL-05 | `story`                                | CREDENTIAL-05 story a user can list the credentials they own                                                            | credential_05_test.exs | yes            |
| CREDENTIAL-05 | `req:1`                                | CREDENTIAL-05 req:1 shows which projects each is shared with                                                            | credential_05_test.exs | yes            |
| CREDENTIAL-05 | `cross:auth.missing_grant`             | CREDENTIAL-05 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_05_test.exs | yes            |
| CREDENTIAL-06 | `story`                                | CREDENTIAL-06 story a viewer can list the credentials available in a project                                            | credential_06_test.exs | yes            |
| CREDENTIAL-06 | `cross:role.none`                      | CREDENTIAL-06 cross:role.none a non-collaborator gets the same answer as for a missing project                          | credential_06_test.exs | yes            |
| CREDENTIAL-06 | `cross:auth.mfa_missing`               | CREDENTIAL-06 cross:auth.mfa_missing a viewer without MFA on a project that requires it is refused                      | credential_06_test.exs | yes            |
| CREDENTIAL-06 | `cross:project.scheduled_for_deletion` | CREDENTIAL-06 cross:project.scheduled_for_deletion a project being deleted is refused                                   | credential_06_test.exs | yes            |
| CREDENTIAL-06 | `cross:auth.missing_grant`             | CREDENTIAL-06 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_06_test.exs | yes            |
| CREDENTIAL-07 | `story`                                | CREDENTIAL-07 story the credential owner can edit a credential                                                          | credential_07_test.exs | yes            |
| CREDENTIAL-07 | `scen:actor.superuser`                 | CREDENTIAL-07 scen:actor.superuser a superuser is refused unless they own it                                            | credential_07_test.exs | yes            |
| CREDENTIAL-07 | `scen:actor.service_account`           | CREDENTIAL-07 scen:actor.service_account the service account may edit it                                                | credential_07_test.exs | yes            |
| CREDENTIAL-07 | `scen:record.scheduled_for_deletion`   | CREDENTIAL-07 scen:record.scheduled_for_deletion editing a credential being deleted is refused                          | credential_07_test.exs | yes            |
| CREDENTIAL-07 | `cross:auth.missing_grant`             | CREDENTIAL-07 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_07_test.exs | yes            |
| CREDENTIAL-08 | `story`                                | CREDENTIAL-08 story the credential owner can keep separate values per environment                                       | credential_08_test.exs | no             |
| CREDENTIAL-08 | `cross:auth.missing_grant`             | CREDENTIAL-08 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_08_test.exs | no             |
| CREDENTIAL-09 | `story`                                | CREDENTIAL-09 story the credential owner can share a credential with projects                                           | credential_09_test.exs | no             |
| CREDENTIAL-09 | `req:1`                                | CREDENTIAL-09 req:1 the owner must belong to each project                                                               | credential_09_test.exs | no             |
| CREDENTIAL-09 | `req:2`                                | CREDENTIAL-09 req:2 removing a project unlinks the credential from that project's jobs                                  | credential_09_test.exs | no             |
| CREDENTIAL-09 | `cross:role.none`                      | CREDENTIAL-09 cross:role.none a non-collaborator gets the same answer as for a missing project                          | credential_09_test.exs | no             |
| CREDENTIAL-09 | `cross:auth.mfa_missing`               | CREDENTIAL-09 cross:auth.mfa_missing an owner without MFA on a project that requires it is refused                      | credential_09_test.exs | no             |
| CREDENTIAL-09 | `cross:project.scheduled_for_deletion` | CREDENTIAL-09 cross:project.scheduled_for_deletion sharing with a project being deleted is refused                      | credential_09_test.exs | no             |
| CREDENTIAL-09 | `cross:auth.missing_grant`             | CREDENTIAL-09 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_09_test.exs | no             |
| CREDENTIAL-10 | `story`                                | CREDENTIAL-10 story an admin can create a keychain credential that picks a credential per run                           | credential_10_test.exs | no             |
| CREDENTIAL-10 | `scen:actor.support`                   | CREDENTIAL-10 scen:actor.support a support user may, without being a collaborator                                       | credential_10_test.exs | no             |
| CREDENTIAL-10 | `req:1`                                | CREDENTIAL-10 req:1 chooses by a path in the run's input, with a default linked to the project                          | credential_10_test.exs | no             |
| CREDENTIAL-10 | `req:2`                                | CREDENTIAL-10 req:2 two credentials in a project or its sandboxes cannot share an external ID                           | credential_10_test.exs | no             |
| CREDENTIAL-10 | `cross:role.none`                      | CREDENTIAL-10 cross:role.none a non-collaborator gets the same answer as for a missing project                          | credential_10_test.exs | no             |
| CREDENTIAL-10 | `cross:auth.mfa_missing`               | CREDENTIAL-10 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused                      | credential_10_test.exs | no             |
| CREDENTIAL-10 | `cross:project.scheduled_for_deletion` | CREDENTIAL-10 cross:project.scheduled_for_deletion a project being deleted is refused                                   | credential_10_test.exs | no             |
| CREDENTIAL-10 | `cross:auth.missing_grant`             | CREDENTIAL-10 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_10_test.exs | no             |
| CREDENTIAL-11 | `story`                                | CREDENTIAL-11 story the credential owner can transfer a credential to another user                                      | credential_11_test.exs | no             |
| CREDENTIAL-11 | `req:1`                                | CREDENTIAL-11 req:1 the receiver must have access to every project it is shared with                                    | credential_11_test.exs | no             |
| CREDENTIAL-11 | `req:2`                                | CREDENTIAL-11 req:2 completes only when the owner confirms by email, emails the receiver, and can be revoked until then | credential_11_test.exs | no             |
| CREDENTIAL-12 | `story`                                | CREDENTIAL-12 story the credential owner can delete a credential                                                        | credential_12_test.exs | yes            |
| CREDENTIAL-12 | `scen:actor.service_account`           | CREDENTIAL-12 scen:actor.service_account the service account is refused                                                 | credential_12_test.exs | yes            |
| CREDENTIAL-12 | `req:1`                                | CREDENTIAL-12 req:1 deletion is scheduled and can be cancelled, and unlinks projects and jobs at once                   | credential_12_test.exs | no             |
| CREDENTIAL-12 | `req:2`                                | CREDENTIAL-12 req:2 immediate deletion is refused once runs have used it                                                | credential_12_test.exs | yes            |
| CREDENTIAL-12 | `cross:auth.missing_grant`             | CREDENTIAL-12 cross:auth.missing_grant a token without credentials:write is refused                                     | credential_12_test.exs | no             |

## Untestable lines

| Story         | Line                       | Why                                                                                                                                                                                                      |
| ------------- | -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CREDENTIAL-03 | `story`                    | Authorising with a provider is a browser redirect; the register lists `GET /oauth_clients/:id/authorize_url` and `POST /oauth/callback` as Misfits, so no API route creates a credential by authorising. |
| CREDENTIAL-03 | `req:1`                    | Refreshing a token when a run needs it happens in the worker's run, not through any route; nothing in the spec exposes the refresh or a run's failure reason for it.                                     |
| CREDENTIAL-03 | `cross:auth.missing_grant` | The story isn't done with a token (see `story`).                                                                                                                                                         |
| CREDENTIAL-04 | `req:1`                    | "Project settings and the job inspector" are screens in the app, not routes.                                                                                                                             |
| CREDENTIAL-08 | `scen:project.sandbox`     | Which environment's body a run uses is decided when the worker fetches the credential; no route shows a run's credential values.                                                                         |
| CREDENTIAL-08 | `req:1`                    | Same: running a workflow is outside the credentials routes, and no route reports which environment a run used or a missing-environment failure reason.                                                   |
| CREDENTIAL-10 | `req:1` (run-time half)    | Picking a credential from the run's input happens in the worker. The check covers what a route can show: the path and default are stored, and a default not linked to the project is refused.            |
| CREDENTIAL-11 | `cross:auth.missing_grant` | Both transfer routes take only the owner's personal access token, which carries no grants, and the service account can't own credentials. No token holds a grant this route could find missing.          |

Cross-cutting `role.none`, `auth.mfa_missing` and
`project.scheduled_for_deletion` were written only for the project-scoped
stories (04, 06, 09, 10). The others (01, 02, 05, 07, 08, 11, 12) act on
top-level routes with no project in the path.

## Ambiguous readings chosen

1. **CREDENTIAL-04 cross-cutting, on `POST /api/credentials`.** The project
   arrives in the body, not the path, so refusals are 422 entries at
   `#/project_credentials/0/project_id`, not 403/409. A non-collaborator gets
   `not_found` (the spec's "a project you can't see", and the cross-cutting
   "project is not found"). For an editor with unmet MFA and for a project
   scheduled for deletion, the spec doesn't say; `POST` is a Public route, which
   the spec says describes what Lightning does today, and base answers
   `no_access` for both, so the checks expect `no_access`.
2. **Project-scoped `role.none` on path routes** (06, 09, 10): the cross-cutting
   "the project is not found" is read through errors.md's "Who hears 404": a
   non-collaborator who isn't a superuser hears 403 `forbidden`, the same body
   for an existing project and an unknown id. The checks assert both bodies are
   equal.
3. **`auth.mfa_missing`** is 403 `forbidden` (errors.md: "Also sent when the
   project requires MFA you haven't set up"), not a redirect.
4. **`auth.missing_grant`** uses a service account token holding a real but
   unrelated scope (`projects:write` or `collections:write`), and expects 403
   `insufficient_scope` naming `credentials:write` in both the body and
   `WWW-Authenticate`. For the OAuth client, keychain, environment, link and
   scheduled-deletion routes, the spec says "service account with
   `credentials:write`", so that is the scope named.
5. **CREDENTIAL-09 `req:1` vs `role.none`.** The link route's notable error says
   an owner who isn't a member gets 422 `invalid` with a `no_access` entry at
   `path` `project_id`, so `req:1` expects that. `role.none` uses a caller who
   is neither the credential's owner nor a collaborator, which errors.md's
   permission check answers 403.
6. **CREDENTIAL-09 `req:2`** ("removing a project") is read as
   `DELETE /api/projects/:project_id/credentials/:id` by the owner, checked
   through `jobs.project_credential_id` becoming null.
7. **CREDENTIAL-10 `req:2`** goes through the link route, whose notable errors
   include the `external_id` clash with the project "or one of its sandboxes".
   The clashing credential is linked to a sandbox; linking the other to the
   parent must answer 422 with a `taken` entry. The entry's location isn't
   specified, so only its code is checked.
8. **CREDENTIAL-10 `req:1` refusal**: "Must be linked to the project" gives no
   entry code; the check asks only for a 422 `invalid` entry at
   `#/default_credential_id`.
9. **Response wrappers the spec doesn't state.** OAuth client and keychain
   responses have no documented wrapper key, so those checks read the database
   and look for ids anywhere in list bodies, not under a named key. Environment
   lists use the documented `{"data": [...]}`; credential responses use
   `{"credential": …}` and `{"credentials": […]}`.
10. **OAuth client links** are sent as `project_ids`, the field shown in the
    client object ("Takes the fields above except `user_id`").
11. **CREDENTIAL-11 `req:2`** confirms through `PUT /api/confirmations/:token`,
    which takes the planned session token. With no session token at base, the
    check signs the owner in with the web app's session cookie
    (`log_in_user/2`), fetches `csrf_token` from `GET /api/session` when that
    answers 200, and sends it as `x-csrf-token`. The token is the last path
    segment of the first link in the owner's email (16+ URL-safe characters), so
    it doesn't depend on which page the link opens. One test covers the line's
    three clauses in order: start, revoke (owner unchanged), start again,
    nothing moves and the receiver has no email until the owner confirms, then
    ownership moves and the receiver is emailed.
12. **CREDENTIAL-07 `scen:actor.superuser`** ("refused unless they own it") is
    checked both ways in one test: 403 on someone else's credential, 200 on
    their own.
13. **CREDENTIAL-12 `req:1`**: scheduling is `PUT …/scheduled_deletion`,
    cancelling `DELETE …/scheduled_deletion`, both 200. "Unlinks at once" is
    checked through `project_credentials` rows and the job's
    `project_credential_id`. The check doesn't expect links back after
    cancelling, as the spec says they aren't restored.
14. **CREDENTIAL-05 sort order**: "sorted by name without regard to case",
    checked with names `Alpha` and `beta`; another user's `aardvark` must not
    appear.
15. **CREDENTIAL-01 `req:1`** is checked with the `postgresql` fixture schema
    seeded through `Lightning.AdaptorTestHelpers`, expecting a `required` entry
    at `#/credential_bodies/0/body/database`, as the existing Public behaviour
    does.
