# Decisions: area CHANNEL (proxying through channels)

Built from `lightning-api-spec` at `cd7628a`, `spec/channels.md`, with
`spec/conventions.md`, `spec/errors.md` and the repo's `.claude/rules/api.md`.

Decisions that apply to every story below:

- **Version.** The spec gives the routes as `/api/...`, and its channel object
  is a resource object (`data.type`, `data.attributes`) with a flat request
  body. The repo rule says new _shapes_ go under `/api/v3`. v2's existing routes
  already answer resource objects and read flat bodies (projects, jobs), so
  these routes are new endpoints in v2's existing shape, which the rule allows.
  I built them at the spec's `/api` paths only, with no `/api/v3` twin. Options
  seen: v2 only (chosen), v3 only (contradicts the spec's paths), both (twice
  the views for no gain in an experiment).
- **Tokens.** The spec says "personal access token" for every channel route. The
  policy actions (`:access_project`, `:create_channel`, ...) take the
  `projects:write` grant, so a service account holding it would pass
  `AuthorizeAction`. The controllers refuse any caller who isn't a `%User{}`
  with 403 `forbidden`, after the grant check. The context also requires a
  `%User{}` actor for the audit trail. Options seen: refuse (chosen), or open to
  the service account (contradicts the spec, and the audit code would crash).
- **Who hears 404.** Records under `/api/projects/:project_id/` follow the
  project rule: 404/400 only to someone with permission. The top-level
  `GET /api/channel_requests/:id` has the instance as parent; only the service
  account may learn which ids exist there, and it is refused the route, so every
  person hears 403 for an unknown or malformed id. Added to the sentinel sweep's
  list of such routes.
- **Grant.** No new grant. Channels use `projects:write`, as the policy already
  maps them.

## CHANNEL-01 Editor can create a channel to a destination URL

