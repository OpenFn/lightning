# Decisions: area ADMIN (administering the instance)

Base commit 4103af7fadf64609f262cfd40ed23d3576b35f47, spec commit
cd7628a24bd63ed418c1f43dadab5197cdb7548f. New tests are under
`test/lightning_web/controllers/api/admin/`.

Two choices run through every story:

- **Superusers' personal access tokens.** The stories are all "Superuser can…",
  but at the base commit `/api/users` refused every personal access token, a
  superuser's included, and a superuser saw only their own projects. I opened
  the admin routes to superusers' personal access tokens, as the spec's "planned
  additional scope" describes. Where a route already existed, I changed the
  tests that pinned the old refusal rather than adding parallel ones, and say so
  per story.
- **`administer_project` / `administer_collections`.** Rather than giving
  superusers every project role (which would change what they see in the app's
  project pages), I added an action each to `ProjectUsers` and `Collections`
  that is true for superusers and the service account, and let the API routes
  accept "the member's action OR the administer action". `Target.project/3` now
  takes a list of permissions: any one is enough, and the most telling refusal
  (a missing grant or a project being deleted beats a plain 403) answers.

## ADMIN-01 Superuser can list and search users

- Status: done
- Routes:
  - GET /api/users
  - GET /api/users/:id
- Status codes: 200; 400 `invalid_parameter` for an `email` or `q` that isn't a
  string; 401 for no/bad token; 403 `forbidden` to a person who isn't a
  superuser; 403 `insufficient_scope` (naming `users:read`) to a service account
  without it; 404 `not_found` / 400 `invalid_parameter` for an unknown /
  malformed id (superuser and service account).
- Request fields: query `email` (exact, any case), `q` (new: case-insensitive
  substring of first name, last name, email or role; LIKE wildcards matched
  literally), `page`, `page_size`.
- Response fields: `data[]` of
  `{type: "users", id, attributes: {email, first_name, last_name, role, support_user, disabled, scheduled_deletion}, links: {self}}`,
  plus `links`. `support_user`, `disabled`, `scheduled_deletion` are new.
- Migrations: none
- Authorisation: `Lightning.Policies.Users` `:read_users` via
  `Decision.instance/4` with grant `users:read`; rule is now `Scope.operator?/1`
  or `instance_role == :superuser`.
- Unsure about:
  - Whether to open the users API to superuser PATs at all (spec: "planned").
    Options: keep service-account-only and say the story is service-account
    only, or open it. Chose to open it because every story names the superuser.
    Changed the existing `who_may_reach_it_test.exs` (users) and
    `user_permissions_test.exs` that asserted the superuser 403.
  - `sort` (planned in spec) not built: time.
  - The service account (operator) remains the only caller that the spec's "who
    hears 404" table names for users; superusers now hear 404/400 too, since
    they pass permission.

## ADMIN-02 Superuser can create a user

- Status: done
- Routes:
  - POST /api/users
- Status codes: 201; 400 `malformed`; 403 `forbidden` (non-superuser person) /
  `insufficient_scope` (`users:write`); 422 `invalid` (`taken` at `#/email`,
  `unknown_key`, field errors).
- Request fields: `email`, `password`, `first_name`, `last_name`, `role`,
  `confirmed` (unchanged).
- Response fields: the user object as in ADMIN-01.
- Migrations: none
- Authorisation: `Users` `:write_users`, grant `users:write`, superuser or
  service account.
- Unsure about:
  - "New user is emailed (app only)": read as "the app emails, the API does
    not". The spec says "Lightning doesn't email users it creates", so the API
    sends nothing; the test asserts no email is sent.

## ADMIN-03 Superuser can edit a user

- Status: done
- Routes:
  - PATCH /api/users/:id
- Status codes: 200; 400 `malformed` / `invalid_parameter` (path id); 403 as
  above; 404; 409 `concurrent_edit`; 422 `invalid` (`unknown_key` etc.).
- Request fields: `first_name`, `last_name`, `role`, `password`, `confirmed`,
  and new `support_user`.
