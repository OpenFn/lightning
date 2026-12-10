# Frozen checks: GitHub sync (GITHUB-01 to GITHUB-07)

Black-box ExUnit checks for the GitHub area of Lightning's v3 API, written from
`OpenFn/lightning-api-spec` at `cd7628a2`, against Lightning at `4103af7f`. Run
them with `mix test test/experiment_checks/github`.

All checks drive HTTP only. Data is set up with the base commit's factories and
`Repo` updates on base-commit schemas (`projects`, `users`,
`project_repo_connections`, `workflows`). GitHub is faked with a `Mox` stub on
`Lightning.Tesla.Mock` (`fake_github.ex`, loaded with `Code.require_file`):
every file, branch and secret exists, every write succeeds, and each request is
reported to the test process so a check can see what was written to the repo.
Before committing, a throwaway test confirmed the fake satisfies the base
commit's own `create_github_connection/2`, `verify_github_connection/1`,
`initiate_sync/2`, `reconfigure_github_connection/3` and
`remove_github_connection/3`, so a build that delegates to them can pass.

At the base commit: **42 tests, 4 pass, 38 fail.** The 4 that pass are
GITHUB-04, whose route (`POST /api/provision`) is already Public. Every other
failure is a 404 from a route that doesn't exist yet
(`/api/projects/:project_id/repo_connection[/syncs]`, `/api/instance`).
`mix test` warns that `fake_github.ex` matches no test filter; that is expected,
since it is a helper, not a test file.

## Checks

