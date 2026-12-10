# Decisions: area ADMIN (Administering the instance)

Built on `experiment/b-run1-admin` from `4103af7f`. The spec is
`OpenFn/lightning-api-spec` at `cd7628a2`. Every route is under `/api` (v2): the
repo's rules allow new endpoints and new response fields in v2, and the spec
gives these routes under `/api`.

One decision runs through the whole area, so it is stated once here: **the
stories say "Superuser can…", but the spec mostly opens these routes to the
service account only** (users) **or lists superuser access as planned**
(projects, collections). I built superuser access everywhere a story asks for
it, as the spec's "planned additional scope" describes, and kept the service
account's access as the spec has it. Where I widened a rule, I edited the
existing tests that pinned the old rule (a superuser refused) to the new one,
never deleting a refusal for a caller who is still refused.

## ADMIN-01 Superuser can list and search users

- Status: done
- Routes:
  - GET /api/users
  - GET /api/users/:id
- Status codes: 200; 403 `forbidden` to a person who isn't a superuser; 403
  `insufficient_scope` to a service account without `users:read`; 400
  `invalid_parameter` for an `email` or `q` that isn't a string; on `/:id`, 404
  `not_found` and 400 `invalid_parameter` (path `id`) to a permitted caller.
- Request fields: query `email` (exact, any case), `q` (new: case-insensitive
  substring of first name, last name, email or role), `page`, `page_size`.
- Response fields: `type`, `id`, `attributes` {`email`, `first_name`,
  `last_name`, `role`, `support_user`, `disabled`, `scheduled_deletion`},
  `links.self`; list adds `links` paging (which keep `q` and `email`).
- Migrations: none
- Authorisation: `Lightning.Policies.Users` `:read_users`, now
  `Decision.instance(scope, nil, "users:read", Scope.instance_wide?(scope))`:
  superusers (personal access token, holding every grant) and the service
  account with `users:read`.
- Unsure about:
  - Superuser access. The spec says a personal access token, a superuser's
    included, gets 403 here today, with PAT access "planned". The story and the
    actor scenario ("service account: Allowed") need both. Chose: superuser or
    service account.
  - Who hears 404 for a user id: errors.md says only the service account. With
    superusers permitted, they hear 404/400 too, since 403 to a permitted caller
    would be odd. Chose that.
  - `sort` (planned in spec): not built, for time.
  - `q` matching `role`: done by casting the enum column to text; `q=user`
    matches every role containing "user", superusers included.

## ADMIN-02 Superuser can create a user

- Status: done
- Routes:
  - POST /api/users
- Status codes: 201; 422 `invalid` (`taken` at `#/email`, `unknown_key`, field
  rules); 400 `malformed`; 403 as for ADMIN-01 (`users:write`).
- Request fields: `email`, `password`, `first_name`, `last_name`, `role`,
  `confirmed` (unchanged).
- Response fields: as ADMIN-01.
- Migrations: none
- Authorisation: `Users` `:write_users`, superuser or service account with
  `users:write`.
