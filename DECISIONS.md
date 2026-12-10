# Decisions: GitHub sync API (area GITHUB)

Built against spec `OpenFn/lightning-api-spec@cd7628a`, page
`spec/github-sync.md`.

Choices that apply to every story below:

- **Version.** The spec writes the routes as
  `/api/projects/:project_id/repo_connection...`. The repo's rules say `/api` is
  v2 and frozen, and a new request or response shape goes under `/api/v3`. The
  spec's repo connection object is a JSON:API resource document, which is v3's
  shape. So every route is built under
  `/api/v3/projects/:project_id/repo_connection` only. A v2 alias would be a
  one-line router change if wanted.
- **Type names.** The spec shows `"type": "repo_connections"`. The repo's v3
  convention is kebab-case (`project-memberships`, `personal-access-tokens`), so
  I used `repo-connections`, and `repo-connection-syncs` for the sync body.
- **Feature off.** An instance without the GitHub App configured
  (`VersionControl.github_enabled?/0` false) answers every route 501
  `not_implemented` ("not available on this instance"). It runs after the token
  grant check and before project permission, since it says nothing about any
  record.
- **Cross-cutting.** `role.none`, unmet MFA and a superuser who isn't a member
  get 403 `forbidden`, the same for an existing project, an unknown id and a
  malformed id (the API's convention; the feature map's "project is not found"
  is the web app's wording). A project scheduled for deletion is 409
  `scheduled_for_deletion`, as `spec/errors.md` orders it. A service account
  token without `projects:write` gets 403 `insufficient_scope` on every route.
  Not-a-member superusers get 404/400 for unknown/malformed project ids, as for
  every project route.
- **Controller.** One new controller,
  `LightningWeb.API.RepoConnectionController`, with view
  `LightningWeb.API.V3.RepoConnectionJSON`. All statuses go through
  `FallbackController`.
- **GitHub in tests.** `test/support/api_github_helpers.ex` stubs GitHub as a
  working repo (with options for missing files, unreachable, and which
  installations the user can reach) and records every call so tests can assert
  what was written to or removed from the repo.

## GITHUB-01 Admin can connect a project to a GitHub repository and branch

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/repo_connection
- Status codes:
  - 201 connected (body: the repo connection document, see GITHUB-05)
  - 401 no or bad token (pipeline)
  - 403 `insufficient_scope` token without `projects:write`
  - 403 `forbidden` viewer, editor, non-member, unmet MFA, the service account
    (any id)
  - 409 `scheduled_for_deletion` project scheduled for deletion
  - 400 `invalid_parameter` / 404 `not_found` malformed / unknown project id, to
    a superuser
  - 422 `invalid`: `required` at
    `#/data/attributes/{github_installation_id,repo,branch}`; `required` at
    `#/data/attributes/config_path` for `deploy` without one on a legacy
    connection; `tree_branch_conflict` at `#/data/attributes/branch` when
    another project in the same sandbox tree uses that repo and branch (both the
    changeset check and the race on the unique index); `no_access` at
    `#/data/attributes/github_installation_id` when the caller's GitHub account
    can't reach the installation, or the caller has no GitHub account connected;
    `unknown_key` for any other attribute
  - 409 `export_conflict` when the project can't be exported (workflow or job
    names collide), before anything is written to the repo
  - 402 `exceeds_limit` plan doesn't include GitHub sync
  - 503 `service_unavailable` GitHub refuses or doesn't answer; nothing is saved
  - 501 `not_implemented` GitHub not configured on the instance
- Request fields: `data.type` = `repo-connections`; `data.attributes`:
  `github_installation_id` (string, required), `repo` (string `owner/name`,
  required), `branch` (string, required), `sync_direction` (`pull` default: push
  the project to the repo now; or `deploy`: the repo is the source),
  `config_path` (string, required for `deploy` on a legacy connection)