| Story     | Line                                 | Test                                                                                                           | File               | Passes at base |
| --------- | ------------------------------------ | -------------------------------------------------------------------------------------------------------------- | ------------------ | -------------- |
| GITHUB-01 | story                                | GITHUB-01 story an admin connects a project to a repo and branch                                               | github_01_test.exs | no             |
| GITHUB-01 | req:1                                | GITHUB-01 req:1 connecting adds the deploy setup to the repo                                                   | github_01_test.exs | no             |
| GITHUB-01 | req:2                                | GITHUB-01 req:2 the admin chooses whether the first sync pushes the project or imports the repo                | github_01_test.exs | no             |
| GITHUB-01 | req:3                                | GITHUB-01 req:3 a branch can connect to only one project in a sandbox tree                                     | github_01_test.exs | no             |
| GITHUB-01 | scen:project.sandbox                 | GITHUB-01 scen:project.sandbox connecting a sandbox connects the sandbox only                                  | github_01_test.exs | no             |
| GITHUB-01 | cross:role.none                      | GITHUB-01 cross:role.none a non-collaborator is refused as if the project weren't there                        | github_01_test.exs | no             |
| GITHUB-01 | cross:auth.mfa_missing               | GITHUB-01 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused                 | github_01_test.exs | no             |
| GITHUB-01 | cross:project.scheduled_for_deletion | GITHUB-01 cross:project.scheduled_for_deletion a project scheduled for deletion can't be connected             | github_01_test.exs | no             |
| GITHUB-01 | cross:auth.missing_grant             | GITHUB-01 cross:auth.missing_grant a GitHub sync token is refused for want of a grant                          | github_01_test.exs | no             |
| GITHUB-01 | scen:instance.feature_off            | GITHUB-01 scen:instance.feature_off connecting isn't offered when the instance has no GitHub                   | github_01_test.exs | no             |
| GITHUB-02 | story                                | GITHUB-02 story an editor saves a workflow and pushes it to GitHub                                             | github_02_test.exs | no             |
| GITHUB-02 | cross:role.none                      | GITHUB-02 cross:role.none a non-collaborator can neither save nor push                                         | github_02_test.exs | no             |
| GITHUB-02 | cross:auth.mfa_missing               | GITHUB-02 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused                | github_02_test.exs | no             |
| GITHUB-02 | cross:project.scheduled_for_deletion | GITHUB-02 cross:project.scheduled_for_deletion a project scheduled for deletion can't be saved or pushed       | github_02_test.exs | no             |
| GITHUB-02 | cross:auth.missing_grant             | GITHUB-02 cross:auth.missing_grant a GitHub sync token can neither save nor push                               | github_02_test.exs | no             |
| GITHUB-03 | story                                | GITHUB-03 story an editor syncs the whole project to GitHub on demand                                          | github_03_test.exs | no             |
| GITHUB-03 | cross:role.none                      | GITHUB-03 cross:role.none a non-collaborator can't sync the project                                            | github_03_test.exs | no             |
| GITHUB-03 | cross:auth.mfa_missing               | GITHUB-03 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused                | github_03_test.exs | no             |
| GITHUB-03 | cross:project.scheduled_for_deletion | GITHUB-03 cross:project.scheduled_for_deletion a project scheduled for deletion can't be synced                | github_03_test.exs | no             |
| GITHUB-03 | cross:auth.missing_grant             | GITHUB-03 cross:auth.missing_grant a GitHub sync token can't start a sync                                      | github_03_test.exs | no             |
| GITHUB-04 | story                                | GITHUB-04 story the repository deploys changes back to its project                                             | github_04_test.exs | yes            |
| GITHUB-04 | cross:role.none                      | GITHUB-04 cross:role.none a repository connected to another project can't deploy to this one                   | github_04_test.exs | yes            |
| GITHUB-04 | cross:project.scheduled_for_deletion | GITHUB-04 cross:project.scheduled_for_deletion the repository can't deploy to a project scheduled for deletion | github_04_test.exs | yes            |
| GITHUB-04 | cross:auth.missing_grant             | GITHUB-04 cross:auth.missing_grant a token without the deploy grant is refused                                 | github_04_test.exs | yes            |
| GITHUB-05 | story                                | GITHUB-05 story a viewer sees whether the project's GitHub sync is healthy                                     | github_05_test.exs | no             |
| GITHUB-05 | cross:role.none                      | GITHUB-05 cross:role.none a non-collaborator can't see the project's sync                                      | github_05_test.exs | no             |
| GITHUB-05 | cross:auth.mfa_missing               | GITHUB-05 cross:auth.mfa_missing a viewer without MFA on a project that requires it is refused                 | github_05_test.exs | no             |
| GITHUB-05 | cross:project.scheduled_for_deletion | GITHUB-05 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409                    | github_05_test.exs | no             |
| GITHUB-05 | cross:auth.missing_grant             | GITHUB-05 cross:auth.missing_grant a GitHub sync token can't read the connection                               | github_05_test.exs | no             |
| GITHUB-05 | scen:instance.feature_off            | GITHUB-05 scen:instance.feature_off the instance says GitHub sync isn't offered                                | github_05_test.exs | no             |
| GITHUB-06 | story                                | GITHUB-06 story an admin reconnects a project without disconnecting it                                         | github_06_test.exs | no             |
| GITHUB-06 | req:1                                | GITHUB-06 req:1 reconnecting keeps the repo and branch and replaces the deploy setup in the repo               | github_06_test.exs | no             |
| GITHUB-06 | cross:role.none                      | GITHUB-06 cross:role.none a non-collaborator can't reconnect the project                                       | github_06_test.exs | no             |
| GITHUB-06 | cross:auth.mfa_missing               | GITHUB-06 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused                 | github_06_test.exs | no             |
| GITHUB-06 | cross:project.scheduled_for_deletion | GITHUB-06 cross:project.scheduled_for_deletion a project scheduled for deletion can't be reconnected           | github_06_test.exs | no             |
| GITHUB-06 | cross:auth.missing_grant             | GITHUB-06 cross:auth.missing_grant a GitHub sync token can't reconnect the project                             | github_06_test.exs | no             |
| GITHUB-07 | story                                | GITHUB-07 story an admin disconnects a project from GitHub                                                     | github_07_test.exs | no             |
| GITHUB-07 | req:1                                | GITHUB-07 req:1 disconnecting removes the deploy setup from the repo                                           | github_07_test.exs | no             |
| GITHUB-07 | cross:role.none                      | GITHUB-07 cross:role.none a non-collaborator can't disconnect the project                                      | github_07_test.exs | no             |
| GITHUB-07 | cross:auth.mfa_missing               | GITHUB-07 cross:auth.mfa_missing an admin without MFA on a project that requires it is refused                 | github_07_test.exs | no             |
| GITHUB-07 | cross:project.scheduled_for_deletion | GITHUB-07 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409                    | github_07_test.exs | no             |
| GITHUB-07 | cross:auth.missing_grant             | GITHUB-07 cross:auth.missing_grant a GitHub sync token can't disconnect the project                            | github_07_test.exs | no             |