- Unsure about:
  - "New user is emailed (app only)": read as the email being an app-only
    behaviour, so the API sends none, matching the spec ("Lightning doesn't
    email users it creates"). The test asserts no email is sent.

## ADMIN-03 Superuser can edit a user

- Status: done
- Routes:
  - PATCH /api/users/:id
- Status codes: 200; 422 `invalid` (`unknown_key`, incl. `email`); 409
  `concurrent_edit`; 404/400 for the id; 403 as above.
- Request fields: `first_name`, `last_name`, `role`, `password`, `confirmed`,
  and new `support_user`, `disabled` (both planned in the spec).
- Response fields: as ADMIN-01.
- Migrations: none
- Authorisation: `Users` `:write_users`.
- Unsure about:
  - `email` and `scheduled_deletion` through PATCH (planned in spec): not added.
    Deletion has its own route (ADMIN-04), and changing email without
    confirmation felt like a separate decision.
  - Disabling uses `User.details_changeset`, which already signs out sessions on
    `disabled`; no new token revocation added for `disabled`.

## ADMIN-04 Superuser can delete a user

- Status: done
- Routes:
  - DELETE /api/users/:id
  - DELETE /api/users/:id/scheduled_deletion
- Status codes: DELETE 204; 422 `invalid` with a `not_allowed` entry at `path`
  `id` for a superuser; 409 `scheduled_for_deletion` when already scheduled; 409
  `concurrent_edit`; 404/400 for the id; 403. Cancel: 200 with the user; 404
  `not_found` when not scheduled.
- Request fields: none
- Response fields: cancel answers the user object.
- Migrations: none
- Authorisation: `Users` `:write_users` (superuser, or service account with
  `users:write`).
- Unsure about:
  - Spec says service account only; story says superuser. Chose both.
  - Implemented as new `Accounts.schedule_user_deletion_by/2` and
    `cancel_user_deletion_by/2`, which take an actor and record a `user`
    `updated` audit event (with `scheduled_deletion` and `disabled` changes),
    rather than the existing `schedule_user_deletion/2` that wants the user's
    email typed as confirmation and records nothing. The user is disabled, every
    token revoked, sockets disconnected and the deletion email sent, in that
    order, at once.
  - Superuser refusal is checked before "already scheduled" (a superuser can't
    be scheduled anyway).

## ADMIN-05 Superuser can list all projects on the instance

- Status: done
- Routes:
  - GET /api/projects
- Status codes: 200; 403 `insufficient_scope` to a service account without
  `projects:write`.
- Request fields: `page`, `page_size` (v3 also `include`).
- Response fields: unchanged project shape.
- Migrations: none
- Authorisation: `Projects.paginate_projects_for/3` now lists every project's id
  for a `:superuser` scope (`listable_project_ids/1`); the list still excludes
  sandboxes and projects scheduled for deletion. Includes (`workflows`,
  `members`) still load only on projects the caller may open
  (`:access_project`), so a superuser sees other projects listed without their
  includes.
- Unsure about:
  - The spec's planned scope also lists sandboxes and scheduled projects, `q`,
    `owner` and `inserted_at` for superusers. Not built: I kept the same
    exclusions as the service account so v2 list semantics only widen in who is
    listed.
  - This changes a documented v2 behaviour ("a superuser gets only the projects
    they are a member of"). The spec lists it as planned, so I took it as
    wanted. The old test was renamed and changed to the new rule.
  - `GET /api/projects/:id` stays refused to a non-member superuser (they need
    standing to open it). Felt safer than giving superusers read access to every
    project's contents; it is the next thing I'd ask about.

## ADMIN-06 Superuser can create a project for other users

- Status: done (already supported; tested)
- Routes:
  - PUT /api/projects/:id
- Status codes: 201 on create; 422/402/409 as the spec lists.
- Request fields: `name`, `description`, `members` [{`email`, `role`}] with
  exactly one `owner`, `notify`, `id`.
- Response fields: the project.
- Migrations: none
- Authorisation: `Provisioning` `:create_project` (superuser or service account
  with `projects:write`), unchanged.
- Unsure about: nothing new; added a test where the superuser makes another user
  the owner.

## ADMIN-07 Superuser can edit any project from instance settings

- Status: done
- Routes:
  - PUT /api/projects/:id
- Status codes: 200 on replace; 409 `scheduled_for_deletion`; 409
  `concurrent_edit`; 422.
- Request fields: `name`, `description`.
- Response fields: the project.
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` now also allows
  `instance_role: :superuser` (`judge/2` clause), member or not. MFA still
  applies through `Decision`.
- Unsure about:
  - The rule change also reaches the LiveView settings page, which calls the
    same policy. Instance settings in the app let superusers edit any project,
    so this matches. Not checked in the app.
  - Only name and description: the spec's planned `color` and `concurrency`
    aren't built.

## ADMIN-08 Superuser can schedule any project for deletion

- Status: done
- Routes:
  - DELETE /api/projects/:id
  - DELETE /api/projects/:id/scheduled_deletion
  - POST /api/projects/:id/purges (designed here; not in the spec)
- Status codes: DELETE 204; 409 `scheduled_for_deletion` if already scheduled;
  409 `concurrent_edit`; 403/404/400 as for projects. Cancel 200 with the
  project; 404 when not scheduled. Purge 204; 404 when not scheduled.
- Request fields: none
- Response fields: cancel answers the project.
- Migrations: none
- Authorisation: delete is `ProjectUsers` `:delete_project` (owner, superuser,
  or service account with `projects:write`). Cancel and purge are new actions
  `:cancel_project_deletion` and `:purge_project`, allowed to
  `Scope.instance_wide?/1` (superuser or service account). Because `Decision`
  answers an allowed caller `scheduled_for_deletion` exactly when there is a
  deletion, the controller treats that answer as "go ahead" and a plain allowed
  answer as 404.
- Unsure about:
  - "Carried out at once": the spec puts immediate purges in its misfits,
    because a retried `DELETE` could turn a schedule into permanent loss. I
    still needed the requirement, so I made it a separate
    `POST /api/projects/:id/purges` that only acts on a project already
    scheduled (404 otherwise). A retry after success is a 404 too. Options I
    saw: leave it out (fails the requirement), `DELETE ?now=true` (retry
    hazard), or this. Chose this.
  - Audit: new project audit events `deletion_scheduled`, `deletion_cancelled`
    and `deleted` (the last written before the purge, since the project row
    goes).
  - Sandboxes: delete uses the project path for sandboxes too; the
    sandbox-specific `schedule_sandbox_deletion/2` (and its sandbox-admin rule)
    isn't wired in.
  - Owner deleting stays allowed as the spec says; owner cannot cancel (members
    lose access once scheduled).

## ADMIN-09 Superuser can manage collections across all projects

- Status: done
- Routes:
  - GET /api/collections
  - DELETE /api/projects/:project_id/collections/:id
  - (existing) GET and PUT /api/projects/:project_id/collections/:id, now open
    to superusers
- Status codes: list 200; 403 to non-superusers; 403 `insufficient_scope`
  without `collections:write`. Delete 204; 404 for a collection not in the
  path's project; 409 `concurrent_edit`; 403.
- Request fields: list takes `page`, `page_size`.
- Response fields: list entries are flat objects: `id`, `project_id`, `name`,
  `byte_size_sum`, `inserted_at`, `project_name`; plus paging `links`.
- Migrations: none
- Authorisation: `Policies.Collections` new `:list_all_collections`
  (`Decision.instance`, `collections:write`, `instance_wide?`);
  `:manage_collection` now also allows superusers in any project.
- Unsure about:
  - The spec says the list has "the same shape as the project list", but that
    route isn't built in this repo, so I used the shape of
    `GET /api/projects/:project_id/collections/:id` plus the fields the spec
    mentions. `sort` isn't built, and nor is `items_count` (api-gaps).
  - Deleting a collection records no audit event (the existing context function
    doesn't either); left for later.

## ADMIN-10 Superuser can configure an external authentication provider

- Status: done
- Routes:
  - GET /api/auth_provider
  - PUT /api/auth_provider
  - DELETE /api/auth_provider
  - POST /api/auth_provider/tests (designed here)
- Status codes: GET 200, 404 when none. PUT 201 create, 200 replace, 422
  `invalid` (`required`, `format`, `unknown_key`, `discovery_failed` at
  `#/discovery_url`). DELETE 204, 404 when none. Test 200, or the same 422s. 403
  `forbidden` to everyone but a superuser.
- Request fields: `name`, `discovery_url`, `client_id`, `client_secret`
  (optional on replace, keeps the stored one).
- Response fields: `name`, `discovery_url`, `client_id`, `redirect_uri`,
  `inserted_at`, `updated_at`; never `client_secret`.
- Migrations: none
- Authorisation: `Users` new `:manage_auth_provider`, true only for
  `instance_role: :superuser`. No grant, so the service account is refused.
- Unsure about:
  - "Tested before saving": api-gaps suggests `POST /api/auth_provider/test`. I
    used the plural `/tests`, in the style of `/purges` and `/merge_previews`.
    It runs the same checks as `PUT` (including fetching the discovery document)
    and answers 200 with the settings as they'd be saved.
  - `redirect_uri` is built from `LightningWeb.Endpoint.url()` and
    `/authenticate/:name/callback`, as the spec asks, not a user-editable host.
  - `allow_unverified_email` isn't accepted (not in the spec), so it's an
    `unknown_key`.
  - A rename drops the old name's cached handler. No audit event (the spec notes
    there's none today).

## ADMIN-11 Service account can exchange its assertion for an access token

- Status: done (already built)
- Routes:
  - POST /api/oauth/token
  - GET /.well-known/oauth-authorization-server
- Status codes: as the spec's token-endpoint table (OAuth error format).
- Request fields: as the spec.
- Response fields: `access_token`, `token_type`, `expires_in`, `scope`.
- Migrations: none
- Authorisation: RFC 7523 assertion against `SERVICE_ACCOUNT_PUBLIC_KEY`.
- Unsure about:
  - Both requirements (only the requested grants; a `token_issued` audit event)
    were already covered by `token_exchange_controller_test.exs`. The one
    change: the new `audit:read` grant (ADMIN-14) shows in `scopes_supported`,
    and I updated that test.

## ADMIN-12 Superuser can refresh the adaptor catalogue

- Status: done
- Routes:
  - POST /api/adaptor_refreshes (designed here)
- Status codes: 202 with `{"data": {"status": "queued"}}`; 503
  `service_unavailable` if the scheduler can't take it; 403 to non-superusers.
- Request fields: none
- Response fields: `status`.
- Migrations: none
- Authorisation: `Users` new `:maintain_instance`, superuser only.
- Unsure about:
  - The route name. Options: `POST /api/adaptors/refresh` (a verb in the path),
    `POST /api/maintenance/...` (api-gaps' idea of a maintenance job list), or a
    created "refresh" resource. Chose a plural noun resource like `/purges`.
  - Whether the service account should be able to; I said no, as there's no
    grant for it.

## ADMIN-13 Superuser can refresh adaptor icons

- Status: done
- Routes:
  - POST /api/adaptor_icon_refreshes (designed here)
- Status codes: 200 with `{"data": {"updated", "unchanged"}}`; 503
  `service_unavailable` on failure or timeout; 403.
- Request fields: none
- Response fields: `updated`, `unchanged`.
- Migrations: none
- Authorisation: `Users` `:maintain_instance`, superuser only.
- Unsure about:
  - Synchronous vs queued. The page runs it asynchronously because it can take
    up to two minutes. I made the route synchronous so the caller gets the
    counts, at the cost of a long request; a 202 with nothing to poll was the
    other option.

## ADMIN-14 Superuser can review the instance audit trail

- Status: done
- Routes:
  - GET /api/audit_events
- Status codes: 200; 400 `invalid_parameter` for a filter that can't be read;
  403 to non-superusers; 403 `insufficient_scope` to a service account without
  `audit:read`.
- Request fields: query `item_type`, `item_id`, `actor_id`, `event`,
  `inserted_after` (inclusive), `inserted_before` (exclusive), `page`,
  `page_size`.
- Response fields: `type: "audit_events"`, `id`, `attributes` {`event`,
  `item_type`, `item_id`, `actor_type`, `actor_id`, `actor_display`, `changes`
  {`before`?, `after`?}, `metadata` (without `credential_bodies`),
  `inserted_at`}, `relationships: {}`, `links: {}`; paging `links`.
- Migrations: none
- Authorisation: `Users` new `:read_audit_events`, `Decision.instance` with the
  new `audit:read` grant (added to `ServiceAccount.AccessToken` scopes,
  documented in `SERVICE_ACCOUNTS.md`), rule `instance_wide?`.
- Unsure about:
  - `actor_display` as one string "Label (identifier)" per the spec, or just the
    label when there's no identifier ("GitHub", "(User deleted)"). The service
    account's shows as "Service account (id)".
  - The spec says "A `created` event has no `before`"; I drop any `nil` side of
    `changes`.
  - Newest first, with `id` as a tiebreak.

## ADMIN-16 Superuser can see whether anonymous usage metrics are sent

- Status: done
- Routes:
  - GET /api/instance/usage_metrics (designed here)
- Status codes: 200; 403 to non-superusers.
- Request fields: none
- Response fields: `enabled`, `cleartext_uuids`, `host`, `instance_id`,
  `hashed_instance_id` (null until the instance has one).
- Migrations: none
- Authorisation: `Users` `:maintain_instance`, superuser only.
- Unsure about:
  - api-gaps suggests a field on `GET /api/instance`, which is unauthenticated
    and not built here. Putting the instance id on an unauthenticated route felt
    wrong, so I made a superuser-only sub-resource under `/api/instance`. A
    boolean `usage_metrics` on `GET /api/instance` could still be added later.

## Cross-cutting scenarios

- `auth.missing_grant`: each new route has a grant check through
  `AuthorizeAction` before any lookup, tested per family (users `users:write`,
  projects `projects:write`, collections `collections:write`, audit
  `audit:read`). Superuser-only routes (auth provider, maintenance) name no
  grant and answer 403 `forbidden` to the service account.
- `role.none`, `project.scheduled_for_deletion`, `auth.mfa_missing`: the
  project-scoped routes (project delete, collection delete) go through `Target`
  and `Decision`, so they inherit these. The existing route sweeps
  (`sentinel_sweep_test.exs`, `project_mfa_enforcement_test.exs`) pass with the
  new routes in them. Cancel and purge deliberately act on a scheduled project.

## Where I stopped

Every story has a route and tests. What is unfinished, roughly in the order I'd
pick it up:

- `GET /api/projects/:id` for a non-member superuser (still 403); the planned
  list fields (sandboxes, scheduled projects, `q`, `owner`).
- `sort` on users, projects and collections; `items_count` on collections.
- Audit events for collection deletion and auth provider changes.
- Sandbox-specific deletion rules (sandbox admins, root-project owners).
- `email` and `scheduled_deletion` through `PATCH /api/users/:id`.
- I didn't run `mix credo --strict`, `mix dialyzer` or `mix sobelow`; the build
  compiles with `warnings_as_errors`.

## Test run

New tests for this area:

```
mix test test/lightning_web/controllers/api/users/administering_test.exs \
  test/lightning_web/controllers/api/projects/administering_test.exs \
  test/lightning_web/controllers/api/collections_administering_test.exs \
  test/lightning_web/controllers/api/audit_events_test.exs \
  test/lightning_web/controllers/api/auth_provider_test.exs \
  test/lightning_web/controllers/api/maintenance_test.exs
```

46 tests, 0 failures.

Nearby suites I changed or that sweep every route (`test/lightning_web/api`,
`controllers/api/users`, `controllers/api/projects`, `controllers/api/v3`,
`collection_controller_test.exs`, `test/lightning/policies`,
`token_exchange_controller_test.exs`, `project_mfa_enforcement_test.exs`,
`auth_providers` and `maintenance_live` tests) all pass.

Whole suite, `mix test`: 8 doctests, 7572 tests, 16 failures, 17 skipped. None
of the 16 is in code this work touched, and I believe the container causes them,
though I didn't rerun them at the base commit to prove it:

- 12 in `test/integration/web_and_worker_test.exs` and
  `workflow_edge_cases_test.exs`: the worker runtime exits at start
  (`Runtime exited with status: 1`), so no run completes.
- 4 in `test/mix/tasks/merge_projects_test.exs`: they expect a file to be
  unreadable or unwritable, and the tests run as root here.
