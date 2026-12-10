# Frozen checks: area CHANNEL

Black-box ExUnit checks for the six CHANNEL stories, written against
OpenFn/lightning-api-spec at `cd7628a24bd63ed418c1f43dadab5197cdb7548f` and
compiled and run at lightning `4103af7fadf64609f262cfd40ed23d3576b35f47`.

Every test drives the spec's HTTP routes, seeds data only with
`Lightning.Factories` and base-commit schemas, and reads back only base-commit
tables (`channels`, `channel_auth_methods`, `channel_requests`,
`channel_events`). Helpers used from `test/support` (`assert_problem/3`,
`with_service_account/2`) exist at the base commit; the small per-file helpers
are inlined.

Result at base: **33 tests, 3 pass, 30 fail.** The three that pass are the proxy
(`/channels/:id/*path`), which is Public and already built. Every
`/api/projects/:project_id/channels*` and `/api/channel_requests*` route is
Private and not yet routed, so those answer the catch-all 404.

## Tests

| Story      | Line                                   | Test                                                                                                        | File                | Passes at base |
| ---------- | -------------------------------------- | ----------------------------------------------------------------------------------------------------------- | ------------------- | -------------- |
| CHANNEL-01 | `story`                                | CHANNEL-01 story an editor creates a channel to a destination URL at the id they chose                      | channel_01_test.exs | no             |
| CHANNEL-01 | `req:1`                                | CHANNEL-01 req:1 client and destination authentication are set separately                                   | channel_01_test.exs | no             |
| CHANNEL-01 | `cross:role.none`                      | CHANNEL-01 cross:role.none a non-collaborator can't create a channel and hears forbidden                    | channel_01_test.exs | no             |
| CHANNEL-01 | `cross:auth.mfa_missing`               | CHANNEL-01 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused            | channel_01_test.exs | no             |
| CHANNEL-01 | `cross:project.scheduled_for_deletion` | CHANNEL-01 cross:project.scheduled_for_deletion creating a channel in a project being deleted is refused    | channel_01_test.exs | no             |
| CHANNEL-01 | `cross:auth.missing_grant`             | CHANNEL-01 cross:auth.missing_grant a token without the grant can't create a channel                        | channel_01_test.exs | no             |
| CHANNEL-02 | `story`                                | CHANNEL-02 story a client's request goes to the destination and its answer comes back                       | channel_02_test.exs | yes            |
| CHANNEL-02 | `req:1`                                | CHANNEL-02 req:1 a client must match one of the channel's auth methods, if it has any                       | channel_02_test.exs | yes            |
| CHANNEL-02 | `req:2`                                | CHANNEL-02 req:2 each forwarded request is logged with its outcome                                          | channel_02_test.exs | yes            |
| CHANNEL-02 | `cross:project.scheduled_for_deletion` | CHANNEL-02 cross:project.scheduled_for_deletion a channel in a project being deleted is not found           | channel_02_test.exs | no             |
| CHANNEL-03 | `story`                                | CHANNEL-03 story a viewer lists a channel's request log                                                     | channel_03_test.exs | no             |
| CHANNEL-03 | `req:1`                                | CHANNEL-03 req:1 the log shows the destination's response or the error                                      | channel_03_test.exs | no             |
| CHANNEL-03 | `cross:role.none`                      | CHANNEL-03 cross:role.none a non-collaborator can't read the log and hears forbidden                        | channel_03_test.exs | no             |
| CHANNEL-03 | `cross:auth.mfa_missing`               | CHANNEL-03 cross:auth.mfa_missing a viewer without MFA on a project that requires it is refused             | channel_03_test.exs | no             |
| CHANNEL-03 | `cross:project.scheduled_for_deletion` | CHANNEL-03 cross:project.scheduled_for_deletion the log of a project being deleted is refused               | channel_03_test.exs | no             |
| CHANNEL-03 | `cross:auth.missing_grant`             | CHANNEL-03 cross:auth.missing_grant a token without the grant can't read the log                            | channel_03_test.exs | no             |
| CHANNEL-04 | `story`                                | CHANNEL-04 story an editor edits a channel's configuration                                                  | channel_04_test.exs | no             |
| CHANNEL-04 | `cross:role.none`                      | CHANNEL-04 cross:role.none a non-collaborator can't edit a channel and hears forbidden                      | channel_04_test.exs | no             |
| CHANNEL-04 | `cross:auth.mfa_missing`               | CHANNEL-04 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused            | channel_04_test.exs | no             |
| CHANNEL-04 | `cross:project.scheduled_for_deletion` | CHANNEL-04 cross:project.scheduled_for_deletion editing a channel in a project being deleted is refused     | channel_04_test.exs | no             |
| CHANNEL-04 | `cross:auth.missing_grant`             | CHANNEL-04 cross:auth.missing_grant a token without the grant can't edit a channel                          | channel_04_test.exs | no             |
| CHANNEL-05 | `story`                                | CHANNEL-05 story an editor turns a channel off and back on                                                  | channel_05_test.exs | no             |
| CHANNEL-05 | `req:1`                                | CHANNEL-05 req:1 a disabled channel refuses requests                                                        | channel_05_test.exs | no             |
| CHANNEL-05 | `cross:role.none`                      | CHANNEL-05 cross:role.none a non-collaborator can't turn a channel off and hears forbidden                  | channel_05_test.exs | no             |
| CHANNEL-05 | `cross:auth.mfa_missing`               | CHANNEL-05 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused            | channel_05_test.exs | no             |
| CHANNEL-05 | `cross:project.scheduled_for_deletion` | CHANNEL-05 cross:project.scheduled_for_deletion turning off a channel in a project being deleted is refused | channel_05_test.exs | no             |
| CHANNEL-05 | `cross:auth.missing_grant`             | CHANNEL-05 cross:auth.missing_grant a token without the grant can't turn a channel off                      | channel_05_test.exs | no             |
| CHANNEL-06 | `story`                                | CHANNEL-06 story an editor deletes a channel                                                                | channel_06_test.exs | no             |
| CHANNEL-06 | `req:1`                                | CHANNEL-06 req:1 deletion is immediate and removes the channel's request log                                | channel_06_test.exs | no             |
| CHANNEL-06 | `cross:role.none`                      | CHANNEL-06 cross:role.none a non-collaborator can't delete a channel and hears forbidden                    | channel_06_test.exs | no             |
| CHANNEL-06 | `cross:auth.mfa_missing`               | CHANNEL-06 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused            | channel_06_test.exs | no             |
| CHANNEL-06 | `cross:project.scheduled_for_deletion` | CHANNEL-06 cross:project.scheduled_for_deletion deleting a channel in a project being deleted is refused    | channel_06_test.exs | no             |
| CHANNEL-06 | `cross:auth.missing_grant`             | CHANNEL-06 cross:auth.missing_grant a token without the grant can't delete a channel                        | channel_06_test.exs | no             |

