# Decisions: area CREDENTIAL

Built on `4103af7`, against the API spec at `cd7628a` (`spec/credentials.md`,
`spec/conventions.md`, `spec/errors.md`). Several CREDENTIAL routes were already
Public in Lightning at the base commit (`GET`/`POST /api/credentials`,
`GET`/`PUT`/`DELETE /api/credentials/:id`,
`GET /api/projects/:project_id/credentials`); for those stories I added only
what was missing and leaned on the existing tests. Everything new is under
`/api` (v2), not `/api/v3`, because the spec gives every route an `/api/...`
path and `.claude/rules/api.md` allows new endpoints and new response fields in
a released version.

Shared choices that apply to several stories:

- The credential object gained two response fields from the spec's planned
  scope, `scheduled_deletion` and `transfer_status`. One existing test that
  compares a whole credential body was edited to include them (adding a response
  field is allowed; the test's promise is unchanged).
- New routes were registered in `API.md`'s table, the sentinel sweep's
  expectations (owner-only routes under `/api/credentials/:id/` answer 403 to a
  person for any id, as `DELETE /api/credentials/:id` already did), and the MFA
  enforcement sweep.
- Lists that the context could only load whole (OAuth clients, keychains) page
  in memory through a new `Lightning.Helpers.paginate_list/2`, which mirrors
  `Repo.paginate/2`'s page and page size rules. A proper query-level page would
  be better for large instances.

## CREDENTIAL-01 User can create a credential

- Status: done
- Routes:
  - POST /api/credentials (existing)
  - PUT /api/credentials/:id (existing)
  - GET /api/credential_schemas (new)
  - GET /api/credential_schemas/:name (new)
- Status codes: 201 on create; 200 on replace; 403 `forbidden` to a person
  naming another owner, and to the service account on POST; 422 `invalid`
  (`taken` at `#/name`, `not_found` at `#/owner`, `one_body`, `unknown_key`,
  `not_found`/`no_access` at a link); 503 `not_ready` while the catalogue loads.
  Schemas: 200; 404 `not_found` for an unknown name (and for `oauth`); 503
  `not_ready` before the catalogue loads.
- Request fields: `name`, `schema`, `owner` (PUT), `credential_bodies`,
  `project_credentials`, `id` (PUT)
- Response fields: credential object (`id`, `name`, `schema`, `external_id`,
  `user_id`, `scheduled_deletion`, `transfer_status`, `project_credentials`,
  `projects`, timestamps). Schemas: `data: [{name, title}]`; one schema
  `data: {name, title, schema}` with the adaptor's JSON Schema (`null` for
  `raw`).
- Migrations: none
- Authorisation: `credentials:write`; `Lightning.Policies.Credentials`
  `:create_credential` and `:name_credential_owner` (only the service account
  names an owner). Schema routes need only the grant (`AuthorizeAction` with
  `:edit_credential` as a grant-only `:before_target` check).
- Unsure about:
  - "Fields come from the chosen adaptor's schema": creation already validates
    the body against the schema. I read the requirement as also needing a way
    for a client to discover the fields, so I built the spec's
    `credential_schemas` routes. `title` is the adaptor's short name, since
    Lightning has no display title.
  - The `actor.service_account` scenario (create one owned by another user) was
    already built and tested in `credentials/writing_test.exs`; I added nothing
    there.

## CREDENTIAL-02 User can register an OAuth client for others to authorise against

- Status: done
- Routes:
  - GET /api/oauth_clients
  - GET /api/projects/:project_id/oauth_clients
  - PUT /api/oauth_clients/:id
  - DELETE /api/oauth_clients/:id
- Status codes: list 200; project list 403 `forbidden` without a role/support
  access, 409 for a project being deleted; PUT 201 create / 200 replace; 403
  `forbidden` to a non-owner (even of a global client) and to the service
  account; 422 `invalid` (`not_allowed` at `#/global` for a non-superuser,
  `no_access`/`not_found` at `#/project_ids/N`, `unknown_key`, required fields
  and URL formats from the changeset); DELETE 204, 403 to anyone but the owner
  whether or not it exists.