- Status: done
- Routes: PUT /api/projects/:project_id/channels/:id
- Status codes: 201 created; 200 when the id is already this project's channel
  (see CHANNEL-04); 403 `forbidden` (viewer, non-member, unmet MFA, service
  account); 409 `scheduled_for_deletion` (project); 400 `invalid_parameter`
  (path id not a UUID, permitted callers only); 409 `id_taken` (id held by
  another project's channel); 400 `malformed` (body not an object); 422
  `invalid` with `required`, `type`, `format`, `unknown_key`, `mismatch`,
  `taken` (name) and `not_found` (auth method or credential outside the project)
  entries.
- Request fields: `name` (required), `destination_url` (required, http/https),
  `enabled` (default true), `client_auth_method_ids` (array of UUIDs, project
  webhook auth methods, default []), `destination_credential_id` (credential id
  linked to the project, or null), `lock_version` (optional integer), `id`
  (optional, must match path).
- Response fields: `data` {`type: "channels"`, `id`, `attributes`: `name`,
  `destination_url`, `enabled`, `lock_version`, `url`, `client_auth_method_ids`,
  `destination_credential_id`, `request_count`, `last_activity`, `inserted_at`,
  `updated_at`; `relationships: {}`, `links.self`}, `included: []`,
  `links.self`.
- Migrations: none.
- Authorisation: `AuthorizeAction {:project_users, :update_channel}` (grant
  `projects:write`), then
  `Target.project(..., {:project_users, :create_channel})` (owner, admin,
  editor; support users with no row where support access is on; MFA where
  required), then a person-token check.
- Unsure about:
  - Client vs destination auth "set separately": client auth is
    `client_auth_method_ids` (webhook auth methods), destination is
    `destination_credential_id`; they are separate fields and stored as separate
    `channel_auth_methods` rows by role. Done as the spec has it.
  - `destination_credential_id` is a _credential_ id in the spec's object, but a
    _project credential_ id in the code and in the request log detail. I took
    the spec's: the API takes and returns the credential id and maps it to the
    project credential. The request log's `destination_credential.id` stays a
    project credential id, as the spec says there.
  - `lock_version` on a new channel comes back as 1, not 0: `optimistic_lock`
    bumps on insert. Left as the code does it.
  - Taken name is reported after the insert fails, so it arrives in its own 422
    rather than with the other body errors when both are wrong. Acceptable; the
    other body checks (types, name/url format, unknown keys, references) are
    reported together.
  - Plan limits (402): none apply to channels today; not checked.

## CHANNEL-02 Client can send a request through a channel to its destination

- Status: done (the proxy was already live; I added API-level story tests)
- Routes: ANY /channels/:id ANY /channels/:id/*path
- Status codes: the destination's status passes through; 404 `not_found` for an
  unknown or disabled channel or a non-UUID id; 401 `unauthenticated` (challenge
  `ApiKey header="x-api-key"`) when the channel has client auth methods and none
  matches; 502 `bad_gateway` when the destination credential can't be used; 500
  `internal` when the snapshot can't be saved.
- Request fields: any; `x-api-key` header or HTTP Basic when the channel has
  auth methods.
- Response fields: the destination's response, minus `set-cookie`, plus
  Lightning's security headers.
- Migrations: none.
- Authorisation: the channel's client auth methods (webhook auth methods), not
  bearer tokens. Open when it has none.
- Unsure about:
  - Nothing new built. Existing `LightningWeb.ChannelProxyPlug` and its tests
    under `test/lightning_web/plugs/channel_proxy_*` hold the detailed rules. My
    test (`channels/proxying_test.exs`) shows the story end to end: a channel
    made through the API with an API-key method, a request with the key is
    forwarded, one without is 401, and the forwarded request appears in the log
    read through the API ("each forwarded request is logged with its outcome").

## CHANNEL-03 Viewer can review a channel's request log

- Status: done
- Routes: GET /api/projects/:project_id/channel_requests GET
  /api/channel_requests/:id (also GET /api/projects/:project_id/channels and GET
  /api/projects/:project_id/channels/:id, which a viewer uses to see a channel
  and its stats)
- Status codes: 200; 403 `forbidden` (non-member, unmet MFA, service account;
  for `/api/channel_requests/:id` also any unknown or malformed id); 404
  `not_found` (channel not in the project, member only); 400 `invalid_parameter`
  (`channel_id` not a UUID, entry at `parameter: channel_id`).
- Request fields: `page`, `page_size`, `channel_id` (list).
- Response fields: list entries `channel_requests` with `channel_id`,
  `request_id`, `state`, `path`, `error_message`, `started_at`, `completed_at`;
  `meta` (`total_entries`, `total_pages`, `page_number`, `page_size`); `links`.
  Detail adds `client_identity`, `client_auth` {`type`, `method_id`,
  `method_name`}, `destination_credential` {`id`, `name`} or null,
  `channel_snapshot` {`name`, `destination_url`, `lock_version`}, `request`
  {`method`, `path`, `query_string`, `headers`, `body`, `body_size`}, `response`
  {`status`, `headers`, `body`, `body_size`}, `error_category`, `timing`
  (`latency_us`, `queue_us`, `connect_us`, `request_send_us`, `ttfb_us`,
  `response_duration_us`), `wiped`. Channels list adds `meta` `total_channels`
  and `total_requests`.
- Migrations: none.
- Authorisation: `{:project_users, :access_project}` (any member, viewers
  included; support users per project setting); person tokens only. Top-level
  request read uses `Target.in_project_of` with the request's channel's project.
- Unsure about:
  - "Shows the destination's response or error": the list carries `path` and
    `error_message` from the primary event (response, else error); the detail
    carries the full response and `error_category`. I read that as enough.
  - `channel_id` not a UUID: the context drops it silently; the spec's
    conventions make a bad query parameter 400. I chose 400.
  - `channel_id` naming another project's channel gives an empty page, not 404.
  - Headers are redacted at storage time by the handler; the view passes them
    through.
  - `request` / `response` / `timing` are `null` when a request has no event yet
    (pending).

## CHANNEL-04 Editor can edit a channel

- Status: done
- Routes: PUT /api/projects/:project_id/channels/:id
- Status codes: 200; 403 `forbidden` (viewer etc.); 404 is never returned (a
  free id creates); 409 `concurrent_edit` (stale `lock_version`, or another
  write mid-request); 409 `id_taken`; 422 `invalid` as in CHANNEL-01.
- Request fields: as CHANNEL-01. Full replace: a key left out takes its default
  (`enabled` true, `client_auth_method_ids` [], destination null).
- Response fields: as CHANNEL-01.
- Migrations: none.
- Authorisation: as CHANNEL-01 (`:create_channel` and `:update_channel` have the
  same rule, so one permission covers create and replace).
- Unsure about:
  - Full replace vs. merge for keys left out. PUT is "create or replace" in the
    spec, so I chose full replace. A client that only wants to flip `enabled`
    must send the whole configuration.
  - A body that changes nothing writes nothing (no audit, no `lock_version`
    bump), per the idempotent-writes convention. I detect this by comparing the
    fields and the auth method sets before calling `update_channel/3`.
  - Replacing the auth method set: kept rows are kept, removed rows are marked
    `delete`, new ones added, as the LiveView form does.

## CHANNEL-05 Editor can turn a channel off and on

- Status: done
- Routes: PUT /api/projects/:project_id/channels/:id (with `enabled`)
- Status codes: as CHANNEL-04. While off, the proxy answers 404 `not_found`.
- Request fields: `enabled` plus the rest of the configuration.
- Response fields: as CHANNEL-01.
- Migrations: none.
- Authorisation: as CHANNEL-04.
- Unsure about:
  - The spec has no separate toggle route; `enabled` is a field of the PUT.
    Options seen: the PUT (chosen, the spec's own), a `PATCH`, or a `/enabled`
    sub-resource. Not adding routes the spec doesn't list.
  - "A disabled channel refuses requests": the existing proxy answers 404 for a
    disabled channel (as for an unknown one), per the spec. Tested end to end.

## CHANNEL-06 Editor can delete a channel

- Status: done
- Routes: DELETE /api/projects/:project_id/channels/:id
- Status codes: 204 no body; 403 `forbidden`; 404 `not_found` (member, no such
  channel in the project); 400 `invalid_parameter`; 409 `scheduled_for_deletion`
  (project); 409 `concurrent_edit` when a request is recorded while it deletes.
- Request fields: none.
- Response fields: none.
- Migrations: none.
- Authorisation: `AuthorizeAction {:project_users, :delete_channel}`, then
  `Target.in_project(..., {:project_users, :delete_channel})` (owner, admin,
  editor); person tokens only.
- Unsure about:
  - The existing `delete_channel/2` deletes the request log in batches outside
    the channel's transaction (the spec's implementation note). I kept that and
    only rescue the `RESTRICT` constraint error as 409, as the spec says. A
    failure after the batches still leaves the history gone; I did not move the
    batches into the transaction, to avoid one long transaction on large logs.
    "Deletion is immediate": there is no scheduled deletion for channels; the
    204 means the channel and log are gone.

## Where I stopped

All six stories are built and tested. Not done:

- No `/api/v3` twin of these routes (see "Version" above).
- `Lightning.Policies.ProjectUsers` still lets the service account through on
  the channel actions; the person-only rule lives in the two controllers. Moving
  it into the policy would change the LiveView-facing rule too, so I left it.
- No unit tests in `test/lightning/` for the new context functions; they are
  covered through the route tests.
- `codes_test.exs` and `SERVICE_ACCOUNTS.md` needed no change (no new codes or
  grants).

## Test run

New tests:

    mix test test/lightning_web/controllers/api/channels/
    28 tests, 0 failures

Nearby existing tests (channel context, proxy plugs, channel LiveViews, all API
guards and API controllers):

    mix test test/lightning/channels_test.exs test/lightning/channels \
      test/lightning_web/plugs test/lightning_web/live/channel_live \
      test/lightning_web/live/channel_request_live test/lightning_web/api \
      test/lightning_web/controllers/api
    993 tests, 0 failures

    mix test test/lightning_web/controllers/project_mfa_enforcement_test.exs \
      test/lightning_web/auth_test.exs
    57 tests, 0 failures

`mix credo --strict` on the new and changed files: no issues. Build compiles
with no warnings.
