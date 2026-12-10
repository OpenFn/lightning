# Decisions: area CREDENTIAL

Built on `experiment/b-run1-credential` from `4103af7`, against
`OpenFn/lightning-api-spec@cd7628a`. Six of the routes this area needs were
already Public at the base commit (`GET/POST /api/credentials`,
`GET/PUT/DELETE /api/credentials/:id`,
`GET /api/projects/:project_id/credentials`). Every Private route the spec gives
for the area is now built. All new routes sit in the v2 `/api` scope, because
the spec names `/api/...` paths and `.claude/rules/api.md` allows new endpoints
in a released version. None is under `/api/v3`.

Cross-cutting, for every new project-scoped route (link, unlink, keychains,
project OAuth clients): no standing is 403 `forbidden` (the project is not found
to the caller), unmet MFA is 403 `forbidden`, a project scheduled for deletion
is 409 `scheduled_for_deletion` (spec/errors.md's order of checks; the scenario
list says "not found", and I followed errors.md), and a service-account token
without `credentials:write` is 403 `insufficient_scope` (held by
`api_doc_grants_test.exs`, which walks the API.md rows I added).

Two fields were added to the v2 credential object everywhere it is rendered:
`scheduled_deletion` and `transfer_status`. The spec lists both as planned
additional scope, and the new deletion and transfer routes need them to show
their effect. Adding a response field is allowed in a released version. One
existing full-body test in `reading_test.exs` was updated for them.

## CREDENTIAL-01 User can create a credential

- Status: done
- Routes:
  - POST /api/credentials (existing)
  - PUT /api/credentials/:id (existing)
  - GET /api/credential_schemas (new)
  - GET /api/credential_schemas/:name (new)
- Status codes: existing routes unchanged (201/200; 403 `forbidden`; 409
  `scheduled_for_deletion`; 422 `invalid`; 503 `not_ready`). Schemas: 200; 404
  `not_found` for an unknown name; 503 `not_ready` with `Retry-After: 5` before
  the adaptor catalogue loads; 403 `insufficient_scope` without
  `credentials:write`.
- Request fields: schemas take none. The name in the path is a package name sent
  encoded (`%40openfn%2Flanguage-dhis2`) or a short name (`dhis2`).
- Response fields: list `{"data": [{"name", "title"}]}`; one
  `{"data": {"name", "title", "schema"}}`, `schema` a JSON Schema object, or
  `null` for `raw`.
- Migrations: none
- Authorisation: `AuthorizeAction {:credentials, :create_credential}`, which at
  the plug checks only the `credentials:write` grant. Schemas reveal no
  credential, so any person or a service account holding the grant may read
  them. The service-account scenario ("create one owned by another user") is the
  existing `PUT /api/credentials/:id` with `owner`.
- Unsure about:
  - The title. The spec shows titles like "DHIS2"; the catalogue has no display
    title. I used the short name (`dhis2`) and "Raw JSON" for `raw`.
  - Whether to list `googlesheets` and `gmail`, which take OAuth. The app's form
    hides them, so I left them out of the list; reading one by name still works.
  - `oauth` by name answers 404, since it is not an adaptor and has no body
    schema.
  - The grant-only plug action. `:see_credential` has no clause for the plug's
    `:before_target` subject and refused everyone, so I used
    `:create_credential`, which does. A dedicated `:read_credential_schema`
    action would read better.

## CREDENTIAL-02 User can register an OAuth client for others to authorise against

- Status: done (people only; see below)
- Routes:
  - GET /api/oauth_clients
  - GET /api/projects/:project_id/oauth_clients
  - PUT /api/oauth_clients/:id
  - DELETE /api/oauth_clients/:id
- Status codes: list 200. PUT 201 on create, 200 on replace. DELETE 204. 403
  `forbidden` for a service account on the top-level list and on any write, for
  someone else's client, and on DELETE for any id that is malformed, unknown or
  not yours. 400 `invalid_parameter` for a malformed id on PUT (anyone may
  create, like `PUT /api/credentials/:id`). 422 `invalid` with
  `required`/`format` entries from the changeset, `not_allowed` at `#/global`
  for a non-superuser setting `global: true`, `not_found` or `no_access` at
  `#/project_ids/N`, `unknown_key` for other keys. Project list: 403 without
  standing or MFA, 409 for a project being deleted.