- Response fields: the user object.
- Migrations: none
- Authorisation: `Users` `:write_users`.
- Unsure about:
  - The spec plans `support_user` and `disabled` together. I took only
    `support_user` (the requirement line) and left `disabled` refused as
    `unknown_key`, because an existing test pins that and disabling has its own
    sign-out rules I didn't have time to test.
  - Changing `support_user` already signs the user out (existing
    `revoke_contexts`), and is audited by the existing `user_updated` event.

## ADMIN-04 Superuser can delete a user

- Status: done
- Routes:
  - DELETE /api/users/:id
  - DELETE /api/users/:id/scheduled_deletion
- Status codes: DELETE 204; 409 `scheduled_for_deletion` when already scheduled;
  422 `invalid` with a `not_allowed` entry at `path: "id"` for a superuser;
  404/400 for unknown/malformed id; 403 `forbidden` / `insufficient_scope`
  (`users:write`). Cancel: 200 with the user; 404 when not scheduled.
- Request fields: none
- Response fields: none (204); cancel answers the user object.
- Migrations: none
- Authorisation: `Users` `:write_users` (grant `users:write`), superuser or
  service account.
- Unsure about:
  - Audit: `Accounts.schedule_user_deletion/3` now takes an optional actor and
    records a `user` `updated` event (scheduled_deletion and disabled). Cancel
    uses a new `Accounts.cancel_user_deletion/2` that records the same kind of
    event. Options were a new `deletion_scheduled` event name; I reused
    `updated` since `Accounts.Audit` already records those fields.
  - The email passed to `schedule_user_deletion` is the user's own, as the
    spec's implementation note says.

## ADMIN-05 Superuser can list all projects on the instance

- Status: done
- Routes:
  - GET /api/projects (and /api/v3/projects, which shares the context call)
- Status codes: 200; 403 `insufficient_scope` (`projects:write`) for a service
  account without it.
- Request fields: `page`, `page_size` (v3 also `include`).
- Response fields: unchanged project entries.
- Migrations: none
- Authorisation: `Projects.paginate_projects_for/3` lists every project for a
  scope whose `instance_role` is `:superuser` (`listable_project_ids/1`), as it
  already did for the operator.
- Unsure about:
  - The spec's planned scope also adds sandboxes, scheduled-for-deletion
    projects, `q`, `inserted_at` and `owner` for superusers and the service
    account. Not built: it changes the service account's existing answer and the
    v2 shape. Superusers get exactly what the service account gets today.
  - `include=` on a project the superuser isn't a member of stays unloaded
    (`access_project` is unchanged).
  - Changed the existing `reading_test.exs` test "lists only the projects a
    superuser belongs to".

## ADMIN-06 Superuser can create a project for other users

- Status: done (already true at the base commit; tests added)
- Routes:
  - PUT /api/projects/:id
- Status codes: 201 create, 200 replace; 403; 409 `scheduled_for_deletion`; 422
  `invalid` (`not_found`/`duplicate` member entries); 402 `exceeds_limit`.
- Request fields: `name`, `description`, `members[] {email, role}`, `notify`,
  `id`.
- Response fields: the project.
- Migrations: none
- Authorisation: `Provisioning` `:create_project` (superuser or service account,
  `projects:write`).
- Unsure about: nothing new; added tests for a superuser and the service account
  creating a project owned by someone else.

## ADMIN-07 Superuser can edit any project from instance settings

- Status: done
- Routes:
  - GET /api/projects/:id
  - PUT /api/projects/:id
- Status codes: 200; 403 to non-members who aren't superusers; 404/400 to
  superusers and the service account; 409 `scheduled_for_deletion`; 422.
- Request fields: as ADMIN-06 (only name and description apply on replace).
- Response fields: the project.
- Migrations: none
- Authorisation:
  `[{:project_users, :edit_project}, {:project_users, :administer_project}]`
  (and `access_project`/`administer_project` for GET). `administer_project` is
  true for `instance_role` `:superuser` or `:operator`.
- Unsure about:
  - The instance settings form in the app can also change retention, MFA
    requirement and so on; the spec puts those on separate `/data_retention`,
    `/mfa_requirement` routes, which I didn't build. Only name and description
    are editable here.
  - Changed the existing project `who_may_reach_it_test.exs` row that refused a
    non-member superuser.

