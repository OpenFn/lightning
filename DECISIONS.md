# Decisions: area CREDENTIAL

Built from commit 4103af7 against the spec at lightning-api-spec cd7628a. Every
route is under `/api` (v2), on the `person_or_service_account_api` pipeline. The
spec's routes are all `/api/...`, and `.claude/rules/api.md` allows new
endpoints and new response fields in v2, so nothing went under `/api/v3`.

Shared choices:

- Errors are problem documents through `FallbackController`; permission is
  checked before lookup through `LightningWeb.API.Target`, as the rules ask.
- The credential object gains two response fields from the spec's planned
  additional scope: `scheduled_deletion` and `transfer_status`. The existing
  whole-body test in `reading_test.exs` was updated to include them, as the test
  rules say to when a body changes.
- `API.md` has a row for every new route, and the sentinel sweep names the new
  credential routes where a person hears 403 for any id.

## CREDENTIAL-01 User can create a credential

- Status: done
- Routes:
  - POST /api/credentials (existing)
  - PUT /api/credentials/:id (existing)
  - GET /api/credential_schemas (new)
  - GET /api/credential_schemas/:name (new)
- Status codes: 201 create, 200 replace (PUT); 403 `forbidden` to a person
  naming another owner; 422 `invalid` (`taken`, `not_found`, `not_allowed`,
  `one_body`, schema field errors); 409 `scheduled_for_deletion`; 503
  `not_ready` while the catalogue can't answer. Schemas: 200; 404 `not_found`
  for an unknown name; 503 `not_ready`.
- Request fields: `name`, `schema`, `owner` (service account),
  `credential_bodies` [`{name: "main", body}`], `project_credentials`
  [`{project_id}`], `id`
- Response fields: credential object; schemas `{data: [{name, title}]}` and
  `{data: {name, title, schema}}`
- Migrations: none
- Authorisation: `Lightning.Policies.Credentials` `:create_credential` /
  `:edit_credential` / `:name_credential_owner` (service account may create for
  another user by naming `owner`); schema routes need `credentials:write` via
  `{:project_users, :list_project_credentials}` grant check.
