# Decisions: area CHANNEL (proxying through channels)

Base commit 4103af7. Spec at OpenFn/lightning-api-spec cd7628a
(`spec/channels.md`).

Shared across all six stories:

- Routes follow `spec/channels.md` exactly and sit in the `/api` scope on the
  `person_or_service_account_api` pipeline, beside the collection routes.
- New policy `Lightning.Policies.Channels` with two actions: `:access_channels`
  (any standing on the project: viewer and up, or support access) and
  `:write_channel` (owner, admin, editor, or support access with no membership
  row, the same rule `ProjectUsers` uses for `:create_channel`). Both need the
  `projects:write` grant. Decision order (grant, standing, MFA, role, project
  scheduled for deletion) comes from `Decision.project/4`.
- Cross-cutting scenarios: `role.none` is 403 `forbidden` (the API's "not found"
  for a project you can't see, per errors.md), including for a project id that
  doesn't exist; `auth.mfa_missing` is 403 `forbidden` (the API has no redirect
  to MFA setup); `project.scheduled_for_deletion` is 409
  `scheduled_for_deletion` to a member, 403 to anyone else; `auth.missing_grant`
  is 403 `insufficient_scope` naming `projects:write`.

## CHANNEL-01 Editor can create a channel to a destination URL

- Status: done
- Routes: PUT /api/projects/:project_id/channels/:id
- Status codes: 201 created; 200 when the id is already this project's channel
  (see CHANNEL-04); 403 `forbidden` (viewer, non-member, MFA unmet, service
  account); 403 `insufficient_scope` (token without `projects:write`); 409
  `scheduled_for_deletion` (project); 400 `invalid_parameter` (path id not a
  UUID, permitted caller only); 409 `id_taken` (id held by another project's
  channel); 400 `malformed` (body not an object); 422 `invalid` with entries
  `required` (name, destination_url), `taken` (name), `format`/URL entry
  (destination_url), `not_found` (`#/client_auth_method_ids/N`,
  `#/destination_credential_id` naming nothing in the project), `type` (an id
  that isn't a UUID, lock_version not an integer), `unknown_key`, `mismatch`
  (body `id` differs from the path).
- Request fields: name, destination_url, enabled, client_auth_method_ids,
  destination_credential_id, lock_version, id (optional, must match the path).
- Response fields: `data` = {type "channels", id, attributes {name,
  destination_url, enabled, lock_version, url, client_auth_method_ids,
  destination_credential_id, request_count, last_activity, inserted_at,
  updated_at}, relationships {}, links {self}}.
- Migrations: none.
- Authorisation: `Lightning.Policies.Channels` `:write_channel` through
  `AuthorizeAction` (grant) then `Target.project/3` (role, MFA, deletion).
- Unsure about:
  - "Client and destination authentication are set separately": read as two
    independent fields, `client_auth_method_ids` (the project's webhook auth
    methods) and `destination_credential_id`. Each can be set or cleared without
    the other.
  - `destination_credential_id`: the spec says "a credential linked to the
    project", the implementation note says Lightning stores a project credential
    id. Chose the credential id in the API (as the spec's prose says) and map it
    to the project-credential link inside the route.
  - Creating at the caller's id: `Channels.create_channel/2` picked the id
    itself. Extended it to take `id:` (and a unique constraint on the primary
    key so a lost race reruns the request, as the collections route does).
  - Service account: the context records every channel write against a `%User{}`
    in the audit trail, and the spec lists only personal access tokens. Chose to
    refuse the service account in the rule (403 `forbidden`) rather than teach
    the audit trail a new actor.
  - Grant: `.claude/rules/api.md` says a new resource API brings its own write
    grant. Since the only token that carries grants (the service account) is
    refused anyway, I reused `projects:write` instead of adding
    `channels:write`. A real build should decide this.
  - v2 vs v3: the spec puts the routes under `/api`, and new endpoints are
    allowed in v2. Body read with v2's flat `Request.check/3`; response shaped
    as the spec's resource object. Not mounted under `/api/v3`.
  - Superuser who isn't a member: refused (403). Nothing in the spec gives
    superusers channel access.

## CHANNEL-02 Client can send a request through a channel to its destination

- Status: done (already public in Lightning; verified, not rebuilt)
- Routes: ANY /channels/:id ANY /channels/:id/*path
- Status codes: destination's own status passes through; 401 `unauthenticated`
  when the channel has auth methods and none match (challenge
  `ApiKey header="x-api-key"` when it takes an API key); 404 `not_found` for an
  unknown or disabled channel or a non-UUID id; 502 `bad_gateway` when the
  destination credential can't be used; 500 `internal` when the snapshot can't
  be saved.
- Request fields: any method, path, query and body; `x-api-key` or HTTP Basic.
- Response fields: the destination's response, minus `set-cookie`, plus security
  headers.
- Migrations: none.
- Authorisation: `LightningWeb.Plugs.ChannelProxyPlug` matches the client
  against the channel's webhook auth methods; no bearer token.
- Unsure about:
  - Nothing to build: the proxy and its per-request logging
    (`channel_requests` + `channel_events`) exist with their own tests under
    `test/lightning_web/plugs/channel_proxy_*`. I added one end-to-end test
    (`request_log_test.exs`, "sending through a channel made with the API") that
    creates a channel through the new API, is refused without the key, succeeds
    with it, sees the request in the log, and is refused once the channel is
    turned off.

## CHANNEL-03 Viewer can review a channel's request log

- Status: done
- Routes: GET /api/projects/:project_id/channel_requests GET
  /api/projects/:project_id/channel_requests?channel_id=:channel_id GET
  /api/channel_requests/:id
- Status codes: 200; 403 `forbidden` (no standing, MFA unmet, service account,
  and every unknown or malformed id on the top-level route); 403
  `insufficient_scope`; 409 `scheduled_for_deletion`; 400 `invalid_parameter`
  with a `parameter: channel_id` entry when `channel_id` isn't a UUID.
- Request fields: query `page`, `page_size`, `channel_id`.
- Response fields: list entries {type "channel_requests", id, attributes
  {channel_id, request_id, state, path, error_message, started_at,
  completed_at}, relationships {}, links {self}}, plus page `links` keeping
  `channel_id`. The single request adds client_identity, client_auth {type,
  method_id, method_name}, destination_credential {id, name} or null,
  channel_snapshot {name, destination_url, lock_version}, request {method, path,
  query_string, headers, body, body_size}, response {status, headers, body,
  body_size} or null, error_category, timing {latency_us, queue_us, connect_us,
  request_send_us, ttfb_us, response_duration_us}, wiped.
- Migrations: none.
- Authorisation: `:access_channels`; the list via `Target.project/3`, the single
  request via `Target.in_project_of/5` (project found from the request's
  channel).
- Unsure about:
  - "Shows the destination's response or error": `path` and `error_message` come
    from the request's destination_response event, else its error event, as the
    LiveView page picks them. The detail route shows the full response or the
    error with `error_category`.
  - Who hears 404 on `GET /api/channel_requests/:id`: as for other top-level
    records, only the service account may learn which ids exist, and it is
    refused here, so everyone hears 403 for a missing id. I added the path to
    the sentinel sweep's list of instance-parented routes.
  - Redaction: `authorization`, `x-api-key`, `cookie` and `set-cookie` are
    replaced in the view even though the proxy already redacts on write.
  - `request.body` is the stored preview; `body_size` gives the full size.
  - The list's `meta`: not added (the spec gives paged meta only to runs, work
    orders and log lines).

## CHANNEL-04 Editor can edit a channel

- Status: done
- Routes: PUT /api/projects/:project_id/channels/:id GET
  /api/projects/:project_id/channels GET /api/projects/:project_id/channels/:id
- Status codes: 200 replaced (and 200 for a body that changes nothing, with no
  write and no audit entry); 409 `concurrent_edit` when `lock_version` doesn't
  match or another request changed the channel mid-write; the rest as
  CHANNEL-01. Reads: 200; 404 `not_found` / 400 `invalid_parameter` to a
  permitted caller; 403 `forbidden` otherwise.
- Request fields: as CHANNEL-01.
- Response fields: as CHANNEL-01. The list returns `data`, `meta`
  {total_channels, total_requests} for the whole project, and page `links`.
- Migrations: none.
- Authorisation: `:write_channel` for PUT; `:access_channels` (viewers included)
  for the reads, via `Target.project/3` / `Target.in_project/5`.
- Unsure about:
  - PUT is a full replace: an optional field left out goes back to its default
    (`enabled` true, no client auth methods, no destination credential). The
    other reading (keep what's there) would make PUT a PATCH.
  - Replacing the auth methods: the route diffs the requested ids against the
    existing join rows, keeping rows that stay (so their ids and audit history
    survive), deleting dropped ones and adding new ones.
  - The no-op check compares the changeset's changes, ignoring the
    optimistic-lock bump, so a repeat PUT keeps `lock_version`.
  - The route reads the channel once (with its auth methods) and writes with
    that version, so a change between read and write is caught by the optimistic
    lock.

## CHANNEL-05 Editor can turn a channel off and on

- Status: done
- Routes: PUT /api/projects/:project_id/channels/:id (with `enabled` false or
  true)
- Status codes: as CHANNEL-04. A disabled channel answers proxied requests with
  404 `not_found`.
- Request fields: the channel's body with `enabled`.
- Response fields: as CHANNEL-01.
- Migrations: none.
- Authorisation: `:write_channel`.
- Unsure about:
  - No separate toggle route (such as `PUT .../channels/:id/enabled`). The spec
    gives `enabled` as a field of the replace, so turning a channel off means
    sending its whole configuration with `enabled: false`. A dedicated route
    would let a client toggle without knowing the rest of the body.

## CHANNEL-06 Editor can delete a channel

- Status: done
- Routes: DELETE /api/projects/:project_id/channels/:id
- Status codes: 204 no body; 403 `forbidden` (viewer, non-member, MFA unmet,
  service account); 404 / 400 to a permitted caller; 409 `concurrent_edit` when
  a request is recorded while deleting, or the channel is deleted by someone
  else between read and delete.
- Request fields: none.
- Response fields: none.
- Migrations: none.
- Authorisation: `:write_channel`, via `Target.in_project/5`.
- Unsure about:
  - "Deletion is immediate and removes the channel's request log": uses the
    existing `Channels.delete_channel/2`, which deletes the history in batches
    first and outside the transaction. If the channel delete then fails, the
    history is already gone. I left that as it is (the spec's implementation
    note calls it out) and only turned the RESTRICT foreign-key error into
    `{:error, :concurrent_edit}` in the context, so the route answers 409
    instead of crashing.

## Where I stopped

All six stories are built and tested. Not done:

- No `/api/v3` mounting of these routes.
- No new `channels:write` grant (see CHANNEL-01).
- `project.sandbox` and `project.zero_persistence` rely on the existing proxy
  behaviour (sandbox without a credential environment gets 502; zero persistence
  wipes logged fields, shown as `wiped: true`). I did not add new tests for them
  through the API.
- The MFA sweep (`project_mfa_enforcement_test.exs`) does not list the new
  routes; the channel test file has its own unmet-MFA case instead.
- `mix dialyzer` and `mix sobelow` were not run.

## Test run

`mix test test/lightning_web/controllers/api/channels/` : 27 tests, 0 failures.

Nearby suites:
`mix test test/lightning/channels_test.exs test/lightning/channels test/lightning_web/plugs/ test/lightning_web/live/channel_live* test/lightning_web/live/channel_request_live* test/lightning/policies test/lightning_web/api`
: 676 tests, 0 failures (includes the sentinel sweep and API.md route-table
tests).

`mix test test/lightning_web/controllers/project_mfa_enforcement_test.exs` and
the collection controller test pass. `mix credo --strict` on the changed files:
no issues. `MIX_ENV=test mix compile --warnings-as-errors`: clean.