## ADMIN-08 Superuser can schedule any project for deletion

- Status: partial
- Routes:
  - DELETE /api/projects/:id
  - DELETE /api/projects/:id/scheduled_deletion
- Status codes: DELETE 204; 409 `scheduled_for_deletion` when already scheduled;
  403 `forbidden` (not owner/superuser/service account); 404/400 to superusers
  and the service account. Cancel: 200 with the project; 404 when not scheduled
  or unknown; 403 to anyone but a superuser or the service account (owners
  included).
- Request fields: none
- Response fields: none (204); cancel answers the project.
- Migrations: none
- Authorisation: DELETE:
  `[{:project_users, :delete_project}, {:project_users, :administer_project}]`,
  grant `projects:write`. Cancel: `administer_project`, asked as if the project
  were live (the one route that acts on a project being deleted), via new
  `Target.scope/2`.
- Unsure about:
  - "carried out at once": not built. The spec deliberately leaves immediate
    purges out (`notes/misfits.md#immediate-purges`): a retried DELETE must
    never turn a schedule into permanent loss. Options were a `?now=true` flag
    or `POST /api/projects/:id/purges`; I followed the spec and left it out, so
    this story is partial.
  - Audit: added `deletion_scheduled` and `deletion_cancelled` events to
    `Projects.Audit`. `Projects.schedule_project_deletion/2` takes an optional
    actor; new `Projects.cancel_project_deletion/2`.
  - Sandboxes: deleting a sandbox through this route uses the same project
    function, not `Sandboxes.schedule_sandbox_deletion/2`, and sandbox
    admins/root-owners aren't granted it. Not covered.
  - Triggers disabled at scheduling stay disabled after cancel, as in the app.

## ADMIN-09 Superuser can manage collections across all projects

- Status: done
- Routes:
  - GET /api/collections
  - GET /api/projects/:project_id/collections
  - GET /api/projects/:project_id/collections/:id
  - PUT /api/projects/:project_id/collections/:id
  - DELETE /api/projects/:project_id/collections/:id
- Status codes: lists 200; 400 `invalid_parameter` (entry `invalid` at parameter
  `sort`); 403 `forbidden` / `insufficient_scope` (`collections:write`). DELETE
  204; 404 for a collection not in the project; 400 for a malformed id; 409
  `scheduled_for_deletion` for a project being deleted. GET/PUT unchanged apart
  from superusers now being permitted.
- Request fields: lists take `sort` (`name`, `-name`, `byte_size_sum`,
  `-byte_size_sum`), `page`, `page_size`.
- Response fields: list entries `{id, project_id, name, byte_size_sum}`, plus
  `project_name` on `/api/collections`; `links`.
- Migrations: none
- Authorisation: `Collections` policy. `/api/collections` asks
  `:administer_collections` with a nil subject (`Decision.instance/4`, grant
  `collections:write`, superuser or operator). Project routes accept
  `:manage_collection` (owner/admin) or `:administer_collections`.
- Unsure about:
  - Moving a collection between projects (spec "planned") not built; still 409
    `id_taken`.
  - Responses here are flat objects (not `{type, id, attributes}`), following
    the existing collection GET/PUT shape rather than the users/projects shape.
  - New `Collections.delete_collection/2` takes the record and an actor and
    records a `deleted` audit event; the old `delete_collection/1` used by
    LiveViews is untouched.
  - Changed the existing collection `who may reach it` table: superuser moved
    from refused to permitted.

## ADMIN-10 Superuser can configure an external authentication provider

- Status: done
- Routes:
  - GET /api/auth_provider
  - PUT /api/auth_provider
  - DELETE /api/auth_provider
  - POST /api/auth_provider/tests (designed; not in the spec)
- Status codes: GET 200 / 404 when none; PUT 201 when setting one up, 200 when
  replacing; DELETE 204 / 404 when none; tests 200; 400 `malformed`; 403
  `forbidden` to anyone but a superuser (service account included, whatever its
  grants); 422 `invalid` with `discovery_failed` at `#/discovery_url`
  (unreachable, no authorization/token endpoint), `format` (name, plain-HTTP
  URL), `required`, `unknown_key`.