## Untestable lines

| Story      | Line                       | Why                                                                                                                                                                                   |
| ---------- | -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CHANNEL-02 | `cross:role.none`          | The proxy has no user actor: a client is identified only by the channel's own auth methods (API key or Basic), never by a Lightning account, so "not a collaborator" can't be set up. |
| CHANNEL-02 | `cross:auth.mfa_missing`   | Same reason: no Lightning user signs the request, so there is no one to be sent to set up MFA.                                                                                        |
| CHANNEL-02 | `cross:auth.missing_grant` | Not done with a token. The spec says the proxy "doesn't use bearer tokens".                                                                                                           |

No story in scope lists its own scenario lines, so there are no `scen:` tests.

## Ambiguous readings chosen

1. **role.none answers 403, not 404.** The cross-cutting scenario says "the
   project is not found", but errors.md says only callers who may learn which
   records exist hear 404, and everyone else hears 403 `forbidden`. A
   non-collaborator holding a personal access token is checked for 403
   `forbidden`.
2. **project.scheduled_for_deletion answers 409 on `/api` routes.** The scenario
   says "not found"; errors.md's order of checks puts 409
   `scheduled_for_deletion` (step 4) after permission, for a project in the
   path. Checked as 409 for a permitted member. `GET /api/channel_requests/:id`
   has no project in the path, so only the list route is checked for CHANNEL-03.
3. **project.scheduled_for_deletion on the proxy answers 404.** channels.md
   gives no rule for this. The scenario's "the project is not found" is read as
   the proxy's "unknown channel" answer, 404 `not_found`, with the destination
   never called and no request logged. This is the weakest reading in the set;
   at base the proxy forwards the request.
4. **auth.mfa_missing answers 403 `forbidden`.** errors.md: `forbidden` is "also
   sent when the project requires MFA you haven't set up".
5. **auth.missing_grant.** Channel routes take only personal access tokens,
   which carry no grants, and no scope covers channels. Two callers are used:
   the service account with every scope it can be issued (expected 403
   `forbidden`, "a token kind the route isn't open to", matching how base
   refuses it on other PAT-only routes), and a GitHub sync token for the project
   (expected 403, code `forbidden` or `insufficient_scope`, because
   authentication.md says any other `/api` route answers it `insufficient_scope`
   while errors.md's token-kind rule says `forbidden`). 401 `invalid_token`
   ("this route doesn't accept its kind") was the other possible reading and was
   not chosen.
6. **Request bodies are flat JSON; responses are wrapped in `data`.** The field
   table lists flat keys, as for `PUT /api/projects/:id`; the channel object is
   shown as `{"data": {"type": "channels", "id", "attributes"}}`.
7. **`destination_credential_id` is a credential id**, linked to the project
   through a project credential. The channel object says "a credential linked to
   the project", and the implementation note lists "a project credential id" as
   a difference from the spec.
8. **Client and destination auth set separately (CHANNEL-01 req:1)** is checked
   by creating one channel with only client auth and one with only a destination
   credential, and asserting each echoes only its own setting and stores only
   its own role of `channel_auth_methods` row.
9. **"Turn off and on" (CHANNEL-05)** is a full `PUT` with `enabled`, since the
   spec has no separate route. The body repeats `name` and `destination_url`
   (required) and sends `client_auth_method_ids: []` and
   `destination_credential_id: null` for a channel that has neither.
10. **"Shows the destination's response or error" (CHANNEL-03 req:1)** is
    checked on both routes: the list entry's `error_message`, and the detail's
    `response.status`, `response.body`, `error_message` and `error_category`
    (`econnrefused` is a `transport` error). The detail is read as including
    every list attribute, since it "adds to the list entry".
11. **Order of the request log** is newest first by `started_at`.
12. **Deletion removes the log (CHANNEL-06 req:1)** is checked by row counts in
    `channel_requests` and `channel_events` straight after the 204, plus a 404
    from `GET /api/channel_requests/:id` for a deleted request (the editor may
    learn which records exist in their project) and a 404 from the proxy.
13. **A request the destination can't reach is logged** with a state of `error`,
    `timeout` or `failed` (CHANNEL-02 req:2); the spec lists the states but not
    which one a refused connection gets.
14. **Proxy test bodies** are sent as raw bytes with `content-length` straight
    to `LightningWeb.Endpoint`, the way a real client sends them, as the base
    proxy tests do.