- Request fields: `name`, `client_id`, `client_secret`,
  `authorization_endpoint`, `token_endpoint`, `revocation_endpoint`,
  `userinfo_endpoint`, `introspection_endpoint`, `scopes_doc_url`,
  `mandatory_scopes`, `optional_scopes`, `global`, `project_ids`, `id`.
- Response fields: `{"data": …}` with `id`, `name`, `client_id`, the five
  endpoints, `scopes_doc_url`, `mandatory_scopes`, `optional_scopes`, `global`,
  `user_id`, `project_ids`, `inserted_at`, `updated_at`. Never `client_secret`.
  Lists add `links`.
- Migrations: none
- Authorisation: writes ask `AuthorizeAction {:credentials, :list_credentials}`
  for the grant, then require a `%User{}` caller and ownership
  (`Lightning.OauthClients` checks ownership again). `global` needs
  `Scope.instance_role == :superuser`, passed to the context as `allow_global`.
  Each new project link needs `:create_project_credential` (editor or above) in
  that project; a project without standing is named as missing (`not_found`),
  not `no_access`. The project list asks
  `{:project_users, :list_project_credentials}`.
- Unsure about:
  - The service account. The spec says it may write; the context compares owner
    user ids and has no service-account path, and a client needs an owner. I
    refused it with 403 rather than invent an owner. To allow it, `PUT` would
    need an `owner` field, as credentials have.
  - `project_ids` as the client's whole list. The spec lists `project_ids` in
    the object and says "the whole list each time" of the context. I made
    `project_ids`, when sent, the full set (links left out are removed), and
    leaving it out keeps the links. Credentials' `PUT` only ever adds links; I
    chose replace here because a client has no separate unlink route.
  - A non-superuser sending `global: true`. The context drops it silently. The
    spec says "needs a superuser". I refused with 422 `not_allowed`.
  - Response envelope: `{"data": …}` like the other Private routes the spec
    shows (environments, schemas), not v2's `{"credential": …}`.
  - The top-level list for the service account: it has no clients of its own,
    so 403.

## CREDENTIAL-03 User can create a credential by authorising with an OAuth provider

- Status: partial
- Routes: none new. `GET /api/oauth_clients` (above) lists what can be
  authorised against. `PUT /api/credentials/:id` with `schema: "oauth"` accepts
  a token body and keeps a stored `refresh_token` on replace.
- Status codes: as for those routes.
- Request fields: as for those routes.
- Response fields: as for those routes. No `oauth` block on the credential
  (`scopes`, `expires_at`, `reauthorization_required`) yet.
- Migrations: none
- Authorisation: as for those routes.
- Unsure about:
  - The authorisation itself is a browser redirect. notes/misfits.md lists
    `authorize_url` and `/oauth/callback` as misfits for this API, so I built no
    route for them.
  - The run-time requirement (refresh when a run needs it; a refused refresh
    fails the run with a clear reason) is existing behaviour in
    `Lightning.Credentials.Resolver` (`reauthorization_required`,
    `temporary_failure`) with tests in
    `test/lightning/credentials/resolver_test.exs`. I wrote no new test for it.
  - Did not add the planned `oauth` status block to the credential object; ran
    out of priority before it.

## CREDENTIAL-04 Editor can create a credential from inside a project

- Status: done
- Routes:
  - POST /api/credentials with `project_credentials` (existing)
  - PUT /api/credentials/:id with `project_credentials` (existing)
  - PUT /api/projects/:project_id/credentials/:id (new, see CREDENTIAL-09)
- Status codes: as for those routes.
- Request fields: as for those routes.
- Response fields: the credential, with the project link.
- Migrations: none
- Authorisation: `:create_project_credential` (editor, admin, owner, or a
  support user with no role) on each project linked.
- Unsure about:
  - "Available from project settings and the job inspector" is about screens.
    For the API, creating with a project link, or creating then linking, is the
    same operation from either place.
  - No project-nested create route
    (`POST /api/projects/:project_id/credentials`). The spec gives none, so I
    didn't add one.

## CREDENTIAL-05 User can list the credentials they own