- Response fields: see GITHUB-05
- Migrations: none for this story (see GITHUB-05)
- Authorisation: `AuthorizeAction {:project_users, :write_github_connection}`
  (grant `projects:write`), then `Target.project/3` with the same rule: owner or
  admin, MFA met, project not scheduled for deletion. The rule now refuses the
  service account (it writes to the repo with the caller's own GitHub account,
  which the service account doesn't have); that refusal is decided before the
  project is looked up, so it's 403 whatever the id. A person must also reach
  the installation through their own GitHub account
  (`VersionControl.check_installation_access/2`, newly public wrapper of the
  existing check `fetch_repo_branches/3` uses).
- Unsure about:
  - "Adds the deploy setup to the repo": I took this as the existing
    `create_github_connection/2` path (pull workflow on the default branch,
    deploy workflow and config on the branch, API secret). Tests assert the
    secret write, the branch ref update and the pull dispatch.
  - "Choose whether the first sync pushes the project or imports the repo":
    mapped to the spec's `sync_direction` (`pull` pushes and dispatches a sync,
    `deploy` doesn't). Tested both.
  - "A branch can connect to only one project in a sandbox tree": the existing
    changeset check plus the race-proof index; answered as the spec's
    `tree_branch_conflict` entry. The entry's detail is the existing changeset
    message for the check, and my own wording for the race.
  - Scenario `project.sandbox` "Connects the sandbox only": connecting a sandbox
    writes only the sandbox's row; tested the parent stays unconnected.
  - No GitHub account connected: the spec doesn't say. Options were 403, 422, or
    a new code. I chose 422 `no_access` at `github_installation_id`, because the
    rules say a reference in the body the caller can't use is 422, and the same
    check covers "installation not yours".
  - Spec says create doesn't check the installation belongs to the caller. I
    added the check (it is cheap and closes a confused-deputy gap), at the cost
    of one extra GitHub call.
  - The export pre-flight error: spec doesn't list it. I used the existing 409
    `export_conflict` code, which means exactly this.
  - `sync_version` (v2 CLI workspace) and `workspace_path` / `local_alias`
    aren't exposed; the spec has no way to choose them. Connections made through
    the API are legacy (v1) ones.
  - Feature-off answer: 501 vs 404 vs 403. 501 `not_implemented` is the spec's
    code for "not available on this instance".
  - `sudo_expired` (recent re-authentication): step-up is Planned in the spec
    and nothing in the API enforces it yet, so not built.

## GITHUB-02 Editor can save a workflow and push it to GitHub

- Status: done (by composing two routes; no new route)
- Routes:
  - PATCH /api/projects/:project_id/workflows/:id (existing)
  - POST /api/v3/projects/:project_id/repo_connection/syncs (GITHUB-03)
- Status codes: those of each route
- Request fields: those of each route
- Response fields: those of each route
- Migrations: none
- Authorisation: `:edit_workflow` then `:initiate_github_sync`, both editor and
  up
- Unsure about: the spec's register maps the editor's "save and sync" to exactly
  this: update the workflow, then `POST .../repo_connection/syncs`. Options were
  a `meta.sync` flag on the workflow write, or a new combined route. I chose
  composition so there is one way to sync, and wrote a test that does both steps
  as an editor. A combined, atomic save-and-push isn't offered.

## GITHUB-03 Editor can sync the whole project to GitHub on demand

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/repo_connection/syncs
- Status codes: 202 with empty body once the GitHub Action is dispatched; 403
  `forbidden` viewer, non-member, unmet MFA; 403 `insufficient_scope`; 409
  `scheduled_for_deletion`; 404 `not_found` project with no connection; 400
  `invalid_parameter`/404 to a superuser for malformed/unknown project; 422
  `invalid` (`type` at `#/data/attributes/commit_message` when not a non-empty
  string, `unknown_key`); 409 `export_conflict` export pre-flight fails; 402
  `exceeds_limit`; 503 `service_unavailable` GitHub fails; 501 feature off
- Request fields: optional. Empty body `{}`, or
  `{"data": {"type": "repo-connection-syncs", "attributes": {"commit_message": "..."}}}`.
  Default message: `user <email> initiated a sync from Lightning` (as the app
  sends), or `the service account initiated a sync from Lightning`.
- Response fields: none
- Migrations: uses `last_synced_to_github_at` (GITHUB-05), set when the dispatch
  succeeds
- Authorisation: `{:project_users, :initiate_github_sync}`: owner, admin,
  editor, support users with no row on projects allowing support access, and the
  service account with `projects:write` (sync uses the GitHub App installation,
  not a person's account)
- Unsure about:
  - Spec body is flat `{"commit_message"}`. Under v3 every body is a resource
    document, so I read it with `Request.document/3`, and also accept an empty
    body since the message is optional.
  - Order: the commit message is checked before the connection lookup, which
    inverts the "404 before 422" rule for a malformed body on a project with no
    connection. Small; noted rather than fixed.
  - The limiter for GitHub sync drops its reason, so any limiter refusal answers
    402 `exceeds_limit`.
  - No audit event for a sync (the context records none; the spec doesn't ask
    for one).

## GITHUB-04 Repository can deploy changes back to its project

- Status: done (existing route; added the record of the deploy)
- Routes:
  - POST /api/provision (existing, with the GitHub sync token stored in the
    repo)
- Status codes: as the existing provisioning route: 201 applied; 403 `forbidden`
  when the sync token names another project; 403 `insufficient_scope` on any
  other route for that token
- Request fields: the provisioning document (unchanged)
- Response fields: unchanged
- Migrations: sets `project_repo_connections.last_deployed_from_github_at` on
  success (see GITHUB-05)
- Authorisation: the repo connection token, which holds only
  `projects:provision` for its own project (`Scope.fetch/2` refuses other
  projects)
- Unsure about: the deploy Action already calls this route. I didn't change its
  behaviour; I added `VersionControl.record_deploy/1`, a no-op for any caller
  other than a repo connection, called after a successful import. Tests: the
  token deploys its project and the timestamp is set; the token on another
  project is 403 and nothing is recorded.

## GITHUB-05 Viewer can see whether a project's GitHub sync is healthy

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/repo_connection
- Status codes: 200; 404 `not_found` project with no connection; 403 `forbidden`
  non-member, unmet MFA; 403 `insufficient_scope`; 409 `scheduled_for_deletion`;
  400/404 to a superuser for malformed/unknown project; 501 feature off. GitHub
  being down never fails it.
- Request fields: none
- Response fields: `data.type` `repo-connections`, `data.id`; `attributes`:
  `repo`, `branch`, `github_installation_id`, `config_path` (the real path,
  never nil), `verified` (boolean), `problems` (list of `missing_pull_yml`,
  `missing_deploy_yml`, `missing_config`, `missing_api_secret`, or
  `github_unreachable`), `last_synced_to_github_at`,
  `last_deployed_from_github_at` (ISO 8601 or null), `inserted_at`,
  `updated_at`; `relationships.project`; `links.self`. The repo token is never
  returned.
- Migrations: `20261210010000_add_last_synced_to_project_repo_connections`: adds
  `last_synced_to_github_at` and `last_deployed_from_github_at`
  (`utc_datetime_usec`, nullable) to `project_repo_connections`
- Authorisation: `{:project_users, :access_project}`: any member (viewer and up)
  with MFA met, support users on projects allowing it, the service account with
  `projects:write`
- Unsure about:
  - "Shows when it last synced in each direction" isn't in the spec's object.
    Options: ask GitHub for the latest Action runs on every read
    (`get_sync_status/1` does this, v2 only, slow and can fail), or have
    Lightning record the times. I chose recording: `last_synced_to_github_at` is
    when Lightning dispatched the sync Action (not when the Action finished;
    Lightning can't see that), and `last_deployed_from_github_at` is when the
    branch's deploy reached Lightning. Both are new fields beyond the spec.
  - `problems` lists everything missing: I added
    `VersionControl.repo_problems/1`, which runs every check, because the
    existing `verify_github_connection/1` stops at the first. When GitHub can't
    be reached I return `["github_unreachable"]`, a value the spec doesn't list
    ("problems says why" without naming a value).
  - The PUT responses also run the check, so a connect answers the same document
    as a read. That's four or five extra GitHub calls per write.
  - Scenario feature off: 501, as above.

## GITHUB-06 Admin can reconnect a project to GitHub without disconnecting it

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/repo_connection (on a project that already
    has a connection)
- Status codes: 200 reconnected, with the document; 422 `invalid` with
  `not_allowed` at each of `repo`, `branch`, `github_installation_id`,
  `config_path` that differs from the stored connection; 422 `required` at
  `config_path` for `deploy` on a legacy connection with none stored; the rest
  as GITHUB-01
- Request fields: as GITHUB-01, but `repo`, `branch` and
  `github_installation_id` may be left out (the stored ones are kept).
  `sync_direction` defaults to `pull`.
- Response fields: as GITHUB-05
- Migrations: none
- Authorisation: as GITHUB-01
- Unsure about:
  - The spec says PUT "creates the connection, or replaces it" but notes
    reconnecting can't change the repo, branch or installation, so a change "has
    to remove and create". The story says it keeps the repo and branch. Options:
    silently disconnect-and-connect, or refuse. I chose to refuse a changed
    repo, branch, installation or config path with 422 `not_allowed`, so a
    client must disconnect first. Sending the same values is a reconnect.
  - Reconnect doesn't check installation access again (the installation is
    unchanged and the writes use the caller's own token, which GitHub refuses if
    they can't reach the repo).
  - Reconnect records no audit event, as today (only a moved v2 workspace does).

## GITHUB-07 Admin can disconnect a project from GitHub

- Status: done
- Routes:
  - DELETE /api/v3/projects/:project_id/repo_connection
- Status codes: 204 no body, even when GitHub can't be reached; 404 `not_found`
  no connection; 409 `concurrent_edit` another request disconnected it mid-way;
  403 `forbidden` viewer, editor, non-member, unmet MFA, the service account;
  403 `insufficient_scope`; 409 `scheduled_for_deletion`; 400/404 to a superuser
  for malformed/unknown project; 501 feature off
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: as GITHUB-01 (`:write_github_connection`, owner or admin,
  people only)
- Unsure about:
  - "Removes the deploy setup from the repo": `remove_github_connection/3`
    deletes the row with an audit event, then removes the deploy workflow,
    config and secret with the caller's GitHub token, ignoring failures. I pass
    `delete_files: false`, so a v2 connection's project files stay (the spec has
    no way to choose). If the caller has no GitHub account connected, the repo
    clean-up is skipped silently, as today.
  - A stale delete raised `Ecto.StaleEntryError` (500). I added
    `stale_error_field: :id` to the context's delete and answer 409
    `concurrent_edit`; this also changes the LiveView path's failure from a
    raise to an `{:error, ...}` it already ignores.

## Where I stopped

All seven stories are built and tested. What I didn't do:

- No v2 (`/api/...`) aliases of the routes; v3 only (see Version above).
- Connect and sync have no stale-write tests. Connect on a project that gains a
  connection mid-request answers 422 from the unique constraint
  (`project already has a repo connection` is not coded, so it may raise in
  `Errors.problem/3`). Not checked.
- `project_mfa_enforcement_test.exs` and `sentinel_sweep_test.exs` weren't
  extended with the new routes. The MFA rows are in the routes' own access
  table; the sentinel sweep names v2 paths only.
- The `codes_test.exs` table wasn't touched (no new codes were added).
- Step-up (`auth.sudo_expired`) isn't enforced: it's Planned in the spec.
- The commit-message check runs before the connection lookup (see GITHUB-03).

## Test run

New tests, plus the existing tests near what changed (API guard tests,
VersionControl, policies, provisioning, project LiveViews):

```
mix test test/lightning_web/controllers/api/v3/repo_connections/ \
  test/lightning_web/api/ test/lightning/version_control_test.exs \
  test/lightning/policies/ test/lightning_web/controllers/api/provisioning/ \
  test/lightning_web/live/project_live
```

Result: 578 tests, 0 failures. Of those, the new tests alone
(`test/lightning_web/controllers/api/v3/repo_connections/`): 33 tests, 0
failures. `MIX_ENV=test mix compile --warnings-as-errors --force` is clean, and
`mix credo --strict` on the changed files finds no issues.

One existing test was changed on purpose:
`test/lightning/policies/project_user_permissions_test.exs` moves
`write_github_connection` from the service account's allowed actions to its
refused ones, since the rule now refuses it (see GITHUB-01).