- Request fields: `name`, `discovery_url`, `client_id`, `client_secret`
  (required when setting up; left out keeps the stored one).
- Response fields:
  `data: {name, discovery_url, client_id, redirect_uri, inserted_at, updated_at}`.
  Never `client_secret`. The test route answers the same shape with the
  timestamps of the stored provider, or `null`.
- Migrations: none
- Authorisation: `Users` `:manage_auth_provider`: true only when the scope's
  actor is a `%User{role: :superuser}`; no grant named.
- Unsure about:
  - "Configuration can be tested before saving": the spec says the route has no
    way to check without saving. I designed `POST /api/auth_provider/tests`, a
    noun-plural sub-resource in the style of `merge_previews`/`syncs`, running
    exactly the checks `PUT` runs (form changeset, HTTPS discovery fetch,
    endpoints present) and saving nothing.
  - `redirect_uri` is built from `LightningWeb.Endpoint.url()` and
    `/authenticate/:name/callback`, per the spec, not from the page's editable
    redirect host.
  - `allow_unverified_email` isn't exposed (spec omits it).
  - No audit event for provider changes (the spec notes there isn't one today);
    not added for time.
  - A rename drops the old cached handler.

## ADMIN-11 Service account can exchange its assertion for an access token

- Status: done (already true at the base commit)
- Routes:
  - POST /api/oauth/token
  - GET /.well-known/oauth-authorization-server
- Status codes: 200; OAuth errors 400 `invalid_request` /
  `unsupported_grant_type` / `invalid_scope`, 401 `invalid_client`, 413.
- Request fields: form-encoded `grant_type`, `client_assertion_type`,
  `client_assertion`, `scope`, optional `client_id`.
- Response fields: `access_token`, `token_type`, `expires_in`, `scope`.
- Migrations: none
- Authorisation: RS256 assertion against `SERVICE_ACCOUNT_PUBLIC_KEY`.
- Unsure about:
  - Both requirement lines ("only the grants requested", "audited") are covered
    by existing tests in `token_exchange_controller_test.exs` ("grants only the
    scope asked for", "records each token it issues"). I added no new tests; I
    only added `audit:read` to the issued scopes (see ADMIN-14) and updated the
    metadata test.

## ADMIN-12 Superuser can refresh the adaptor catalogue

- Status: done
- Routes:
  - POST /api/adaptor_catalogue/refreshes (designed; not in the spec)
- Status codes: 202 with no body; 503 `service_unavailable` when the scheduler
  can't be reached; 403 `forbidden` to anyone but a superuser.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `Users` `:maintain_instance`, superuser PAT only.
- Unsure about:
  - Route shape: a `POST` creating a "refresh" sub-resource, like `syncs` on
    repo connections. 202 because `Lightning.Adaptors.refresh/0` only queues.
    Options were waiting with `await: true` and answering counts; queued matches
    the maintenance page.
  - Not open to the service account: no story scenario allows it and there is no
    fitting grant.

## ADMIN-13 Superuser can refresh adaptor icons

- Status: done
- Routes:
  - POST /api/adaptor_icons/refreshes (designed; not in the spec)
- Status codes: 200; 503 `service_unavailable` on failure or timeout; 403
  `forbidden` to anyone but a superuser.
- Request fields: none
- Response fields: `data: {updated, unchanged}`
- Migrations: none
- Authorisation: `Users` `:maintain_instance`.
- Unsure about:
  - It waits for the refresh (up to two minutes, as the maintenance page does).
    A long synchronous HTTP call; a 202 + status resource would be better but
    has no backing state.

## ADMIN-14 Superuser can review the instance audit trail

- Status: done
- Routes:
  - GET /api/audit_events
- Status codes: 200; 400 `invalid_parameter` with a `parameter` entry per bad
  filter (UUIDs, ISO 8601 dates); 403 `forbidden` to a person who isn't a
  superuser; 403 `insufficient_scope` (`audit:read`) to a service account
  without it.
- Request fields: `item_type`, `item_id`, `actor_id`, `event`, `inserted_after`,
  `inserted_before`, `page`, `page_size`.
- Response fields: `data[]` of
  `{type: "audit_events", id, attributes: {event, item_type, item_id, actor_type, actor_id, actor_display, changes: {before?, after}, metadata, inserted_at}, relationships: {}, links: {}}`,
  `links`, `meta` (`total_entries`, `total_pages`, `page_number`, `page_size`).
- Migrations: none
- Authorisation: `Users` `:read_audit_events`, `Decision.instance/4` with grant
  `audit:read`; superuser or operator. Added `audit:read` to
  `ServiceAccount.AccessToken` scopes (the spec's planned grant),
  `SERVICE_ACCOUNTS.md` and the metadata test.
- Unsure about:
  - `actor_display` as one string: `"Label (identifier)"`, or just the label
    when there is no identifier (deleted actors, GitHub, triggers).
  - Date filters are exclusive bounds.
  - New `Auditing.paginate_events/2` rather than changing `list_all/1`, which
    the LiveView uses.

## ADMIN-16 Superuser can see whether anonymous usage metrics are sent

- Status: done
- Routes:
  - GET /api/usage_tracking (designed; not in the spec)
- Status codes: 200; 403 `forbidden` to anyone but a superuser.
- Request fields: none
- Response fields: `data: {enabled, host, cleartext_uuids}`
- Migrations: none
- Authorisation: `Users` `:maintain_instance`.
- Unsure about:
  - Where it belongs. Options: a field on `GET /api/instance` (which takes no
    token, so it would tell anyone) or a superuser-only route. Chose a separate
    route so it stays superuser-only; read-only because the setting is an env
    var.

## Cross-cutting

- `role.none` / `project.scheduled_for_deletion`: project-scoped routes go
  through `Target` and `Decision`, so non-members get 403 and scheduled projects
  409 (or 404 where the spec says the project isn't found to non-superusers;
  Lightning answers 403 `forbidden`, the existing convention).
- `auth.mfa_missing`: inherited from `Decision.project/4` (403 `forbidden`); not
  separately tested for the new routes.
- `auth.missing_grant`: each token route names its grant (`users:read`,
  `users:write`, `projects:write`, `collections:write`, `audit:read`) and has a
  test. Superuser-only routes name no grant and refuse the service account with
  403 `forbidden`.
- `API.md` route table updated for every new route; the sentinel sweep test was
  taught the new routes.

## Where I stopped

- ADMIN-08 is partial on purpose: no immediate purge (spec misfit).
- Not built anywhere: user `sort`, user `disabled`, project list extras
  (sandboxes, scheduled, `q`, owner), collection moves, audit events for sign-in
  provider changes, sandbox-specific deletion rules for superusers.
- No `v3` versions of the new routes; they are on `/api` like their neighbours.
- `mix dialyzer` and `mix sobelow` not run (time). `mix credo --strict` on the
  changed lib files: no issues.
- Two tests in `test/lightning_web/collections/naming_test.exs` failed once with
  a unique-constraint collision on `collection_items` during a large parallel
  run and passed on rerun; they look flaky and unrelated to this work.

## Test run

New tests only:

```
mix test test/lightning_web/controllers/api/admin
48 tests, 0 failures
```

New tests plus the existing tests near the changes (all web tests, policies, and
the accounts, projects, collections, auditing and auth provider contexts):

```
mix test test/lightning_web test/lightning/policies test/lightning/accounts_test.exs \
  test/lightning/projects_test.exs test/lightning/collections_test.exs \
  test/lightning/auditing_test.exs test/lightning/auth_providers
3711 tests, 1 failure, 13 skipped
```

The one failure was `LightningWeb.AiAssistantChannelTest` "delegates to
handle_unsaved_job_message when job_id is provided but not found in DB", a
1000ms `assert_receive` timeout in a file this work doesn't touch. Run alone
(`mix test test/lightning_web/channels/ai_assistant_channel_test.exs`) it
passes: 153 tests, 0 failures. I take it for a timing flake under load. The full
suite (`mix test` with no path) was not run.