- Status: done (existing)
- Routes:
  - GET /api/credentials
- Status codes: 200; 403 `forbidden` to a service account without `project_id`.
- Request fields: `page`, `page_size`, optional `project_id`.
- Response fields: `credentials` (each with `project_credentials` and
  `projects`, the projects it is shared with, plus the new `scheduled_deletion`
  and `transfer_status`), `errors`, `links`.
- Migrations: none
- Authorisation: `:list_credentials` (`scope.can_own_credentials?`).
- Unsure about:
  - No `owner` field yet (planned additional scope). Not added.

## CREDENTIAL-06 Viewer can list the credentials available in a project

- Status: done (existing)
- Routes:
  - GET /api/projects/:project_id/credentials
  - GET /api/credentials?project_id=:project_id
- Status codes: 200; 403 without standing or with unmet MFA; 404/400 only to
  superusers and the service account; 409 for a project being deleted.
- Request fields: `page`, `page_size`.
- Response fields: as CREDENTIAL-05.
- Migrations: none
- Authorisation: `{:project_users, :list_project_credentials}` (standing).
- Unsure about:
  - Keychain credentials are a separate list
    (`GET /api/projects/:project_id/keychain_credentials`), as the register
    says.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (existing)
- Routes:
  - PUT /api/credentials/:id
- Status codes: 200; 403 `forbidden` to a superuser who doesn't own it; 409
  `scheduled_for_deletion`; 422 `invalid`; 409 `concurrent_edit`.
- Request fields: `name`, `schema`, `owner`, `credential_bodies` (one, `main`),
  `project_credentials`, `id`.
- Response fields: the credential.
- Migrations: none
- Authorisation: `:edit_credential`: the owner or the service account.
- Unsure about:
  - Nothing new; other environments are edited through CREDENTIAL-08's routes.

## CREDENTIAL-08 Credential owner can keep separate credential values per environment

- Status: done
- Routes:
  - GET /api/credentials/:id/environments
  - PUT /api/credentials/:id/environments/:name
  - DELETE /api/credentials/:id/environments/:name
- Status codes: GET 200. PUT 201 on create, 200 on replace. DELETE 204. 403
  `forbidden` to anyone but the owner and the service account, for any id. 409
  `scheduled_for_deletion`. 404 `not_found` deleting a name the credential
  doesn't have. 422 `invalid` with `format` at `path: name` for a bad name,
  `exceeds_limit` at `path: name` for a sixth environment, `required` or `type`
  at `#/body`, `unknown_key`, body errors from the schema, and `required` at
  `path: name` deleting the last environment. 409 `concurrent_edit` if the
  credential is deleted mid-write.
- Request fields: PUT `{"body": {…}}`.
- Response fields: `{"data": [{"name", "inserted_at", "updated_at"}]}` for the
  list, `{"data": {…}}` for one. Never a body.
- Migrations: none
- Authorisation: `Target.record` with `{:credentials, :edit_credential}` (owner
  or service account).
- Unsure about:
  - The five-environment limit and "one must remain" are only in the app's form
    today, so I enforced both in the controller, not the context. Moving them
    into `Lightning.Credentials` would cover every caller.
  - Body errors on PUT come from `update_credential/3` and point at
    `#/credential_bodies/0/body/...`, not `#/body/...`. I didn't remap them.
  - The sandbox scenario and the run requirement (a run uses its project's
    environment; a missing one fails the run with a clear reason) are existing
    behaviour in `Lightning.Credentials.Resolver` (`environment_not_configured`,
    `environment_mismatch`), tested in `resolver_test.exs`. I wrote no new test
    for them.
  - Fixed a race: a write that changes only a body never touched the credential
    row, so a credential deleted meanwhile came back as a 422. It is now 409
    `concurrent_edit`.

## CREDENTIAL-09 Credential owner can share a credential with projects

- Status: done
- Routes:
  - PUT /api/projects/:project_id/credentials/:id
  - DELETE /api/projects/:project_id/credentials/:id
