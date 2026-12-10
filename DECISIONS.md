# Decisions: GitHub area

Choices that apply to every story below:

- Version. The spec writes these routes as
  `/api/projects/:project_id/repo_connection...`. The repo's rules say `/api` is
  v2 and frozen and that a new response shape (a
  `{"data": {"type", "id", "attributes"}}` resource document) goes under
  `/api/v3`. The repo already maps spec routes such as `/api/me` to
  `/api/v3/me`, so I built every route under `/api/v3` only. Options seen: v2
  only, both, v3 only. Chose v3 only.
- Policy. A new `Lightning.Policies.RepoConnections` (`:see_repo_connection`,
  `:write_repo_connection`, `:sync_repo_connection`), all under the
  `projects:write` grant. The rules copy the app's `ProjectUsers` rules
  (`:access_project`, `:write_github_connection`, `:initiate_github_sync`).
- Service account. The spec says "Tokens: personal access token" on all four
  routes. The service account holds every project role, so the policy refuses it
  explicitly, and the controller refuses it before looking the project up, so it
  gets 403 `forbidden` even for an unknown project id (the part of the rule that
  needs no record goes first). API.md marks the routes "Not open to the service
  account".
- GitHub sync token. It holds only `projects:provision`, so it gets 403
  `insufficient_scope` on all four routes. It's only used for deploying
  (GITHUB-04).