## Untestable lines

| Story     | Line                                                | Why                                                                                                                                                                                                                                                                        |
| --------- | --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| GITHUB-05 | req:1 "Shows when it last synced in each direction" | The spec's repo connection object has no last-sync fields, only `inserted_at` and `updated_at`. The implementation note says the last pull and deploy runs from `get_sync_status/1` are something "the spec doesn't show". No route in the spec could make this line true. |
| GITHUB-04 | cross:auth.mfa_missing                              | The actor is the repository, using a GitHub sync token. The spec says nothing about MFA for sync tokens (they aren't a person and can't set MFA up), so there's no stated outcome to check.                                                                                |

## Ambiguous spec readings chosen

1. **role.none answers 403, not 404.** The cross-cutting scenario says "the
   project is not found", but `errors.md` "Who hears 404" gives 404 for a
   project id only to superusers and the service account; everyone else hears
   403 `forbidden`. The checks expect 403 `forbidden` for a non-member's PAT.
2. **auth.mfa_missing answers 403 `forbidden`.** The scenario says the actor "is
   sent to set up MFA". Over the API, `errors.md` and `projects.md` say a member
   who hasn't set up required MFA gets 403 `forbidden`.
3. **project.scheduled_for_deletion answers 409 `scheduled_for_deletion`**
   (order of checks, step 4), not 404, despite the cross-cutting text "the
   project is not found". The caller in each check has permission, so step 3
   passes.
4. **auth.missing_grant uses the GitHub sync token.** The repo connection routes
   take personal access tokens, which carry no grants. The token that lacks a
   grant on these routes is the connection's own GitHub sync token:
   `authentication.md` says any `/api` route but provisioning answers it 403
   `insufficient_scope`. For GITHUB-04 (provisioning, where the sync token has
   the grant) the check uses a service account token with only `users:read`,
   which `provisioning.md` says hears 403 `insufficient_scope`.
5. **GITHUB-02 "save a workflow and push it to GitHub"** has no single route.
   The check saves with `PATCH /api/projects/:project_id/workflows/:id` (200,
   Public) and then pushes with `POST .../repo_connection/syncs` (202, with a
   GitHub dispatch). It does not require the save itself to push.
6. **instance.feature_off "Not offered".** The spec doesn't say what the repo
   connection routes answer when GitHub isn't configured. GITHUB-05's check only
   asserts `GET /api/instance` reports `github_sync: false` and
   `github_connect_url: null`. GITHUB-01's check asserts that too, plus that
   `PUT .../repo_connection` doesn't answer 2xx and saves no connection. It
   doesn't fix a status code. Feature off is simulated by emptying the
   `:github_app` config, which is what `VersionControl.github_enabled?/0` reads;
   these two checks are `async: false`.
7. **GITHUB-01 req:2 "first sync pushes the project or imports the repo"** is
   read through `sync_direction`: `pull` must start a GitHub Action dispatch
   (the project is pushed now), `deploy` (with `config_path`) must not.
8. **Deploy setup written / removed** is judged from GitHub requests, not a
   fixed call sequence: connecting or reconnecting must write an Actions secret
   (`PUT .../actions/secrets/...`) and a file under `.github/workflows`
   (contents API or a git tree); disconnecting must delete an Actions secret and
   the deploy workflow file. The spec says disconnect answers 204 even if GitHub
   fails, but with the fake GitHub up, the removal is expected to happen.
9. **GITHUB-05 healthy repo** expects `verified: true` and `problems: []` when
   GitHub has every file and the secret.
10. **Reconnect** is a `PUT` on a project that already has a connection, with
    the same repo, branch and installation. The checks expect 200 and the same
    connection id (replace, not remove-and-create), per "answers 201 when it
    creates and 200 when it replaces".
11. GITHUB-02 and GITHUB-03 send `commit_message`, and GITHUB-03 also sends an
    empty body once, since the spec makes the field optional.