- Status codes: PUT 201 when it links, 200 when already linked (no write, no
  audit event). DELETE 204. 403 without the role, or for a caller who may not
  edit the credential (PUT) or unlink it (DELETE). 404 for an unknown
  credential, or (DELETE) one not linked to the project, to anyone with
  permission on the project. 400 `invalid_parameter` for a malformed credential
  id, to the same. 409 `scheduled_for_deletion` for the project or the
  credential. 422 `invalid` with `no_access` at `path: project_id` when the
  owner isn't a member, or `taken` at `#/external_id` when another credential in
  the project or its sandboxes has the same external id. 409 `concurrent_edit`
  mid-write.
- Request fields: none.
- Response fields: PUT answers the credential (v2
  `{"credential": …, "errors": {}}`).
- Migrations: none
- Authorisation: PUT: `{:project_users, :create_project_credential}` on the
  project (editor or above, or the service account), then
  `{:credentials, :edit_credential}` on the credential (owner or service
  account). DELETE: standing on the project, then a new policy action
  `:unlink_credential` in `Lightning.Policies.Credentials`, asked with the
  project's scope: the credential's owner, a project owner or admin, or the
  service account, through `Decision.project/4` (so MFA and project deletion
  apply).
- Unsure about:
  - Unlinking by a project admin who doesn't own the credential. The spec allows
    it; the context's `update_credential/3` checks ownership. I added
    `Credentials.unlink_credential_from_project/3`, which leaves the decision to
    the policy, rather than loosen `update_credential/3`.
  - An owner who has lost standing in a project can't unlink from it, because
    the project is the parent and they have no standing there. I kept the parent
    rule.
  - Linking copies to sandboxes (existing context behaviour); unlinking leaves
    sandbox links, as the spec says.
  - "Owner must belong to each project" is checked twice: by the route
    (`no_access` entry at the path) and again by the context.

## CREDENTIAL-10 Admin can create a keychain credential that picks a credential per run

- Status: done (service account can't create; see below)
- Routes:
  - GET /api/projects/:project_id/keychain_credentials
  - PUT /api/projects/:project_id/keychain_credentials/:id
  - DELETE /api/projects/:project_id/keychain_credentials/:id
- Status codes: GET 200 (paged). PUT 201 create, 200 replace. DELETE 204. 403
  for no standing, a role below admin, unmet MFA, and the service account
  creating. 404/400 for an unknown/malformed id to a permitted caller (DELETE;
  PUT with an unknown id creates). 409 `id_taken` for an id held by another
  project's keychain. 409 `scheduled_for_deletion` for the project. 422
  `invalid` for `unknown_key` entries, then changeset errors (`required`,
  `format` on `path`, `taken` on the name, default credential not in the
  project).
- Request fields: `name`, `path`, `default_credential_id`, `id`.
- Response fields:
  `{"data": {"id", "project_id", "name", "path", "default_credential_id", "default_credential_name", "created_by": {"id", "email"}, "inserted_at", "updated_at"}}`;
  the list adds `links`.
- Migrations: none
- Authorisation: list: `{:project_users, :list_project_credentials}` (any
  member, as the app shows it). Writes:
  `{:credentials, :create_keychain_credential}` / `:delete_keychain_credential`
  on the project: owners and admins, a support user with no role on a project
  that allows support access, and the service account (operator holds every
  role). The context asks the same policy again.
- Unsure about:
  - The service account creating. `keychain_credentials.created_by_id` is
    `NOT NULL` and references a user. I refused it with 403 rather than add a
    migration; it may replace and delete. Making `created_by_id` nullable is the
    change that would allow it.
  - Generalised `update_keychain_credential/3` and
    `delete_keychain_credential/2` to take any `Lightning.Actor`, not only a
    `%User{}`, so the service account can.
  - Key errors and changeset errors come in two passes: an unknown key is
    refused before the changeset runs, so they aren't reported together.
  - "Chooses among linked credentials by a path in the run's input, with a
    default" is existing run-time behaviour in `Resolver` (keychain tests in
    `resolver_test.exs`). "Two credentials in a project or its sandboxes cannot
    share an external ID" is enforced on link (tested in
    `project_routes_cross_cutting_test.exs`).
  - `{"data": …}` envelope, as for OAuth clients.

## CREDENTIAL-11 Credential owner can transfer a credential to another user

