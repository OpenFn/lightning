# DECISIONS: area PROFILE (managing your own account)

Built against `OpenFn/lightning-api-spec` at `cd7628a`, from Lightning
`4103af7`. Routes follow `spec/account.md` and `spec/users.md`; where the spec
left something open, the choice is under "Unsure about".

## Shared decisions (apply to every story)

- **Paths.** The spec gives `/api/me/...`, `PATCH /api/users/:id` and
  `DELETE /api/users/:id`, so they are under `/api`, not `/api/v3`.
  `.claude/rules/api.md` freezes v2 shapes but allows new endpoints, new
  optional inputs and new response fields, and every change here is one of
  those. The existing `/api/v3/me`, `/api/v3/me/tokens` and
  `/api/v3/me/memberships` are left as they were.
- **Session tokens.** Most of the plumbing already existed
  (`LightningWeb.SessionToken`, `POST/GET/DELETE /api/session`).
  `PersonOrServiceAccountAuth` now marks a request it authenticated by session
  cookie with `assigns.session_token`. That's how a route tells a session from a
  personal access token (PAT).
- **Step-up (`auth.sudo_expired`).** The spec says to post `password` or
  `mfa_code` to `POST /api/session` again while signed in, but that wasn't
  built, so I built it. It stores the existing sudo token (the one the LiveView
  sudo pages use, valid five minutes) in the session, so a step-up on either
  side counts on both. It answers 201 with the session and a new
  `stepped_up_until` field (`null` when not stepped up). It counts against the
  sign-in attempt limit (`SignInAttempts`). A backup code can't be used to step
  up, matching the LiveView. Helper: `LightningWeb.API.StepUp`.
- **New response code** `step_up_required` (403), as `spec/errors.md` lists
  (Planned). Added to `LightningWeb.API.Codes` and `codes_test.exs`.
- **Token kinds.** Routes that need a person at the keyboard (session only)
  answer a PAT with 403 `forbidden`. A session that hasn't stepped up gets 403
  `step_up_required`. The service account and the GitHub sync token can't reach
  any `/api/me` route (`Policies.Users :read_own_account`, 403 `forbidden`).
  That covers `auth.missing_grant` here: a PAT holds every grant, and the token
  kinds that don't are refused.
- **Cross-cutting `role.none`, `auth.mfa_missing`,
  `project.scheduled_for_deletion`.** None of these stories is project-scoped,
  so none applies.
- **API.md** has a row for every new route. The grant-column test only allows
  "Session only" and doesn't let me write "stepped up", so the step-up need is
  documented in the controller moduledocs.
- **Sentinel sweep** (`test/lightning_web/api/sentinel_sweep_test.exs`): I added
  expectations for the new session-only routes, `/api/instance` and
  `/api/confirmations`. I also excluded `/api/me/tokens/:id` from the stranger
  table: it sits under the caller's own account, so a malformed id is a 400 for
  them, not a 403.
- **Existing session tests** (`session/signing_in_test.exs`,
  `reading_and_signing_out_test.exs`) compare the whole body, so I edited them
  to include the new `stepped_up_until: null`. I didn't weaken any assertion.

## PROFILE-01 User can change their name

- Status: done
- Routes: PATCH /api/users/:id
- Status codes: 200 with the user; 403 `forbidden` for any id but your own (also
  an unknown or malformed id, checked before the lookup); 422 `invalid`
  (`unknown_key` for a key a person may not change, `role` included; `required`
  for a blank name); 409 `concurrent_edit` if the account is deleted mid-write.
- Request fields: `first_name`, `last_name`, `contact_preference`
  (`critical`/`any`); also `experimental_features`, `email`, `password`,
  `current_password` (see other stories).
- Response fields: the `GET /api/users/:id` shape: `type`, `id`,
  `attributes {email, first_name, last_name, role}`, `links.self`.
- Migrations: none
- Authorisation: `UserController.authorize_own_or_operator`. A `%User{}` caller
  passes only when the path id is their own id. Everyone else goes through
  `AuthorizeAction {:users, :write_users}` as before. Works with a PAT or a
  session token. The names change is audited (`user` `updated`) with the person
  as actor.