- Request fields: `name`, `client_id`, `client_secret`,
  `authorization_endpoint`, `token_endpoint`, `revocation_endpoint`,
  `userinfo_endpoint`, `introspection_endpoint`, `scopes_doc_url`,
  `mandatory_scopes`, `optional_scopes`, `global`, `project_ids`, `id`
- Response fields: `oauth_client` (or `oauth_clients` + `links`): every field
  above except `client_secret`, plus `user_id`, `project_ids`, timestamps
- Migrations: none
- Authorisation: `credentials:write`; new policy actions `:write_oauth_client`
  (owner only; nobody for "every client") and `:make_oauth_client_global`
  (superuser instance role). Linking needs `:create_project_credential` (editor
  or above) in each newly linked project. Project list uses
  `:list_project_credentials`.
- Unsure about:
  - The spec's body says "the fields above" but the object lists `project_ids`,
    so I took `project_ids` as the write field and treat it as the whole list
    (PUT replaces). Leaving it out keeps the client's links. Removing a link
    checks nothing about the caller's role in that project.
  - Non-superuser sending `global: true`: the context silently drops it; the
    spec says it "needs a superuser". I chose a 422 `not_allowed` entry rather
    than a silent drop or a 403, since it's a body problem.
  - Service account: the spec allows it, but `Lightning.OauthClients` requires a
    `%User{}` owner and actor. I refused it (403) rather than invent a
    service-account owner. The `GET /api/oauth_clients` route without a project
    is also person-only, like `GET /api/credentials`.
  - "for others to authorise against" is satisfied by linking to projects /
    global; authorising itself is CREDENTIAL-03.

## CREDENTIAL-03 User can create a credential by authorising with an OAuth provider

- Status: partial
- Routes: none new. `PUT /api/credentials/:id` with `schema: "oauth"` (existing)
  stores tokens a client already holds; a replace without `refresh_token` keeps
  the stored one.