- Status: partial (start and cancel built; confirmation is another area's route)
- Routes:
  - PUT /api/credentials/:id/transfer
  - DELETE /api/credentials/:id/transfer
- Status codes: PUT 200 with `transfer_status: "pending"`; 200 unchanged when
  already pending (no second email). DELETE 200; 404 when nothing is pending.
  403 for anyone but the owner, the service account included, for any id. 409
  `scheduled_for_deletion`. 422 `invalid` at `#/recipient` with `not_found` (no
  such user), `no_access` (not a member of every linked project), `not_allowed`
  (yourself), `required`, `type`, or `unknown_key`. 501 `not_implemented` when
  `allow_credential_transfer` is off.
- Request fields: PUT `{"recipient": "email"}`.
- Response fields: the credential (v2 envelope), with `transfer_status`.
- Migrations: none
- Authorisation: `Target.record` with `{:credentials, :delete_credential}`, the
  existing owner-only rule that refuses the service account. The context checks
  ownership again.
- Unsure about:
  - Confirming. The spec routes the emailed link through
    `PUT /api/confirmations/:token` (spec/account.md), which belongs to the
    account area. I didn't build it. The existing `/credentials/transfer/:token`
    page still completes the transfer and emails the recipient.
  - Starting again while pending. The token is stateless, so I can't tell
    whether the pending transfer is to the same recipient. I answer 200
    unchanged for any recipient; to send it elsewhere, cancel first.
  - Order of the 501. I check it after permission, so a stranger still hears 403
    when transfers are off.

## CREDENTIAL-12 Credential owner can delete a credential

- Status: done
- Routes:
  - DELETE /api/credentials/:id (existing; immediate)
  - PUT /api/credentials/:id/scheduled_deletion (new)
  - DELETE /api/credentials/:id/scheduled_deletion (new)
- Status codes: schedule 200 with the credential (no links left); 200 unchanged
  if already scheduled. Cancel 200; 404 when not scheduled. 403 for anyone but
  the owner, the service account included, for any id. Immediate delete keeps
  409 `in_use` once runs have used it. 409 `concurrent_edit` if the credential
  is deleted mid-schedule.
- Request fields: none.
- Response fields: the credential, with `scheduled_deletion`.
- Migrations: none
- Authorisation: `Target.record` with `{:credentials, :delete_credential}`
  (owner only; refuses the service account, as the scenario says).
- Unsure about:
  - The service account. The spec's route says it may schedule; the story's
    scenario says deleting is refused to it. I followed the scenario.
  - Cancel restores no links (spec says so; tested).
  - Fixed a race: scheduling a credential deleted mid-request raised
    `Ecto.StaleEntryError` (a 500). It is now 409 `concurrent_edit`.

## Where I stopped

All twelve stories have routes and tests. What is unfinished:

- CREDENTIAL-03: no OAuth status block (`oauth`) on the credential; the
  authorise redirect is a misfit by the spec and not built.
- CREDENTIAL-11: confirming a transfer through the API
  (`PUT /api/confirmations/:token`) is the account area's route, not built.
- Service account gaps, each a deliberate refusal: creating OAuth clients (no
  owner) and creating keychains (`created_by_id` is NOT NULL).
- Stale-write tests exist for setting an environment, linking, and scheduling a
  deletion. Not for unlink, transfer, keychain or OAuth client writes.
- `project_mfa_enforcement_test.exs` was not extended; the new project routes'
  MFA refusals are in `project_routes_cross_cutting_test.exs` instead.
- Run-time requirements (refresh, environment per run, keychain choice) rely on
  existing `Resolver` behaviour and tests; nothing new was written there.

## Test run

New tests only:

```
mix test test/lightning_web/controllers/api/credentials/{scheduled_deletion,project_links,environments,transfers,keychains,oauth_clients,schemas,project_routes_cross_cutting,stale_writes}_test.exs
58 tests, 0 failures
```

New tests plus everything near the change:

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning/credentials_test.exs test/lightning/credentials \
  test/lightning/policies test/lightning/oauth_clients_test.exs \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning_web/live/credential_live_test.exs
1365 tests, 0 failures, 1 skipped
```

`MIX_ENV=test mix compile --warnings-as-errors` is clean, and
`mix credo --strict` on every changed file finds no issues.