- Unsure about: whether a person's update belongs on `PATCH /api/users/:id` or
  on a `/api/me` route. I followed the spec (`users.md`, "planned additional
  scope"). I also wasn't sure about reading the user afresh before writing, so a
  deleted account answers `concurrent_edit`. I chose to, because the spec asks
  for 409 here and the caller's copy dates from authentication.

## PROFILE-02 User can change their email address

- Status: done
- Routes: PATCH /api/users/:id (body `email`) POST /api/confirmations
  (unconfirmed account correcting its address)
- Status codes: PATCH: 200 with the user, still on the old email; 403
  `forbidden` with a PAT; 403 `step_up_required` on a session that hasn't
  stepped up (both before the body is checked); 422 `invalid` with `unchanged`
  or `taken` at `#/email`; 503 `service_unavailable` if the email can't be sent.
  POST /api/confirmations: 202; 429 `too_many_requests` with `retry-after: 900`
  after three in 15 minutes; 403 `forbidden` for a confirmed account; 422 for a
  bad, taken or unchanged address; 400 `malformed` for a non-object body.
- Request fields: `email`. On `/api/confirmations`: `email` (optional).
- Response fields: user as in PROFILE-01. `GET /api/me` shows `pending_email` (a
  session token only).
- Migrations: none
- Authorisation: own id plus a stepped-up session token (`StepUp.require/1`).
  The change only takes effect when the person follows the link sent to the new
  address (`Accounts.request_email_update/2`); the old address gets a warning.
  The existing `/profile/confirm_email/:token` page applies it.
- Unsure about:
  - The `auth.unconfirmed` scenario. A session shut out pending confirmation is
    refused by the main API pipeline, and the spec says no route covers the
    confirmation screen's correction. Options: let `PATCH /api/users/:id` accept
    a `confirmation_required` session; add a new `PUT /api/session/email`; or
    extend `POST /api/confirmations` ("resend a confirmation") with an `email`
    for a signed-in unconfirmed session. I chose the last: it is a
    session-route, it is about the confirmation email, and it reuses the
    rate-limited `Accounts.request_email_correction/2`. A confirmed account is
    refused there (403) so it can't skip the step-up.
  - Without a session, `POST /api/confirmations` answers 202 whatever the body
    holds, unknown keys included, so it can't be used to find accounts. With a
    session it refuses unknown keys.
  - `retry-after` is the full 15-minute window (900), because the limiter
    (Hammer) doesn't report the time left.
  - I didn't build `PUT /api/confirmations/:token` (Private in the spec). The
    emailed link still goes to the existing LiveView route, which satisfies
    "takes effect only after confirming".

## PROFILE-03 User can change their password

- Status: done
- Routes: PATCH /api/users/:id (body `password`, `current_password`)
- Status codes: 200; 403 `forbidden` with a PAT; 403 `step_up_required` without
  a step-up; 422 `invalid` with `required` or `mismatch` at
  `#/current_password`, or password length errors at `#/password`.
- Request fields: `password` (12 to 72 characters), `current_password`.
- Response fields: user as in PROFILE-01.
- Migrations: none
- Authorisation: own id plus a stepped-up session token.
  `Accounts.change_own_password/4` revokes every other token the person holds
  (other sessions, sudo tokens, PATs, reset links) in the same transaction,
  keeps the session that made the change, and audits `password_changed`. Sending
  the current password changes and revokes nothing.
- Unsure about: the story says "requires the current password", but the spec
  takes a stepped-up session instead. The step-up can be done with an MFA code,
  which doesn't prove the password. I chose to require both a step-up (spec) and
  `current_password` in the body (story). `current_password` is a new key that
  isn't in the spec. An account with no password (provider-only) can set its
  first one without it, as the spec allows.

## PROFILE-04 User can enable multi-factor authentication

- Status: done
- Routes: POST /api/me/mfa PUT /api/me/mfa
- Status codes: POST 201; PUT 200; 403 `forbidden` with a PAT; 422 `invalid`
  with `mismatch` at `#/code` ("invalid code"), `required` or `format` at
  `#/secret` or `#/code`, `unknown_key`.
- Request fields: PUT `{secret, code}`; POST takes no body.
- Response fields: POST `{secret, otpauth_uri}`; PUT
  `{enabled, backup_codes: [{code, used_at}]}`.
- Migrations: none
- Authorisation: session token only. The first time it is turned on, ten backup
  codes are created (`Accounts.upsert_user_totp/2`) and the session is stepped
  up, so the app can show them.
- Unsure about: how the secret travels. The spec doesn't say. I chose base32
  without padding (what authenticators use, and what's in the `otpauth_uri`).
  The client sends it back unchanged on PUT, and nothing is stored until then.
  PUT always returns the codes; the spec only says it "answers 200 with the
  settings".

## PROFILE-05 User can view their MFA backup codes

- Status: done
- Routes: GET /api/me/mfa
- Status codes: 200; 403 `forbidden` with a PAT.
- Request fields: none
- Response fields: `{enabled, backup_codes}`.
- Migrations: none
- Authorisation: session token. `backup_codes` is `null` unless the session is
  stepped up (`auth.sudo_expired`). The person re-enters their password or an
  MFA code on `POST /api/session` first.
- Unsure about: whether `auth.sudo_expired` should refuse with 403
  `step_up_required` or answer with the codes withheld. The spec says
  `backup_codes` is `null` without a step-up, so I followed it; the client knows
  to step up from the `null`.

## PROFILE-06 User can regenerate their MFA backup codes

- Status: done
- Routes: POST /api/me/mfa/backup_codes
- Status codes: 201 with the settings and new codes; 403 `forbidden` with a PAT;
  403 `step_up_required` without a step-up; 404 `not_found` when MFA is off.
- Request fields: none
- Response fields: `{enabled, backup_codes}`.
- Migrations: none
- Authorisation: session token, stepped up. The old codes stop working straight
  away (`Accounts.regenerate_user_backup_codes/1` replaces the association), and
  the tests check an old code is refused.
- Unsure about: the answer when MFA is off. The spec only says "the route should
  check". Options: 404, 409, or 422 `not_allowed`. I chose 404 `not_found`: with
  MFA off there are no backup codes to replace, and no body field to point a 422
  at.

## PROFILE-07 User can disable multi-factor authentication

- Status: done
- Routes: DELETE /api/me/mfa
- Status codes: 204; 403 `forbidden` with a PAT; 403 `step_up_required` without
  a step-up. Also 204 when MFA is already off.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token, stepped up (as the spec says, though the story
  lists no scenario).
- Unsure about: whether to require the step-up, since the story has no scenario
  for it and the LiveView doesn't today. I followed the spec. The backup codes
  are left in place, as `Accounts.delete_user_totp/1` does.

## PROFILE-08 User can create a personal access token

- Status: done
- Routes: POST /api/me/tokens GET /api/me/tokens
- Status codes: POST 201; GET 200; POST with a PAT 403 `forbidden`, on a session
  that hasn't stepped up 403 `step_up_required`.
- Request fields: none (unknown keys get 422 `unknown_key`).
- Response fields: `{id, token, inserted_at, last_used_at}`. `token` is whole
  only in the POST answer; GET masks it to the first five and last five
  characters.
- Migrations: none
- Authorisation: POST is session-only and stepped up; GET takes a session token
  or a PAT. Added `Accounts.create_api_token/1`, which returns the stored entry,
  so the id comes back too.
- Unsure about: the masking. The spec says "first and last few characters", so I
  chose five and five with an ellipsis. GET isn't paged (spec); the paged v3
  list is left unchanged.

## PROFILE-09 User can delete a personal access token

- Status: done
- Routes: DELETE /api/me/tokens/:id
- Status codes: 204; 404 `not_found` for someone else's token, a token of
  another kind, or an unknown id; 400 `invalid_parameter` (`path` `id`) for a
  non-UUID.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: a PAT or session token, on your own tokens only
  (`Accounts.get_own_api_token/2` filters by user and `api` context). A token
  can delete itself. Bearer auth looks the token up on every request, so a
  deleted token is refused (401 `invalid_token`) on the next one, as tested.
- Unsure about: 404 vs 403 for another person's token. The spec says 404, and
  the parent is your own account, so 404 tells nothing about other people.

## PROFILE-10 User can connect their GitHub account

- Status: done
- Routes: GET /api/instance (`github_sync`, `github_connect_url`)
- Status codes: 200 (no token needed).
- Request fields: none
- Response fields: `needs_setup`, `allow_signup`, `url`, `release`,
  `admin_email`, `purge_deleted_after_days`, `sign_in_providers`,
  `ai_assistant`, `github_sync`, `github_connect_url`.
- Migrations: none
- Authorisation: none. Connecting itself is the browser redirect through GitHub
  to the existing `/oauth/github/callback`; the spec calls this a misfit for an
  API route. `instance.feature_off`: when the GitHub App isn't configured,
  `github_sync` is `false` and `github_connect_url` is `null`, so nothing is
  offered. `GET /api/me` (session) shows `github.connected` and `expires_at`.
- Unsure about: whether "connect" needed its own API route. The spec has none:
  connecting is a browser flow started from `github_connect_url`. So I built
  `GET /api/instance` to deliver that URL. I filled every field of it roughly
  from the implementation note, but only the GitHub fields and `needs_setup` are
  checked closely. `sign_in_providers[].kind` is always `external`, and
  `release.label` falls back to the app version.
  `VersionControl.github_enabled?/0` returns a truthy value, not a boolean, so
  the route converts it (a test caught this).

## PROFILE-11 User can disconnect their GitHub account

- Status: done
- Routes: DELETE /api/me/github_connection
- Status codes: 204 (also when GitHub can't be reached, or nothing was
  connected); 403 `forbidden` with a PAT.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token only.
  `VersionControl.delete_github_oauth_grant/1` asks GitHub to revoke and clears
  the token either way.
- Unsure about: `delete_github_oauth_grant/1` logs at `error` level when GitHub
  can't be reached, which goes to Sentry. I left it alone, since it isn't my
  code. No audit event is recorded, as today.

## PROFILE-12 User can opt in to experimental features

- Status: done
- Routes: PATCH /api/users/:id (body `experimental_features`) GET /api/me (reads
  it back, session token)
- Status codes: 200; 422 `invalid` with `type` at `#/experimental_features` for
  a non-boolean.
- Request fields: `experimental_features` (boolean).
- Response fields: user; `GET /api/me` shows `experimental_features`.
- Migrations: none (stored in `users.preferences`).
- Authorisation: own id, with either a PAT or a session token.
- Unsure about: the spec lists this as planned for either token, so a PAT is
  allowed. The switch isn't audited, since the audit only records a fixed list
  of user fields.

## PROFILE-13 User can delete their own account

- Status: done
- Routes: DELETE /api/users/:id
- Status codes: 204; 403 `forbidden` for another id, or a PAT; 403
  `step_up_required` without a step-up; 422 `invalid` with `not_allowed` at
  `path` `id` for a superuser (`actor.superuser`); 409 `scheduled_for_deletion`
  if already scheduled (service account path).
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: own id plus a stepped-up session token.
  `Accounts.schedule_user_deletion/2` disables the account, sets
  `scheduled_deletion`, revokes every session and token in one transaction,
  hangs up sockets and emails the person. The existing purge job removes the
  account later, with its credentials. The response also ends the current
  session cookie. The service account can use the same route with `users:write`.
- Unsure about: the spec's version needs the person to confirm by email in the
  LiveView. The API uses the stepped-up session as confirmation and passes the
  user's own email. The deletion isn't audited (`schedule_user_deletion/2` takes
  no actor). I left that as it is today.

## Where I stopped

All 13 stories are built and tested. Not done, or only partly:

- `PUT /api/confirmations/:token` (spec, Private) isn't built. Confirming a new
  email still goes through the existing LiveView link.
- `GET /api/me` leaves out `identities`, `ai_disclaimer_accepted_at` and
  `consent`, which Lightning doesn't store yet.
- `GET /api/instance` hasn't been tested field by field beyond the GitHub
  fields.
- No audit events for token create/delete, MFA changes, GitHub disconnect or
  self-deletion. The spec's implementation notes say none exist today, and I
  didn't add any.
- The step-up uses the existing five-minute sudo token, and `stepped_up_until`
  is worked out from its `inserted_at`.
- The container clock looked unreliable, so I paced the time box by the work
  done rather than by `date -u`.

## Test run

`mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/accounts_test.exs test/lightning_web/live/profile_live_test.exs`
→ 861 tests, 0 failures.

New tests only: `mix test test/lightning_web/controllers/api/me` → 44 tests, 0
failures.

`mix credo --strict --all`: no findings in the changed files.
`MIX_ENV=test mix compile`: no warnings.