- `instance.feature_off`. When the instance has no GitHub App configured
  (`VersionControl.github_enabled?/0`), every route answers 501
  `not_implemented`, an existing code ("not available on this instance"). I
  check this after permission, so a caller with no standing still gets 403.
  Options: before permission (it tells strangers about instance config, which
  isn't secret), after permission, or hiding the routes. Chose after permission
  so the order matches every other refusal.
- Order of checks follows `spec/errors.md`: grant, then permission (standing,
  role, MFA), then project scheduled for deletion (409), then the GitHub feature
  check (501), then the connection lookup (404), then the body (400/422), then
  the plan limit (402), then GitHub (503).
- GitHub failures. Any GitHub refusal or timeout during a write is 503
  `service_unavailable` (spec). A plan limit is 402 `exceeds_limit`.
- Pre-existing bug fixed. `GithubClient.build_installation_client/1` crashed
  with a `CaseClauseError` when GitHub's token endpoint answered any status
  other than 201/401/403/404, such as a 503. It now returns
  `{:error, %Tesla.Env{}}`. Without this, "GitHub unreachable doesn't fail the
  read" couldn't be true.

## GITHUB-01 Admin can connect a project to a GitHub repository and branch

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 201 created, with the connection document
  - 403 `forbidden`: no standing, a role below admin, unmet project MFA, the
    service account, or a caller who hasn't connected their GitHub account
  - 403 `insufficient_scope`: the GitHub sync token
  - 404 `not_found` / 400 `invalid_parameter` (path `project_id`): an unknown or
    malformed project id, only to a superuser
  - 409 `scheduled_for_deletion`
  - 400 `malformed`: a body that isn't a JSON object
  - 422 `invalid`: entries `required` (`#/data/attributes/repo`, `branch`,
    `github_installation_id`; `config_path` when `sync_direction` is `deploy`),
    `unknown_key`, `type`, `tree_branch_conflict` at `#/data/attributes/branch`,
    `format`/`not_allowed` on `config_path`
  - 402 `exceeds_limit`: the plan doesn't include GitHub sync
  - 501 `not_implemented`: GitHub not configured on the instance
  - 503 `service_unavailable`: GitHub refused or didn't answer; nothing is saved
- Request fields:
  `{"data": {"type": "repo_connections", "attributes": {github_installation_id, repo, branch, sync_direction?, config_path?}}}`.
  `sync_direction` is `pull` (default: push the project to the repo now) or
  `deploy` (the repo is the source; no sync is started).
- Response fields: `data.type` `repo_connections`, `data.id`, `data.attributes`
  {`repo`, `branch`, `github_installation_id`, `config_path`, `verified`,
  `problems`, `last_synced_at`, `last_deployed_at`, `inserted_at`,
  `updated_at`}, `data.relationships` `{}`, `data.links.self`, `links.self`.
- Migrations: none for this story (see GITHUB-05).
- Authorisation: `RepoConnections :write_repo_connection` (owner or admin),
  `projects:write`, through `AuthorizeAction` and `Target.project/3`.
- Requirements:
  - "Adds the deploy setup to the repo":
    `VersionControl.create_github_connection/2` writes `openfn-pull.yml`, the
    deploy workflow, the config and the API secret with the caller's GitHub
    token. Tested by watching the stubbed GitHub calls.
  - "Choose whether the first sync pushes the project or imports the repo":
    `sync_direction`. Tested: `pull` dispatches the pull workflow and sets
    `last_synced_at`; `deploy` doesn't.
  - "A branch can connect to only one project in a sandbox tree": 422
    `tree_branch_conflict`. Both the changeset check and the race
    (`:branch_used_in_project_tree`) map to the same entry.
  - Scenario `project.sandbox`: connecting a sandbox creates a row for the
    sandbox only. Tested.
  - Scenario `instance.feature_off`: 501. Tested.
- Unsure about:
  - A caller who hasn't connected GitHub: the spec makes it a precondition of
    the token but names no error. Options: 403 `forbidden`, 422 with an
    entry, 409. Chose 403 `forbidden`, as for a token kind the route isn't open
    to. It comes after the body is read, so a malformed body is still 400. The
    sentinel sweep requires that order.
  - The export pre-flight's plain-string error (workflow or job names collide).
    The spec doesn't list it. Chose 422 `invalid` with no entries, since the
    problem is the project, not GitHub. A better answer would name the clash.
  - `accept: true` (the app's "tick the box") is set by the route, as the spec's
    implementation note says.
  - The PUT response runs the repo check again, which means extra GitHub calls,
    so the response shows the same `verified`/`problems` as a GET.
  - No `sync_version` (v2 CLI workspace) field. The spec has no way to choose
    it, so new connections are legacy (v1).
  - A race between two first connects that both reach the `project_id` unique
    constraint isn't handled specially. It would come back as a 422 with an
    entry at `#/data/attributes/project_id`. Not tested.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done (by composition; no new route)
- Routes:
  - PATCH /api/projects/:project_id/workflows/:id (existing)
  - POST /api/v3/projects/:project_id/repo_connection/syncs
- Status codes: as each route. See GITHUB-03 for the sync.
- Request fields: the workflow PATCH as today, then the optional
  `commit_message` on the sync.
- Response fields: as each route.
- Migrations: none
- Authorisation: `ProjectUsers :edit_workflow` for the save, then
  `RepoConnections :sync_repo_connection` (editor and up).
- Unsure about: the spec's register maps the app's `save_and_sync` to "update
  the workflow, then POST .../syncs", so I added no combined route. Options: a
  combined `POST .../workflows/:id/syncs`, a `sync: true` flag on the workflow
  PATCH, or composition. Chose composition because the spec says so. A test
  saves a workflow with PATCH and then syncs it. The sync pushes the latest
  version of every workflow, not only the saved one, as the app's save-and-sync
  does.

## GITHUB-03 Editor can sync the whole project to GitHub on demand

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/repo_connection/syncs
- Status codes:
  - 202 with no body once the GitHub Action is dispatched
  - 403 `forbidden` (no standing, viewer, unmet MFA, service account), 403
    `insufficient_scope` (GitHub sync token)
  - 404 `not_found`: the project has no connection (or the project is unknown,
    to a superuser); 400 `invalid_parameter` for a malformed project id, to a
    superuser
  - 409 `scheduled_for_deletion`
  - 400 `malformed`: a body that isn't a JSON object
  - 422 `invalid`: `unknown_key`, or `type` at `#/commit_message`
  - 402 `exceeds_limit`, 501 `not_implemented`, 503 `service_unavailable`
- Request fields: optional flat `{"commit_message": "..."}`. Defaults to "user
  <email> initiated a sync from Lightning", as the app sends.
- Response fields: none
- Migrations: uses `last_synced_at` (GITHUB-05)
- Authorisation: `RepoConnections :sync_repo_connection`: owner, admin, editor,
  or a support user with no membership row on a project that allows support
  access, as the app's `:initiate_github_sync` allows.
- Unsure about:
  - Body shape. This is an action, not a resource, so I used a flat object as
    the spec shows, not a `data` resource document. That doesn't fit v3's
    resource-document reader.
  - A sync records `last_synced_at` when the dispatch succeeds, not when the
    Action finishes on GitHub. Lightning can't see the finish without polling.
  - With a JSON-array body on a project with no connection, the answer is 404
    before 400, by the spec's order of checks. I added this case to
    `sentinel_sweep_test.exs`'s expectations.

## GITHUB-04 Repository can deploy changes back to its project

- Status: done
- Routes:
  - POST /api/provision (existing), with the connection's GitHub sync token
- Status codes: as the existing route: 201 on success, 403 `forbidden` for any
  project but its own
- Request fields: the provisioning document, unchanged
- Response fields: unchanged
- Migrations: `project_repo_connections.last_deployed_at` (utc_datetime_usec,
  null)
- Authorisation: unchanged: `Provisioning :provision_project` with
  `projects:provision`; `Scope.fetch/2` refuses a repo connection on any other
  project.
- Unsure about: the deploy path already existed. The only new thing is that a
  successful deploy made with a repo connection's token sets `last_deployed_at`.
  A person's deploy doesn't, even on a connected project, because it didn't come
  from the repo. The timestamp is written after the import commits, outside its
  transaction. If that write fails, the deploy still succeeds and the time isn't
  updated.

## GITHUB-05 Viewer can see whether a project's GitHub sync is healthy

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 200 with the connection document
  - 403 `forbidden` (no standing, unmet MFA, service account), 403
    `insufficient_scope` (GitHub sync token)
  - 404 `not_found`: no connection (or an unknown project, to a superuser); 400
    `invalid_parameter` for a malformed project id, to a superuser
  - 409 `scheduled_for_deletion`, 501 `not_implemented`
- Request fields: none
- Response fields: as GITHUB-01. `verified` is `problems == []`. `problems`
  lists everything missing, not just the first thing: `missing_pull_yml`,
  `missing_deploy_yml`, `missing_config`, `missing_api_secret`, and a new
  `github_unreachable` when GitHub can't be reached or the installation can't
  see the repo. `last_synced_at` is when Lightning last started a sync to the
  branch. `last_deployed_at` is when the branch last deployed to the project.
  Both are `null` until it first happens.
- Migrations: `project_repo_connections.last_synced_at` and `last_deployed_at`,
  both utc_datetime_usec, nullable
  (`20261210010000_add_sync_times_to_repo_connections`).
- Authorisation: `RepoConnections :see_repo_connection`: any role, or a support
  user on a project that allows support access.
- Requirement "Shows when it last synced in each direction": the two timestamps
  above.
- Scenario `instance.feature_off`: 501. Tested.
- Unsure about:
  - Where the "last synced" times come from. Options: store them in Lightning
    (chosen); read GitHub's workflow runs as `get_sync_status/1` does for v2
    connections (live, but costs GitHub calls on every read and only works for
    v2); or read audit events. Storing them is cheap and works for v1. But it
    records when Lightning started a sync, not whether the GitHub Action
    succeeded.
  - `github_unreachable` is a new value in `problems`. The spec says "problems
    says why" but lists no value for an unreachable GitHub.
  - The check is new (`VersionControl.check_repo_connection/1`) and doesn't
    reuse `verify_github_connection/1`, which stops at the first missing thing.
    Both now exist.

## GITHUB-06 Admin can reconnect a project to GitHub without disconnecting it

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/repo_connection (when a connection exists)
- Status codes:
  - 200 with the connection document
  - 422 `invalid` with `not_allowed` at `#/data/attributes/repo`, `branch` or
    `github_installation_id` when the body names a different value
  - 409 `concurrent_edit` when the connection is removed mid-write
  - otherwise as GITHUB-01
- Request fields: as GITHUB-01. Every attribute is optional on a reconnect.
  `sync_direction` picks whether to push the project again.
- Response fields: as GITHUB-01
- Migrations: none
- Authorisation: `RepoConnections :write_repo_connection` (owner or admin)
- Requirement "Keeps the repo and branch and replaces the deploy setup in the
  repo": `VersionControl.reconfigure_github_connection/3` rewrites the pull
  workflow, the secret, the deploy workflow and the config, and keeps the row
  (same id). Tested.
- Unsure about: the spec says a PUT "creates the connection, or replaces it",
  but the context can't change repo, branch or installation on a reconnect.
  Options: remove and create again (loses the id and the token, and isn't atomic
  with GitHub), or refuse a change. Chose to refuse with `not_allowed`, telling
  the caller to disconnect first. That matches the story's "keeps the repo and
  branch".

## GITHUB-07 Admin can disconnect a project from GitHub

- Status: done
- Routes:
  - DELETE /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 204 with no body, even when GitHub can't be reached
  - 403 `forbidden` (no standing, editor or viewer, unmet MFA, service account),
    403 `insufficient_scope`
  - 404 `not_found`: no connection; 400 `invalid_parameter` / 404 for the
    project to a superuser only
  - 409 `scheduled_for_deletion`; 409 `concurrent_edit` when another request
    removed it mid-write
  - 501 `not_implemented`
- Request fields: none
- Response fields: none
- Migrations: none. `remove_github_connection/3` now deletes with
  `stale_error_field: :id`, so a lost race comes back as an error, not a raise.
- Authorisation: `RepoConnections :write_repo_connection` (owner or admin)
- Requirement "Removes the deploy setup from the repo": deletes the deploy
  workflow file and the repo secret with the caller's GitHub token. Tested.
- Unsure about:
  - Whether to delete the project's files from the branch (`delete_files`). The
    app does by default, but the spec has no way to choose. Chose not to delete
    them: the requirement names only the deploy setup.
  - A caller with no GitHub account: the clean-up is skipped silently, as the
    context does today, and the answer is still 204. The spec accepts this
    ("check the repo if that matters").
  - The shared `openfn-pull.yml` stays on the default branch, as today.

## Cross-cutting scenarios

- `role.none`: 403 `forbidden` on every route, for an existing, unknown or
  malformed project id. Tested in `who_may_reach_it_test.exs`.
- `auth.mfa_missing`: 403 `forbidden` on every route. The API sends no "set up
  MFA" redirect, matching how the API answers this elsewhere. Tested.
- `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` to a permitted
  caller (spec order of checks), 403 to anyone else. The story map says "the
  project is not found". I followed the spec and repo rule (409) instead.
  Tested.
- `auth.missing_grant`: the GitHub sync token, which lacks `projects:write`,
  gets 403 `insufficient_scope` on every route. Tested. A service account
  without `projects:write` would get the same from `AuthorizeAction`, but it's
  refused anyway.

## Where I stopped

- All seven stories are built and tested. Unfinished or left out:
  - No `project_mfa_enforcement_test.exs` sweep entry for the new routes. Unmet
    MFA is covered in the route family's own table test.
  - No race test for two first connects colliding on the `project_id` unique
    constraint (see GITHUB-01).
  - The export pre-flight error maps to a bare 422 with no entries. It isn't
    tested through the route.
  - `last_synced_at` means "a sync was started", not "a sync finished".
  - There's no `PROVISIONING.md` or other prose doc beyond the four `API.md`
    rows.
  - Tests stub GitHub by URL (`GithubHelpers.stub_github_api/1`), not with an
    exact call sequence, so they check what reached GitHub, not the order.

## Test run

- `mix test test/lightning_web/controllers/api/v3/repo_connections`: 37 tests, 0
  failures.
- `mix test test/lightning_web/api test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning/version_control_test.exs test/lightning/version_control test/lightning_web/controllers/api/provisioning test/lightning/policies test/lightning_web/live/project_live/github_sync_component_test.exs test/lightning_web/controllers/api/collection_controller_test.exs`:
  504 tests, 0 failures.
- `mix test test/lightning_web/live/project_live/github_sync_ui_test.exs test/lightning_web/channels/workflow_channel_test.exs`:
  305 tests, 0 failures.
- `MIX_ENV=test mix compile --warnings-as-errors`: clean. `mix credo --strict`
  on the changed files: no issues.
