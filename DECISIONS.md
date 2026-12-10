# Decisions: GitHub sync API

Decisions that apply to every story:

- Routes are under `/api/v3`, not `/api`. The spec writes
  `/api/projects/:project_id/repo_connection`, but the repo's rule is that
  `/api` is v2 and frozen and any new request or response shape (here a JSON:API
  resource document) goes under `/api/v3`. The path after the prefix is the
  spec's.
- One controller, `LightningWeb.API.RepoConnectionController`, with a v3 view
  `LightningWeb.API.V3.RepoConnectionJSON`, and a new policy
  `Lightning.Policies.GithubSync`.
- Every route needs the `projects:write` grant (the repo's write grant for
  project things). Every route refuses the service account with 403 `forbidden`,
  decided before the project is looked up, because the spec says each route
  takes a personal access token. A repo connection's own sync token holds only
  `projects:provision`, so it gets 403 `insufficient_scope`.
- Instance without a GitHub App configured (`VersionControl.github_enabled?/0`
  false): every route answers 501 `not_implemented`, checked after the token
  grant and before the project. The stories mark only GITHUB-01 and GITHUB-05
  "Not offered"; I applied it to all four routes for consistency.
- Project scheduled for deletion: 409 `scheduled_for_deletion` to callers the
  route admits, as `spec/errors.md` and the repo's `Decision` do. The feature
  map's cross-cutting line says "the project is not found"; I followed the spec,
  which calls itself the source of truth.
- Caller without standing, unknown project id or malformed project id: 403
  `forbidden`, identical bodies. A superuser who isn't a member gets 403 for a
  real project, 404 `not_found` for an unknown id and 400 `invalid_parameter`
  for a malformed one (instance-wide caller), as for every project route.
- MFA: a project requiring MFA refuses a member who hasn't set it up with 403
  `forbidden` (handled by `Decision`). I did not send them anywhere to set it
  up: the API has no redirect, so "sent to set up MFA" becomes the 403.
- GitHub calls failing: a bug in `GithubClient.build_installation_client/1`
  raised a `CaseClauseError` on any GitHub status it didn't list (such as a
  5xx). I added a clause that returns a `GithubError`, so the API answers 503 or
  reports `github_unreachable` instead of a 500.

## GITHUB-01 Admin can connect a project to a GitHub repository and branch

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 201 with the repo connection document when it connects (200 when it
    reconnects, see GITHUB-06)
  - 403 `forbidden`: viewer, editor, no standing, unmet MFA, service account, or
    a caller who hasn't connected their GitHub account
  - 403 `insufficient_scope`: token without `projects:write` (including a GitHub
    sync token)
  - 409 `scheduled_for_deletion`
  - 422 `invalid`: entries `required`, `format` (repo not `owner/name`),
    `not_allowed` (unknown `sync_direction`), `unknown_key`, `required` at
    `#/data/attributes/config_path` for `deploy` without one,
    `tree_branch_conflict` at `#/data/attributes/branch`
  - 402 `exceeds_limit`: plan doesn't include GitHub sync
  - 409 `export_conflict`: the project's workflow or job names collide in the
    export, so the first push would fail
  - 503 `service_unavailable`: GitHub refused or didn't answer; nothing saved
  - 501 `not_implemented`: GitHub not configured
- Request fields: `{"data": {"type": "repo_connections", "attributes": {...}}}`
  with `github_installation_id` (required), `repo` (required, `owner/name`),
  `branch` (required), `sync_direction` (`pull` or `deploy`, default `pull`),
  `config_path` (required for `deploy`)
- Response fields: `data.type` `repo_connections`, `data.id`, `data.attributes`:
  `repo`, `branch`, `github_installation_id`, `config_path`, `verified`,
  `problems`, `last_synced_at`, `last_deployed_at`, `inserted_at`, `updated_at`;
  `data.relationships` `{}`; `data.links.self`
- Migrations: `project_repo_connections` gains `last_synced_at` and
  `last_deployed_at` (both `utc_datetime_usec`, nullable)
- Authorisation: `Lightning.Policies.GithubSync` `:write_repo_connection`: owner
  or admin, `projects:write`, people only; then the caller must have a GitHub
  OAuth token stored
