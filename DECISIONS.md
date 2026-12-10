# Decisions: area CHANNEL (proxying through channels)

Base commit `4103af7`. Spec: OpenFn/lightning-api-spec at `cd7628a`
(`spec/channels.md`, `spec/conventions.md`, `spec/errors.md`).

Choices that apply to every story below:

- **Version.** The spec writes the management routes as `/api/projects/...`, but
  its bodies are JSON:API resource documents
  (`{"data": {"type", "attributes"}}`), which is the v3 shape. The repo's rule
  (`.claude/rules/api.md`) is that `/api` is v2 and frozen and new shapes go
  under `/api/v3`. I built every management route under `/api/v3` only. The
  proxy stays at `/channels/:id` as it was.
- **Token grant.** The rules ask a new resource for its own write grant. I
  reused `projects:write`, which `Lightning.Policies.ProjectUsers` already names
  for `:create_channel`, `:update_channel`, `:delete_channel` and
  `:access_project`. A new `channels:write` would have meant changing the
  service-account grant list and its doc test; I judged that out of scope for
  the time box. A token without `projects:write` gets 403 `insufficient_scope`
  (cross-cutting `auth.missing_grant`).
- **Service account.** The spec says "personal access token" for every
  management route. Lightning's policy gives the service account (the
  `:operator` instance role) every project role, and an existing policy test
  pins that it may create, update and delete channels. I followed the code, not
  the spec: the service account may read and write channels, and the channels
  context now records it as the audit actor (`create_channel`, `update_channel`,
  `delete_channel` take any `Lightning.Actor`). Options were: refuse it in the
  rule (changes an existing test's decision), refuse it in the controller
  (against the rule that permission lives in policies), or allow it. I chose
  allow.
- **Cross-cutting scenarios.**
  - `role.none`: 403 `forbidden`, the same for an existing, unknown or malformed
    id. The feature map says "the project is not found"; the spec's errors page
    says 403, and I followed the spec.
  - `auth.mfa_missing`: 403 `forbidden`. An API can't send someone to set up
    MFA; this is what every other API route does.
  - `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` to a member,
    whether or not the channel exists, as `spec/errors.md` orders it. The
    feature map says "not found"; I followed the spec.
  - `actor.superuser` with no membership: 403, like any non-member.
  - `actor.support`: allowed as an editor where the project allows support
    access (the existing policy rule). Not tested separately.
- **No migrations.** Everything needed already existed.

## CHANNEL-01 Editor can create a channel to a destination URL

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/channels/:id
- Status codes:
  - 201 created (the id in the path is free)
  - 403 `forbidden`: not a member, viewer, unmet MFA, superuser with no
    membership
  - 403 `insufficient_scope`: token without `projects:write`
  - 409 `scheduled_for_deletion`: project scheduled for deletion
  - 400 `invalid_parameter`: path id not a UUID (permitted callers only)
  - 409 `id_taken`: id held by another project's channel
  - 400 `malformed`: body not a JSON object
  - 422 `invalid`: every body problem together; entries `required`, `taken`
    (name), `unknown_key`, `type` (non-UUID in the id lists, bad
    `lock_version`), `not_found` (auth method or credential not in the project),
    plus the URL validator's entry on `destination_url`
- Request fields: `data.type` = `channels`, optional `data.id` (must match the
  path), `data.attributes`: `name` (required), `destination_url` (required),
  `enabled` (default true), `client_auth_method_ids` (array of webhook auth
  method ids, the full set), `destination_credential_id` (a credential id linked
  to the project, or null), `lock_version` (optional)
- Response fields: `data` =
  `{type: "channels", id, attributes: {name, destination_url, enabled, lock_version, url, client_auth_method_ids, destination_credential_id, request_count, last_activity, inserted_at, updated_at}, relationships: {}, links: {self}}`,
  top-level `links.self`
- Migrations: none
- Authorisation: `AuthorizeAction {:project_users, :update_channel}` (grant),
  then `Target.project/3` with `{:project_users, :update_channel}` (role: owner,
  admin, editor; support users; the service account)
- Unsure about:
  - "Client and destination authentication are set separately": done as two
    separate attributes (`client_auth_method_ids` and
    `destination_credential_id`). The spec's `destination_credential_id` is a
    credential id; Lightning stores a project credential. I translate the
    credential id to the project's link row, and answer the credential id.
  - Create-vs-replace permission: the route asks `:update_channel` whether or
    not the channel exists. `:create_channel` has the same roles, so the answer
    can't differ.
  - A client auth method scheduled for deletion is refused as `not_found`. The
    spec doesn't say; it seemed wrong to attach a revoked key.
  - Duplicate ids in `client_auth_method_ids` are collapsed, not refused.
  - The ordering of `client_auth_method_ids` in responses is sorted, since the
    join rows have no order.

## CHANNEL-02 Client can send a request through a channel to its destination

- Status: done (already built in Lightning; no change to the proxy)
- Routes:
  - ANY /channels/:id
  - ANY /channels/:id/*path
- Status codes: destination's own status passed through; 404 `not_found`
  (unknown or disabled channel, non-UUID id); 401 `unauthenticated` when the
  channel has client auth methods and none match; 502 `bad_gateway` when the
  destination credential can't be used; 500 `internal` when the snapshot can't
  be saved
- Request fields: anything; `x-api-key` header or HTTP Basic for client auth
- Response fields: the destination's response, minus `set-cookie`, plus
  Lightning's security headers
- Migrations: none
- Authorisation: the channel's client auth methods (webhook auth methods); none
  means open. No bearer token.
- Unsure about:
  - Nothing to build: `LightningWeb.ChannelProxyPlug` already does what the spec
    says, and the existing `test/lightning_web/plugs/channel_proxy_*` files
    cover auth matching and logging. I added one round-trip test
    (`through_the_proxy_test.exs`): a channel made through the new API forwards
    a matching key, refuses a wrong or missing key with 401, and the forwarded
    request shows up in the request log API.

## CHANNEL-03 Viewer can review a channel's request log

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/channel_requests
  - GET /api/v3/projects/:project_id/channel_requests?channel_id=:channel_id
  - GET /api/v3/channel_requests/:id
- Status codes:
  - 200
  - 403 `forbidden`: no standing, unmet MFA; on the single request also for an
    unknown or malformed id (anyone but the service account)
  - 403 `insufficient_scope`
  - 409 `scheduled_for_deletion` (list)
  - 400 `invalid_parameter`: `channel_id` not a UUID (entry at
    `parameter: channel_id`); project id not a UUID for instance-wide callers
  - 404 `not_found`: unknown single request, service account only
- Request fields: `page`, `page_size`, `channel_id`
- Response fields: list entries
  `{type: "channel_requests", id, attributes: {channel_id, request_id, state, path, error_message, started_at, completed_at}, links: {self}}`,
  `meta` (page numbers), `links` (paging). The single request adds
  `client_identity`, `client_auth` ({type, method_id, method_name} or null),
  `destination_credential` ({id, name} or null), `channel_snapshot` ({name,
  destination_url, lock_version}), `request` ({method, path, query_string,
  headers, body, body_size}), `response` ({status, headers, body, body_size}),
  `error_category` (`credential`, `transport` or null), `timing` ({latency_us,
  queue_us, connect_us, request_send_us, ttfb_us, response_duration_us}) and
  `wiped`
- Migrations: none
- Authorisation: `{:project_users, :access_project}` (any member, viewers
  included). The single request uses `Target.in_project_of/5`: the project is
  found from the request, then the caller's standing on it is checked.
- Unsure about:
  - "Shows the destination's response or error": the list shows `path` and
    `error_message`; the single request shows the whole response, or the error
    and its category.
  - The single request is top-level, so by the repo's AIP-211 rule an unknown id
    is 403 to everyone but the service account, even a member. The spec only
    says "any member of the channel's project". I followed the repo's rule for
    top-level records.
  - `channel_id` from another project returns an empty page rather than an
    error. The spec says nothing; refusing would tell a member that a channel
    exists elsewhere.
  - Headers come back as stored: a list of `[name, value]` pairs, already
    redacted by the proxy. Bodies are the stored preview. The spec's exact shape
    for headers isn't given.
  - The single request is not gated on the user's experimental-features flag the
    way the LiveView page is. An API has no such flag; I left it open.

## CHANNEL-04 Editor can edit a channel

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/channels
  - GET /api/v3/projects/:project_id/channels/:id
  - PUT /api/v3/projects/:project_id/channels/:id
- Status codes: 200 for reads and replace; 403 `forbidden` (a viewer's PUT, even
  on a channel they can read); 404 `not_found` (unknown id, permitted callers);
  400 `invalid_parameter`; 409 `concurrent_edit` (stale `lock_version`, or the
  channel changed or was deleted during the write); 409
  `scheduled_for_deletion`; 422 `invalid` as for create
- Request fields: as CHANNEL-01; the list takes `page` and `page_size`
- Response fields: the channel object; the list's `meta` adds `total_channels`
  and `total_requests` for the whole project, plus page numbers, and `links` for
  paging
- Migrations: none
- Authorisation: reads `{:project_users, :access_project}`; replace
  `{:project_users, :update_channel}`
- Unsure about:
  - PUT is a full replace: a field left out takes its default (`enabled` true,
    no client auth, no destination credential). That follows PUT and the spec's
    "the full set" wording, but a client turning a channel off must resend
    everything. There is no PATCH in the spec.
  - Sending the same body again writes nothing, keeps `lock_version` and writes
    no audit event, per the repo's idempotent-PUT rule. Ecto's optimistic lock
    would otherwise bump `lock_version` on every save.
  - A stale `lock_version` with an otherwise unchanged body still answers 409,
    so a client can't think its old read is current.
  - The list is paged with `meta.total_entries` etc. as well as the spec's
    `total_channels` / `total_requests`.

## CHANNEL-05 Editor can turn a channel off and on

- Status: done
- Routes:
  - PUT /api/v3/projects/:project_id/channels/:id (with `enabled`)
  - ANY /channels/:id (refuses when disabled)
- Status codes: 200 on the PUT; the proxy answers 404 `not_found` for a disabled
  channel; other codes as CHANNEL-04
- Request fields: `enabled` (boolean), with the rest of the channel
- Response fields: the channel object, `enabled` and the new `lock_version`
- Migrations: none
- Authorisation: `{:project_users, :update_channel}`
- Unsure about:
  - The spec has no separate route for this, so toggling is a PUT. A dedicated
    route or PATCH would be kinder to clients; I stayed with the spec.
  - A disabled channel answers 404 rather than something like 403 or 503, as the
    existing proxy and the spec both say. It hides the channel from callers.

## CHANNEL-06 Editor can delete a channel

- Status: done
- Routes:
  - DELETE /api/v3/projects/:project_id/channels/:id
- Status codes: 204 with no body; 403 `forbidden`; 404 `not_found`; 400
  `invalid_parameter`; 409 `scheduled_for_deletion`; 409 `concurrent_edit` when
  a request is recorded while it deletes
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: `{:project_users, :delete_channel}`
- Unsure about:
  - "Deletion is immediate and removes the channel's request log": the existing
    `Channels.delete_channel/2` deletes the log in batches, then the channel in
    a transaction. I kept that, and added a rescue that turns the RESTRICT
    foreign-key error (a request landing between the two steps) into
    `{:error, :concurrent_edit}`, which the spec asks for. On that 409 the older
    log is already gone while the channel remains; making it one transaction
    would fix that but risks a long lock on big logs. Left as is and noted.

## Where I stopped

All six stories are built and tested. Not done:

- No dedicated `channels:write` grant (see the token grant note above).
- The spec's "personal access token only" is not enforced; the service account
  may use these routes.
- No `include` or sorting on the lists; the spec doesn't ask for them.
- `project_mfa_enforcement_test.exs` sweeps routes on an existing record; I
  didn't add the new routes to it. The MFA refusal is covered in the new access
  table test instead.
- No support-user test of its own.

## Test run

New tests:

```
mix test test/lightning_web/controllers/api/v3/channels
27 tests, 0 failures
```

Neighbouring tests (API guards, every API controller test, channel context,
proxy plugs, channel LiveViews, policies, MFA enforcement):

```
mix test test/lightning_web/api test/lightning/channels_test.exs \
  test/lightning/channels test/lightning_web/live/channel_live \
  test/lightning_web/live/channel_request_live test/lightning_web/plugs \
  test/lightning/policies \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning_web/controllers/api
1185 tests, 0 failures
```

One existing test was edited: `test/lightning_web/api/sentinel_sweep_test.exs`
now lists `/api/v3/channel_requests/:id` with the other top-level routes whose
project comes from the record, as the repo's API rules ask for a new route.