- Status codes: as CREDENTIAL-01.
- Request fields: as CREDENTIAL-01, with an OAuth token body.
- Response fields: as CREDENTIAL-01.
- Migrations: none
- Authorisation: as CREDENTIAL-01.
- Unsure about:
  - The authorise step is a browser redirect to the provider and back. The
    spec's register marks `authorize_url` and the callback as misfits (browser
    redirects), so there is no API route for it and I did not build one.
  - "Expired tokens are refreshed when a run needs them; a refused refresh fails
    the run with a clear reason" is existing behaviour in
    `Lightning.Credentials.Resolver` (`reauthorization_required`), covered by
    `test/lightning/credentials/resolver_test.exs` ("with expired token
    refreshes and merges", "when refresh fails with invalid_grant returns
    reauthorization_required error"). I added nothing.
  - The planned `oauth` block on the credential object (client, scopes,
    `expires_at`, `reauthorization_required`) is not built.

## CREDENTIAL-04 Editor can create a credential from inside a project

- Status: done
- Routes:
  - POST /api/credentials with `project_credentials` (existing)
  - PUT /api/credentials/:id with `project_credentials` (existing)
  - PUT /api/projects/:project_id/credentials/:id (new, links an existing
    credential)
- Status codes: as CREDENTIAL-01; a link the caller can't make is 422
  `no_access` (not editor) or `not_found` (can't see the project).
- Request fields: as CREDENTIAL-01.
- Response fields: credential object, linked project included.
- Migrations: none
- Authorisation: `:create_project_credential` (editor or above) on each linked
  project.
- Unsure about:
  - "Available from project settings and the job inspector" is UI. The API
    equivalent is creating with `project_credentials` naming the project, which
    already existed; I did not add a project-nested
    `POST /api/projects/:project_id/credentials` because the spec doesn't define
    one.

## CREDENTIAL-05 User can list the credentials they own

- Status: done (existing)
- Routes: GET /api/credentials
- Status codes: 200; 403 `forbidden` to the service account without
  `project_id`.
- Request fields: `page`, `page_size`
- Response fields: `credentials` (credential objects, each with
  `project_credentials` and `projects`, i.e. which projects it is shared with),
  `errors`, `links`
- Migrations: none
- Authorisation: `:list_credentials` (a caller that can own credentials).
- Unsure about: the planned `owner` field on list entries isn't built.

## CREDENTIAL-06 Viewer can list the credentials available in a project

- Status: done (existing; MFA sweep unchanged)
- Routes: GET /api/projects/:project_id/credentials, GET
  /api/credentials?project_id=
- Status codes: 200; 403 `forbidden` without a role or support access, or unmet
  MFA; 404/400 only to superusers and the service account; 409
  `scheduled_for_deletion` for a project being deleted.
- Request fields: `page`, `page_size`
- Response fields: as CREDENTIAL-05.
- Migrations: none
- Authorisation: `{:project_users, :list_project_credentials}`.
- Unsure about: the map's cross-cutting "project scheduled for deletion: the
  project is not found" conflicts with `spec/errors.md` (409
  `scheduled_for_deletion`). I followed the spec and the existing code (409)
  everywhere in this area.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (existing)
- Routes: PUT /api/credentials/:id
- Status codes: 200; 403 `forbidden` to a superuser who doesn't own it; 409
  `scheduled_for_deletion`; 409 `concurrent_edit`; 422 as CREDENTIAL-01.
- Request fields: as CREDENTIAL-01.
- Response fields: credential object.
- Migrations: none
- Authorisation: `:edit_credential` (owner or service account).
- Unsure about: all three scenarios (superuser refused, service account allowed,
  scheduled refused) were already covered in
  `credentials/who_may_reach_it_test.exs` and `credentials/writing_test.exs`; my
  `scheduled_deletion_test.exs` repeats the scheduled case through the new
  scheduling route.

## CREDENTIAL-08 Credential owner can keep separate credential values per environment

- Status: done
- Routes:
  - GET /api/credentials/:id/environments
  - PUT /api/credentials/:id/environments/:name
  - DELETE /api/credentials/:id/environments/:name
- Status codes: GET 200; PUT 201 create / 200 replace; DELETE 204; 403
  `forbidden` to anyone who may not edit it (a person hears 403 for
  unknown/malformed ids); the service account hears 404 / 400; 404 `not_found`
  for an environment that doesn't exist (DELETE); 409 `scheduled_for_deletion`;
  409 `concurrent_edit` when the credential is deleted mid-write; 422 `invalid`
  with `exceeds_limit` at path `name` (sixth environment), `format` at path
  `name`, `required`/`type` at `#/body`, `required` at path `name` (deleting the
  last), schema errors at `#/body/...`; 503 `not_ready`.
- Request fields: `body` (object)
- Response fields: `data`: `{name, inserted_at, updated_at}` (one, or a list);
  bodies never.
- Migrations: none
- Authorisation: `:see_credential` to find it, then `:edit_credential` (owner or
  service account).
- Unsure about:
  - The spec puts the environment routes under the owner or service account; I
    used the edit rule, so a superuser who doesn't own it is refused, as
    CREDENTIAL-07.
  - The five-environment and keep-one rules live only in the controller, as they
    lived only in the LiveView form. Moving them into the context would be
    cleaner.
  - When only a body changes, the context writes no credential row and so never
    detected a credential deleted mid-write: the body insert failed on its
    foreign key and came back as a 422. I changed
    `Credentials.handle_transaction_result/2` to answer that as
    `concurrent_edit`.
  - "A run uses its project's environment; a missing environment fails the run
    with a clear reason" and the sandbox scenario are run-time behaviour in
    `Lightning.Credentials.Resolver`. Missing/mismatched environments were
    already tested; I added a resolver test that a run in a sandbox with
    `env: "staging"` gets the `staging` body.
  - No audit event is recorded for environment-only changes (existing context
    behaviour, noted in the spec).

## CREDENTIAL-09 Credential owner can share a credential with projects

- Status: done
- Routes:
  - PUT /api/projects/:project_id/credentials/:id
  - DELETE /api/projects/:project_id/credentials/:id
  - (also PUT /api/credentials/:id with `project_credentials`, existing)
- Status codes: PUT 201 when it links, 200 when already linked; DELETE 204; 403
  `forbidden` without the project role (any id), or to an editor who doesn't own
  the credential; 404 `not_found` (unknown credential, or not linked on DELETE)
  and 400 `invalid_parameter` to a permitted caller; 409
  `scheduled_for_deletion` (project or credential); 409 `concurrent_edit`; 422
  `invalid` with `no_access` at path `project_id` (owner not a member) or
  `taken` at `#/external_id` (external id clash in the project or its
  sandboxes).
- Request fields: none
- Response fields: credential object (PUT)
- Migrations: none
- Authorisation: link: `{:project_users, :create_project_credential}` (editor or
  above, service account) then `:edit_credential` on the credential (owner or
  service account). Unlink: `{:project_users, :access_project}` to reach the
  project, then either `:edit_credential` on the credential or new
  `:unlink_project_credential` (project owner or admin, through
  `Decision.project/4`, so MFA and deletion apply).
- Unsure about:
  - Unlinking by a project owner/admin who doesn't own the credential: the spec
    allows it, the existing context didn't. I added
    `Credentials.unlink_from_project/3`, which deletes the one link and records
    `removed_from_project`. Jobs lose the credential via the foreign key,
    sandbox links stay.
  - Who hears 404 on unlink: anyone with access to the project, before the
    owner/admin check, since the rule reads the credential. A viewer therefore
    learns a credential id isn't linked there.
  - The `external_id` clash entry points at `#/external_id`, which the link
    route's (empty) body doesn't have. A `path` entry would be more accurate; I
    left the context's pointer.

## CREDENTIAL-10 Admin can create a keychain credential that picks a credential per run

- Status: done
- Routes:
  - GET /api/projects/:project_id/keychain_credentials
  - PUT /api/projects/:project_id/keychain_credentials/:id
  - DELETE /api/projects/:project_id/keychain_credentials/:id
- Status codes: list 200; PUT 201 create / 200 replace; DELETE 204; 403
  `forbidden` to editors and below, strangers, unmet MFA, and the service
  account on writes; 404/400 to a permitted caller; 409 `id_taken` for an id
  held by a keychain in another project; 409 `scheduled_for_deletion` for the
  project; 422 `invalid` (`required`, length, `format` on `path`, `taken` on
  `name`, `not_found` at `#/default_credential_id` when the default isn't linked
  to the project, `unknown_key`).
- Request fields: `name`, `path`, `default_credential_id`, `id`
- Response fields: `id`, `project_id`, `name`, `path`, `default_credential_id`,
  `default_credential_name`, `created_by` (`id`, `email`), timestamps
- Migrations: none
- Authorisation: `:create_keychain_credential` / `:delete_keychain_credential`
  in `Lightning.Policies.Credentials` (owner, admin, or a support user with no
  role on a project that allows support access). List:
  `{:project_users, :list_project_credentials}` (any member or support user).
- Unsure about:
  - Service account: the spec allows it, but a keychain records `created_by` (a
    user) and the context takes a `%User{}`. I refuse it first (403), so API.md
    says writes aren't open to it.
  - List rule: the spec says any member; the existing
    `:view_keychain_credential` policy is owners/admins only. I followed the
    spec using the credentials-list rule.
  - "Chooses among linked credentials by a path in the run's input, with a
    default" is run-time behaviour already in `Lightning.Credentials.Resolver`
    and its tests.
  - "Two credentials in a project or its sandboxes cannot share an external ID"
    is enforced by the existing context on linking; I tested it through the new
    link route.
  - No audit events for keychain writes (existing context behaviour).

## CREDENTIAL-11 Credential owner can transfer a credential to another user

- Status: partial
- Routes:
  - PUT /api/credentials/:id/transfer
  - DELETE /api/credentials/:id/transfer
- Status codes: PUT 200 with `transfer_status: "pending"`; DELETE 200, 404
  `not_found` when nothing is pending; 403 `forbidden` to anyone but the owner
  (service account and superusers included), whether or not it exists; 422
  `invalid` with `required`/`type` at `#/recipient`, `not_found` (no such user),
  `no_access` (not a member of every linked project), `not_allowed` (yourself),
  `format`; 501 `not_implemented` when `allow_credential_transfer` is off.
- Request fields: `recipient` (email)
- Response fields: credential object
- Migrations: none
- Authorisation: new `:transfer_credential` policy action, owner only.
- Unsure about:
  - Confirming is by the emailed link, which the spec routes through
    `PUT /api/confirmations/:token` (account area, not this one). The existing
    browser route `/credentials/transfer/:token` and
    `Credentials.confirm_transfer/2` (which emails the receiver) still do it; I
    built no API confirm route, hence partial.
  - "Starting the same transfer again changes nothing": the transfer token is
    stateless and doesn't record the recipient, so I can't tell "the same"
    transfer. Starting again re-sends the email with a new token (the context's
    behaviour).
  - The `no_access` detail names the blocking projects (existing context
    message). Those are projects the owner already linked, so I kept it.

## CREDENTIAL-12 Credential owner can delete a credential

- Status: done
- Routes:
  - PUT /api/credentials/:id/scheduled_deletion
  - DELETE /api/credentials/:id/scheduled_deletion
  - DELETE /api/credentials/:id (existing)
- Status codes: schedule 200 (also 200, unchanged, when already scheduled);
  cancel 200, 404 `not_found` when not scheduled; DELETE 204, 409 `in_use` once
  runs have used it; 403 `forbidden` to anyone but the owner, service account
  included, whether or not it exists.
- Request fields: none
- Response fields: credential object with `scheduled_deletion` set (or `null`
  after cancelling), `project_credentials: []` after scheduling
- Migrations: none
- Authorisation: `:delete_credential` (owner only) for all three.
- Unsure about:
  - The spec lets the service account schedule and cancel; the story's scenario
    says the service account is refused. I followed the story (and the existing
    `:delete_credential` rule).
  - Scheduling unlinks from projects and jobs at once and revokes OAuth tokens
    (existing context); cancelling does not restore links.

## Where I stopped

All twelve stories have their API built or are covered by existing behaviour,
except two pieces I left out on purpose:

- CREDENTIAL-03: no route for the OAuth authorise/callback redirect (a misfit in
  the spec's register), and the credential's planned `oauth` status block isn't
  built.
- CREDENTIAL-11: no API route to confirm a transfer; that belongs to the account
  area's `PUT /api/confirmations/:token`.

Other gaps:

- Stale-write tests exist for setting an environment, linking, replacing a
  keychain and replacing an OAuth client. The last two found real 500s
  (`Ecto.StaleEntryError`); `update_keychain_credential/3` and
  `OauthClients.update_client/4` now return `{:error, :concurrent_edit}`.
  Scheduling, cancelling, unlinking, transfers and the DELETE routes still have
  no stale-write test.
- OAuth client and keychain lists page in memory, not in the query.
- No v3 (`/api/v3`) versions of any of these routes.
- `codes_test.exs` needed no change: every code used already existed.

## Test run

Command:

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning/credentials_test.exs test/lightning/credentials \
  test/lightning/policies test/lightning/oauth_clients_test.exs \
  test/lightning_web/live/credential_live_test.exs
```

Result: 1363 tests, 0 failures, 1 skipped. The skip is pre-existing
(`resolver_test.exs`, "handles nested JSONPath expressions in keychain").

New tests alone (9 files: `credentials/scheduled_deletion_test.exs`,
`project_links_test.exs`, `environments_test.exs`, `transfer_test.exs`,
`schemas_test.exs`, `stale_writes_test.exs`, `oauth_clients_test.exs`,
`keychain_credentials_test.exs`,
`oauth_clients_and_keychains_stale_writes_test.exs`): 54 tests, 0 failures. Plus
one new resolver test and one new MFA sweep test, both passing.

Base-commit check
`mix test test/lightning_web/controllers/api/collection_controller_test.exs`
passed.