- Unsure about:
  - "Adds the deploy setup to the repo": done by the existing
    `VersionControl.create_github_connection/2` (pull.yml on the default branch,
    deploy.yml and config on the branch, repo secret).
  - "Choose whether the first sync pushes the project or imports the repo":
    `sync_direction`. `pull` pushes the project now (dispatches the pull
    Action); `deploy` pushes nothing and lets the repo's deploy Action import
    it. I kept the spec's field and values even though "pull" reads backwards
    from the user's side.
  - "A branch can connect to only one project in a sandbox tree": the existing
    changeset check and unique index; both answers (changeset error and the
    race's `:branch_used_in_project_tree`) become the same 422
    `tree_branch_conflict` entry.
  - Sandbox connects only the sandbox: the connection is made for the project in
    the path, nothing propagates to the parent. Tested.
  - No GitHub account connected: no code was specified. Options were 403
    `forbidden`, a 422 with no location, or letting GitHub fail as 503. I chose
    403 `forbidden`, since it's about the caller, not the body. A dedicated code
    would be clearer.
  - The export pre-flight's plain-string error: mapped to 409 `export_conflict`,
    which `Codes` already lists for exactly this ("two items export under the
    same key").
  - `accept: true` (the UI's tick box) is set by the route.
  - v2 (`sync_version`) connections can't be chosen through the API, as the spec
    says.
  - Response type name: the spec's `repo_connections`; the repo's own type names
    use hyphens (`project-memberships`). I followed the spec.
  - Response on connect calls GitHub again to check the repo for `verified` and
    `problems`.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done
- Routes:
  - PATCH /api/projects/:project_id/workflows/:id (existing, unchanged)
  - POST /api/v3/projects/:project_id/repo_connection/syncs
- Status codes: as each route; see GITHUB-03 for the sync
- Request fields: the workflow PATCH body, then `{"commit_message": "..."}`
- Response fields: the workflow, then 202 with no body
- Migrations: none beyond GITHUB-01's
- Authorisation: editor or above for both (`ProjectUsers :edit_workflow`;
  `GithubSync :sync_repo_connection`)
- Unsure about: the spec's register calls "save and sync" a misfit (an
  editor-channel action) and maps it to "update the workflow, then POST syncs".
  I built no combined route and tested the two calls in sequence. A combined
  route would avoid a save that succeeds while the push fails, but the spec
  deliberately doesn't have one.

## GITHUB-03 Editor can sync the whole project to GitHub on demand

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/repo_connection/syncs
- Status codes:
  - 202 with no body once the Action is dispatched
  - 400 `malformed`: body isn't a JSON object (checked before the connection
    lookup)
  - 403 `forbidden`: viewer, no standing, unmet MFA, service account
  - 403 `insufficient_scope`
  - 404 `not_found`: project has no connection
  - 409 `scheduled_for_deletion`
  - 409 `export_conflict`: names collide in the export
  - 409 `concurrent_edit`: connection removed during the request
  - 422 `invalid`: `unknown_key`, `type` (commit_message not a string),
    `too_long` (over 1000)
  - 402 `exceeds_limit`
  - 503 `service_unavailable`: GitHub refused or didn't answer
  - 501 `not_implemented`
- Request fields: `commit_message` (optional string). A flat object, not a
  resource document, because a sync isn't a record
- Response fields: none
- Migrations: sets `last_synced_at` on success
- Authorisation: `GithubSync :sync_repo_connection`: owner, admin, editor, or a
  support user with no membership row on a project allowing support access (as
  the app's `:initiate_github_sync`); `projects:write`; people only
- Unsure about:
  - Default commit message: the app's "user <email> initiated a sync from
    Lightning". An empty string is treated as absent and gets the default.
  - `last_synced_at` records when Lightning dispatched the Action, not when the
    commit landed; Lightning doesn't hear back from the Action.
  - No audit event, as today.

## GITHUB-04 Repository can deploy changes back to its project

- Status: done
- Routes:
  - POST /api/provision (existing), with the connection's GitHub sync token
- Status codes: as the existing route; 201 on success; 403 `forbidden` for any
  project but its own; 403 `insufficient_scope` on every other route
- Request fields: the provisioning document
- Response fields: the provisioning response
- Migrations: sets `last_deployed_at` on the connection when a deploy made with
  its token succeeds
- Authorisation: the existing `Lightning.Policies.Provisioning` with the
  `projects:provision` grant the sync token holds, and `Scope.fetch/2` refusing
  it every other project
- Unsure about: this already worked; the new part is recording the time so
  GITHUB-05 can show it. A deploy by a person to a connected project isn't
  recorded as the repo's.

## GITHUB-05 Viewer can see whether a project's GitHub sync is healthy

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 200 with the repo connection document
  - 403 `forbidden`: no standing, unmet MFA, service account
  - 403 `insufficient_scope`
  - 404 `not_found`: no connection
  - 409 `scheduled_for_deletion`
  - 501 `not_implemented`: GitHub not configured ("Not offered")
- Request fields: none
- Response fields: as GITHUB-01, with `verified`, `problems`
  (`missing_pull_yml`, `missing_deploy_yml`, `missing_config`,
  `missing_api_secret`, or `github_unreachable`), `last_synced_at` (last sync to
  the branch), `last_deployed_at` (last deploy from the repo)
- Migrations: GITHUB-01's two columns
- Authorisation: `GithubSync :read_repo_connection`: any standing (viewer up, or
  support access); people only
- Unsure about:
  - `github_unreachable` isn't in the spec's list. The spec says GitHub being
    unreachable sets `verified: false` and "problems says why", so a value was
    needed; I added this one.
  - The existing check stops at the first missing thing, so `problems` holds at
    most one entry. Telling the missing files apart reads the check's message
    prefix.
  - "Last synced in each direction" uses times Lightning records itself. For v2
    connections `VersionControl.get_sync_status/1` could read the last Action
    runs from GitHub instead; I didn't use it because it only exists for v2 and
    costs more GitHub calls.

## GITHUB-06 Admin can reconnect a project to GitHub without disconnecting it

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/repo_connection (on a connected project)
- Status codes:
  - 200 with the repo connection document
  - 422 `invalid` with `not_allowed` entries at `repo`, `branch` or
    `github_installation_id` when they differ from the connection's
  - 409 `concurrent_edit`: connection removed during the request
  - otherwise as GITHUB-01
- Request fields: as GITHUB-01; `repo`, `branch` and `github_installation_id`
  must match the connection
- Response fields: as GITHUB-01
- Migrations: none beyond GITHUB-01's
- Authorisation: as GITHUB-01
- Unsure about:
  - The spec says PUT "creates or replaces" and the implementation note says a
    PUT that changes repo or branch "has to remove and create". The story says
    reconnect keeps the repo and branch. I refused changes to them (422
    `not_allowed`) instead of silently disconnecting and reconnecting elsewhere;
    moving a connection is disconnect then connect.
  - The body still requires `repo`, `branch` and `github_installation_id` on
    reconnect (a PUT sends the whole resource).
  - Reconnect writes no audit event unless a v2 workspace path moves, as today.
  - A connect that races another connect for the same project reruns and
    reconnects the winner's connection (200).

## GITHUB-07 Admin can disconnect a project from GitHub

- Status: done
- Routes:
  - DELETE /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 204 with no body, even if GitHub couldn't be reached
  - 403 `forbidden`: viewer, editor, no standing, unmet MFA, service account
  - 403 `insufficient_scope`
  - 404 `not_found`: no connection
  - 409 `scheduled_for_deletion`
  - 409 `concurrent_edit`: another request removed it first
  - 501 `not_implemented`
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `GithubSync :write_repo_connection` (owner or admin, people
  only)
- Unsure about:
  - "Removes the deploy setup from the repo": deploy.yml, config and repo
    secret, via the existing `remove_github_connection/3`. I passed
    `delete_files: false`, so the project's own files on the branch stay; the
    spec has no way to choose and the requirement names only the deploy setup.
  - Clean-up is skipped silently when the caller has no GitHub account connected
    (existing behaviour); the connection is still removed. Unlike PUT, I didn't
    require a GitHub account here, so an admin can always disconnect.
  - Changed `remove_github_connection/3` to turn a stale delete into a changeset
    error rather than raising, so the route can answer 409.

## Where I stopped

All seven stories are built and tested. Not done:

- Dialyzer and sobelow weren't run (only compile with warnings as errors, format
  and `credo --strict` on the changed files).
- No `API.md` prose beyond the route table rows; no `CHANGELOG` entry.
- The LiveView's `delete-connection` handler still crashes on a stale delete (it
  matches `{:ok, _}`), as before.

## Test run

New tests: `mix test test/lightning_web/controllers/api/v3/repo_connection/`
gave 42 tests, 0 failures.

New tests together with the neighbouring ones (every API controller test, the
API guard sweeps for routes, codes, versions and docs, the MFA sweep, policies,
scope, auth, the version control context and the project settings LiveView):

`mix test test/lightning/version_control_test.exs test/lightning_web/controllers/api/provisioning test/lightning_web/api test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/policies test/lightning_web/live/project_live_test.exs test/lightning_web/auth_test.exs test/lightning/scope_test.exs test/lightning_web/controllers/api`

gave 1202 tests, 0 failures. The full suite wasn't run.