- Unsure about: "fields come from the adaptor's schema" was already enforced on
  write; I added the schema routes so a client can see the fields. The spec says
  the title should be a display title, but Lightning has none, so `title` is the
  short name (`postgresql`) and `Raw JSON` for raw. `oauth` is not offered as a
  schema (it isn't an adaptor).

## CREDENTIAL-02 User can register an OAuth client for others to authorise against

- Status: done
- Routes:
  - GET /api/oauth_clients
  - GET /api/projects/:project_id/oauth_clients
  - PUT /api/oauth_clients/:id
  - DELETE /api/oauth_clients/:id
- Status codes: 201 create, 200 replace, 204 delete, 200 lists; 403 `forbidden`
  for someone else's client (replace or delete, any id), for the service account
  on writes and on the personal list; 400 `invalid_parameter` for a malformed id
  on PUT (anyone may create); 422 `invalid` with `not_allowed` at `#/global` for
  a non-superuser, `not_found`/`no_access` at `#/project_ids/N`, `unknown_key`,
  changeset errors (required fields, URLs).
- Request fields: `name`, `client_id`, `client_secret`,
  `authorization_endpoint`, `token_endpoint`, `revocation_endpoint`,
  `userinfo_endpoint`, `introspection_endpoint`, `scopes_doc_url`,
  `mandatory_scopes`, `optional_scopes`, `global`, `project_ids`, `id`
- Response fields: `{data: client}` with every field above except
  `client_secret`, plus `user_id`, `project_ids`, `inserted_at`, `updated_at`
- Migrations: none
- Authorisation: new `:write_oauth_client` action in
  `Lightning.Policies.Credentials` (a person who can own credentials); ownership
  by `Lightning.OauthClients` (`:users, :delete_credential`); `global` only cast
  for a superuser; each project link needs `:create_project_credential`
  (editor+). Project list needs `:list_project_credentials`.
- Unsure about: the spec opens list and delete to the service account, but
  `Lightning.OauthClients` writes only on behalf of a `%User{}`, so I kept
  writes person-only rather than change the context. `project_ids` is add-only
  on replace (a link already held stays), matching how
  `PUT /api/credentials/:id` treats links; the spec doesn't say whether a
  replace removes links. Lists aren't paged (the spec says paged); I left paging
  out for time. Added `OauthClients.get_client/1` and an `id:` option to
  `create_client/3` so PUT can create under the path id.

## CREDENTIAL-03 User can create a credential by authorising with an OAuth provider

- Status: partial
- Routes: none new
- Status codes: n/a
- Request fields: n/a
- Response fields: n/a
- Migrations: none
- Authorisation: n/a
- Unsure about: the register lists the authorise URL and the callback as misfits
  (browser redirects), so there is no API route for the consent step. The
  run-time requirement (expired tokens refreshed when a run needs them; a
  refused refresh fails the run with a clear reason, `reauthorization_required`)
  already lives in `Lightning.Credentials.Resolver` with its own tests, which
  pass. I did not add the planned `oauth` block (`scopes`, `expires_at`,
  `reauthorization_required`) to the credential object.

## CREDENTIAL-04 Editor can create a credential from inside a project

- Status: done
- Routes:
  - POST /api/credentials with `project_credentials` (existing)
  - PUT /api/projects/:project_id/credentials/:id (new, see CREDENTIAL-09)
- Status codes: 201 on create with links; 422 `no_access` at
  `#/project_credentials/N/project_id` when the caller isn't editor+ there.
- Request fields: as CREDENTIAL-01
- Response fields: credential object with the project link
- Migrations: none
- Authorisation: `:create_project_credential` (editor and above) on each
  project.
- Unsure about: "available from project settings and the job inspector" is UI;
  in the API both reduce to creating with a project link, or linking afterwards.

## CREDENTIAL-05 User can list the credentials they own

- Status: done (existing)
- Routes: GET /api/credentials
- Status codes: 200; 403 to the service account without `project_id`
- Request fields: `page`, `page_size`
- Response fields: `credentials` (each with `project_credentials` and
  `projects`, which show where it's shared), `links`
- Migrations: none
- Authorisation: `:list_credentials` (a person who can own credentials)
- Unsure about: nothing new built.

## CREDENTIAL-06 Viewer can list the credentials available in a project

- Status: done (existing)
- Routes: GET /api/projects/:project_id/credentials, GET
  /api/credentials?project_id=
- Status codes: 200; 403 `forbidden` without standing or unmet MFA; 404/400 only
  to superuser and service account; 409 `scheduled_for_deletion` for a project
  being deleted
- Request fields: `page`, `page_size`
- Response fields: as CREDENTIAL-05
- Migrations: none
- Authorisation: `{:project_users, :list_project_credentials}`
- Unsure about: keychain credentials are listed separately (CREDENTIAL-10), as
  the register says.

## CREDENTIAL-07 Credential owner can edit a credential

- Status: done (existing)
- Routes: PUT /api/credentials/:id
- Status codes: 200; 403 `forbidden` to a non-owner, including a superuser who
  doesn't own it; 409 `scheduled_for_deletion`; 422 as CREDENTIAL-01
- Request fields: as CREDENTIAL-01
- Response fields: credential object
- Migrations: none
- Authorisation: `:edit_credential` (owner or service account)
- Unsure about: the new `scheduled_deletion_test.exs` adds the 409 case for an
  edit of a credential being deleted.

## CREDENTIAL-08 Credential owner can keep separate credential values per environment

- Status: done
- Routes:
  - GET /api/credentials/:id/environments
  - PUT /api/credentials/:id/environments/:name
  - DELETE /api/credentials/:id/environments/:name
- Status codes: 200 list; 201 create, 200 replace; 204 delete; 403 `forbidden`
  to anyone but owner or service account, for any id; 409
  `scheduled_for_deletion`; 404 `not_found` deleting an environment that doesn't
  exist; 422 `invalid` with `exceeds_limit` at path `name` (sixth environment),
  `format` at path `name`, `required`/`type` at `#/body`, `unknown_key`,
  `required` at path `name` when deleting the last one, plus schema errors on
  the body.
- Request fields: `{"body": {…}}`
- Response fields: `{data: [{name, inserted_at, updated_at}]}`, or
  `{data: {name, inserted_at, updated_at}}`
- Migrations: none
- Authorisation: `:edit_credential` through `Target.record/4`
- Unsure about: a person hears 403 for an unknown id (not 404), because
  `:edit_credential` asked of the instance refuses everyone; the service account
  also hears 403 there, while the spec only promises 404 to it on
  `GET /api/credentials/:id`. The five-environment limit and "keep one" rule
  live in the controller, since the context doesn't enforce them. Added
  `Credentials.list_credential_environments/1` so bodies are never loaded. The
  run-time requirements (a run uses its project's environment, a sandbox uses
  its own, a missing one fails the run with `environment_not_configured`) were
  already in `Lightning.Credentials.Resolver`, tested in `resolver_test.exs`.

## CREDENTIAL-09 Credential owner can share a credential with projects

- Status: done
- Routes:
  - PUT /api/projects/:project_id/credentials/:id
  - DELETE /api/projects/:project_id/credentials/:id
- Status codes: link 201, 200 if already linked; unlink 204; 403 `forbidden`
  without permission on the project (link: editor+, unlink: any standing) or
  when the caller can't edit the credential; 404 `not_found` for an unknown
  credential, or unlinking one that isn't linked; 400 `invalid_parameter` for a
  malformed credential id; 422 `invalid` with `no_access` at path `project_id`
  when the owner isn't a member, and `taken` when another credential in the
  project or its sandboxes has the same external id.
- Request fields: none
- Response fields: credential object (link); none (unlink)
- Migrations: none
- Authorisation: `{:project_users, :create_project_credential}` (link) or
  `:list_project_credentials` (unlink) on the project, then
  `{:credentials, :edit_credential}` on the credential.
- Unsure about: the spec also lets a project owner or admin unlink someone
  else's credential. `Credentials.update_credential/3` checks
  `:edit_credential`, so I kept unlink to the owner and service account, as
  Lightning does today, rather than add a context path. Linking copies the link
  to sandboxes (the context does it); unlinking leaves sandbox links, as the
  spec says. Jobs lose the credential through the foreign key, which the test
  checks.

## CREDENTIAL-10 Admin can create a keychain credential that picks a credential per run

- Status: done
- Routes:
  - GET /api/projects/:project_id/keychain_credentials
  - PUT /api/projects/:project_id/keychain_credentials/:id
  - DELETE /api/projects/:project_id/keychain_credentials/:id
- Status codes: 200 list; 201 create, 200 replace; 204 delete; 403 `forbidden`
  for an editor, viewer, stranger, a support user on a project that doesn't
  allow support, and the service account on writes; 404 `not_found` (delete,
  missing in this project); 409 `id_taken` for an id held in another project;
  422 `invalid` (`not_found` at `#/default_credential_id` when it isn't linked
  to the project, `format` at `#/path`, `taken` at `#/name`, `unknown_key`,
  `mismatch` at `#/id`).
- Request fields: `name`, `path`, `default_credential_id`, `id`
- Response fields:
  `{data: {id, project_id, name, path, default_credential_id, default_credential_name, created_by: {id, email}, inserted_at, updated_at}}`
- Migrations: none
- Authorisation: `{:credentials, :create_keychain_credential}` /
  `:delete_keychain_credential` (owner or admin, or a support user with no role
  on a project that allows support); list with
  `{:project_users, :list_project_credentials}`.
- Unsure about: the context takes a `%User{}` actor, so the service account can
  list but not write, unlike the spec. "Two credentials in a project or its
  sandboxes cannot share an external ID" is enforced when linking
  (CREDENTIAL-09, tested). Picking a credential per run by the path is already
  in the resolver. Lists aren't paged.

## CREDENTIAL-11 Credential owner can transfer a credential to another user

- Status: done
- Routes:
  - PUT /api/credentials/:id/transfer
  - DELETE /api/credentials/:id/transfer
- Status codes: 200 with `transfer_status: "pending"`; repeating it is 200 with
  no new email; cancel 200; 404 `not_found` cancelling when none is pending; 403
  `forbidden` to anyone but the owner, including the service account; 409
  `scheduled_for_deletion`; 422 `invalid` at `#/recipient` with `not_found`,
  `no_access`, `not_allowed` (yourself), `format`, `required`, `type`; 501
  `not_implemented` when `allow_credential_transfer` is off.
- Request fields: `recipient` (email)
- Response fields: credential object
- Migrations: none
- Authorisation: `{:credentials, :delete_credential}` through `Target.record/4`,
  which only the owner passes.
- Unsure about: confirming happens from the emailed link at
  `/credentials/transfer/:token` (existing), and the receiver is emailed then;
  the register points to `PUT /api/confirmations/:token`, which belongs to
  another area, so I didn't build it. Entry details are fixed per code rather
  than the context's messages, which name projects.

## CREDENTIAL-12 Credential owner can delete a credential

- Status: done
- Routes:
  - DELETE /api/credentials/:id (existing; deletes now)
  - PUT /api/credentials/:id/scheduled_deletion
  - DELETE /api/credentials/:id/scheduled_deletion
- Status codes: delete 204, 409 `in_use` once runs have used it; schedule 200
  (again: 200, no change); cancel 200, 404 when not scheduled; 403 `forbidden`
  to anyone but the owner, for any id, including a superuser and the service
  account.
- Request fields: none
- Response fields: credential object (with `scheduled_deletion`)
- Migrations: none
- Authorisation: `{:credentials, :delete_credential}` (owner only)
- Unsure about: the spec gives scheduling to the service account too, but the
  story's scenario says the service account is refused, so I followed the story.
  Cancelling doesn't restore the links removed when it was scheduled, as the
  spec says.

## Where I stopped

All twelve stories have routes or existing behaviour behind them. Unfinished:

- CREDENTIAL-03 has no API route for the consent step (a browser redirect by
  design) and the credential object doesn't carry the planned `oauth` block.
- The service account can't write OAuth clients or keychain credentials, because
  those contexts act only for a person.
- Project owners and admins can't unlink someone else's credential.
- OAuth client and keychain lists aren't paged.
- I didn't write the stale-write (`concurrent_edit`) test the test rules ask for
  on each new write route.

## Test run

`mix test test/lightning_web/controllers/api/credentials/{scheduled_deletion,project_links,environments,transfer,keychain_credentials,oauth_clients,schemas}_test.exs`:
51 tests, 0 failures.

`mix test test/lightning_web/api test/lightning_web/controllers/api test/lightning/credentials test/lightning/credentials_test.exs test/lightning/oauth_clients_test.exs test/lightning/policies`:
1259 tests, 0 failures, 1 skipped (pre-existing skip).
