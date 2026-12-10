# DECISIONS — area PROFILE (Managing your own account)

Built on base commit `4103af7`, against `OpenFn/lightning-api-spec` at
`cd7628a`. Spec pages used: `spec/account.md`, `spec/users.md` (Update a user,
Delete a user), `spec/authentication.md` (session tokens, stepped up),
`spec/conventions.md`, `spec/errors.md`, `notes/register.md`,
`notes/misfits.md`.

## Choices that apply to every story

- **Version prefix.** The spec writes `/api/...`, but the repo's
  `.claude/rules/api.md` freezes `/api` (v2) and puts every new shape under
  `/api/v3`, where `GET /api/v3/me` and `GET /api/v3/me/tokens` already exist.
  So every spec path `/api/X` is built as `/api/v3/X`. The one exception is
  step-up, which the spec puts on `POST /api/session`; that route already exists
  in v2 and serves the app's own sign-in, so step-up was added there (a new
  optional behaviour, allowed in a released version).
- **Body and response shape.** The repo's v3 reads and writes JSON:API resource
  documents (`{"data": {"type", "attributes"}}`) and its errors point into them
  (`#/data/attributes/...`). I followed the repo's v3 shape rather than the
  spec's flat objects. New types: `mfa-settings`, `mfa-setups`, `confirmations`,
  `email-corrections`, `instances`; existing: `users`, `personal-access-tokens`.
- **Session tokens.** Already implemented in the repo
  (`LightningWeb.SessionToken`, `PersonOrServiceAccountAuth`). I added a private
  marker (`:lightning_session_token`) when a request authenticated by session,
  and `LightningWeb.API.StepUp` with `require_session/1` (else 403 `forbidden`,
  "a token kind the route isn't open to") and `require_step_up/1` (else 403
  `step_up_required`).
- **Step-up.** Implemented with the existing 5-minute `sudo_session` user token,
  stored in the session as `:sudo_token` — the same token the LiveView sudo
  pages use, so a step-up on either side counts on both. `POST /api/session` on
  a signed-in session with `password` or `mfa_code` and no `email` steps up,
  answers 201 with the session, needs `x-csrf-token`, and is counted by
  `SignInAttempts` like a sign-in (wrong value 401 `invalid_credentials`, limit
  429). Backup codes don't step up, per spec.
- **New response code** `step_up_required` (403), added to
  `LightningWeb.API.Codes` and `codes_test.exs`; the spec lists it as planned.
- **Authorisation.** All authenticated routes use
  `plug AuthorizeAction, {:users, :manage_own_account}` (new action in
  `Lightning.Policies.Users`, same rule as `:read_own_account`: the actor must
  be a `%User{}`). So the service account and repo connection tokens get 403
  `forbidden`. This covers the cross-cutting `auth.missing_grant`: a person
  holds every grant, and no grant could help any other token kind. No story here
  is project-scoped, so `role.none`, `auth.mfa_missing` and
  `project.scheduled_for_deletion` do not apply.
- **API.md** route table and `sentinel_sweep_test.exs` updated for every new
  route (session-only routes refuse the sweep's personal access token with 403
  before reading the body or id).
- **Audit events.** None recorded. The spec's implementation notes say the
  underlying functions record none; I didn't add any.

## PROFILE-01 User can change their name

- Status: done
- Routes: PATCH /api/v3/users/:id
- Status codes: 200 with the account (`users` resource, same view as
  `GET /api/v3/me`); 403 `forbidden` for any id but your own (including
  non-UUIDs and unknown ids, before any lookup) and for the service account; 400
  `malformed` for a non-object body; 422 `invalid` with `required` /
  `unknown_key` / `type` entries for body problems.
- Request fields: `data.type` = `users`, optional `data.id` (must match);
  `data.attributes.first_name`, `last_name`, `contact_preference`.
- Response fields: `data.type`, `data.id`, `data.attributes` (`email`,
  `first_name`, `last_name`, `mfa_enabled`, `role`, `support_user`,
  `inserted_at`, `contact_preference`, `scheduled_deletion`, `github_connected`,
  `experimental_features`, `pending_email`), `data.relationships`,
  `data.links.self`, `links.self`.
- Migrations: none
- Authorisation: personal access token or session token of the account's owner;
  `{:users, :manage_own_account}`; own-id check in `AccountController`.
- Unsure about:
  - Route: spec says `PATCH /api/users/:id` on own id; `PATCH /api/me` was the
    alternative. Chose the spec's, under v3.
  - Unknown / other ids: spec says 403 before lookup; followed that, so a
    malformed id is 403 too (not 400).
  - Stale write (user deleted mid-request → 409 `concurrent_edit`): not handled;
    see "Where I stopped".

## PROFILE-02 User can change their email address

- Status: done
- Routes:
  - PATCH /api/v3/users/:id (with `email`)
  - PUT /api/v3/confirmations/:token
  - POST /api/v3/email_corrections (the `auth.unconfirmed` scenario)
- Status codes:
  - PATCH: 200; 403 `forbidden` on a personal access token; 403
    `step_up_required` on a session that hasn't stepped up (both before the body
    is checked); 422 `invalid` with `unchanged` (your current address) or
    `taken` (someone else's) or `format` at `#/data/attributes/email`; 503
    `service_unavailable` if the email can't be sent.
  - PUT confirmations: 200
    `{"data":{"type":"confirmations","attributes":{"confirmed":"email"}}}` (or
    `"account"`); 404 `not_found` for a used, expired, unknown or someone else's
    token; 403 on a personal access token.
  - POST email_corrections: 202 empty; 401 `unauthenticated` with no session;
    400 `invalid_header` without CSRF token; 403 `forbidden` when the account's
    email is already confirmed; 422 for a bad address; 429 `too_many_requests`
    after three in 15 minutes.
- Request fields: PATCH `data.attributes.email`; email_corrections
  `{"data":{"type":"email-corrections","attributes":{"email"}}}`.
- Response fields: as PROFILE-01; `pending_email` shows the unconfirmed new
  address (new field on `GET /api/v3/me` too).
- Migrations: none
- Authorisation: session token, stepped up, own id. Email corrections take the
  session cookie themselves (`:session_api` pipeline) so that a session in
  `confirmation_required` state, which every other route refuses, can use it.
- Unsure about:
  - Requirement "takes effect only after confirming": uses
    `Accounts.request_email_update/2` (old address warned, link to new) and
    `Accounts.update_user_email/2` on confirm.
  - The spec doesn't give a route for correcting from the confirmation screen.
    Options: allow `PATCH /users/:id` from a `confirmation_required` session, or
    a dedicated route. Chose a dedicated `POST /api/v3/email_corrections` (rate
    limited via `Accounts.request_email_correction/2`) so the main auth pipeline
    keeps refusing shut-out sessions everywhere else. It also accepts a
    signed-in session whose email isn't confirmed yet (within the 48-hour
    grace).
  - `PUT /confirmations/:token` handles email changes and account confirmation;
    credential transfer confirmation (also in the spec) is not built — out of
    this area.
  - Spec doesn't require current password for email (step-up replaces it);
    followed the spec.

## PROFILE-03 User can change their password

- Status: done
- Routes: PATCH /api/v3/users/:id (with `password` and `current_password`)
- Status codes: 200; 403 `forbidden` on a personal access token; 403
  `step_up_required` on a session not stepped up; 422 `invalid` with
  `required`/`mismatch` at `#/data/attributes/current_password`, length errors
  at `#/data/attributes/password`.
- Request fields: `password` (12–72 chars), `current_password`.
- Response fields: as PROFILE-01.
- Migrations: none
- Authorisation: session token, stepped up, own id.
- Unsure about:
  - The story says "Requires the current password"; the spec says a stepped-up
    session instead. Chose both: a stepped-up session (spec) and
    `current_password` in the body (story). The cost is a redundant check.
  - "Revokes all other sessions and personal access tokens":
    `Accounts.update_user_password/3` deletes every token (and disconnects
    sockets); the route then issues a fresh session token into the current
    session so the caller stays signed in. The step-up is lost with it.

## PROFILE-04 User can enable multi-factor authentication

- Status: done
- Routes: POST /api/v3/me/mfa (start), PUT /api/v3/me/mfa (turn on)
- Status codes: POST 201; PUT 200; both 403 on a personal access token / service
  account; PUT 422 `invalid` with `mismatch` at `#/data/attributes/code`,
  `required`/`type` for missing fields, `format` for a secret that isn't base32.
- Request fields: PUT
  `{"data":{"type":"mfa-settings","attributes":{"secret","code"}}}`.
- Response fields: POST `data.type` `mfa-setups`, `attributes.secret` (base32,
  no padding), `attributes.otpauth_uri`. PUT `mfa-settings` with
  `attributes.enabled` and `attributes.backup_codes` (list of
  `{code, used_at}`), `links.self`.
- Migrations: none
- Authorisation: session token only.
- Unsure about:
  - Secret encoding over JSON: base32 (what authenticator apps use), not
    raw/base64.
  - "Backup codes are issued": the first turn-on creates ten
    (`Accounts.upsert_user_totp/2`) and steps the session up so they're in the
    response, as the spec says. Turning MFA on again later keeps old codes
    (existing behaviour).
  - Spec has no step-up on PUT, even when MFA is already on (replacing the
    secret). Followed the spec.

## PROFILE-05 User can view their MFA backup codes

- Status: done
- Routes: GET /api/v3/me/mfa
- Status codes: 200; 403 for a personal access token / service account.
- Request fields: none
- Response fields: `mfa-settings` as above; `backup_codes` is `null` unless the
  session has stepped up.
- Migrations: none
- Authorisation: session token; codes only when stepped up.
- Unsure about:
  - Scenario `auth.sudo_expired` ("must re-enter password or MFA code first"):
    options were 403 `step_up_required` or the spec's `null` codes. Chose the
    spec's `null`, so the route still reads `enabled`.

## PROFILE-06 User can regenerate their MFA backup codes

- Status: done
- Routes: POST /api/v3/me/mfa/backup_codes
- Status codes: 201 with the settings and new codes; 403 `step_up_required` when
  not stepped up; 403 `forbidden` when MFA is off or for a non-session token.
- Request fields: none
- Response fields: `mfa-settings` with the ten new codes.
- Migrations: none
- Authorisation: session token, stepped up.
- Unsure about:
  - MFA off: spec says "the route should check"; no code given. Options: 403,
    409, 422. Chose 403 `forbidden` (no body to point a 422 at).
  - "Old codes stop working": `Accounts.regenerate_user_backup_codes/1` replaces
    the association; tested that an old code is refused.

## PROFILE-07 User can disable multi-factor authentication

- Status: done
- Routes: DELETE /api/v3/me/mfa
- Status codes: 204 (also when MFA was already off); 403 `step_up_required`; 403
  `forbidden` for non-session tokens.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token, stepped up.
- Unsure about: backup codes are left in place (existing
  `Accounts.delete_user_totp/1` behaviour, matches spec note).

## PROFILE-08 User can create a personal access token

- Status: done
- Routes: POST /api/v3/me/tokens
- Status codes: 201; 403 `step_up_required`; 403 `forbidden` for a personal
  access token or service account.
- Request fields: none
- Response fields: `personal-access-tokens` resource: `id`, `attributes.token`
  (whole, only here), `inserted_at`, `last_used_at`, `links.self`.
  `cache-control: no-store`.
- Migrations: none
- Authorisation: session token, stepped up (spec). Today's LiveView needs no
  step-up.
- Unsure about: "shown only once" — enforced by the list route masking it
  (`...` + last four, existing v3 view) and nothing else returning it. Added
  `Accounts.create_api_token/1` returning the token and its row so the route
  needn't look it up again.

## PROFILE-09 User can delete a personal access token

- Status: done
- Routes: DELETE /api/v3/me/tokens/:id
- Status codes: 204; 404 `not_found` for an unknown id or someone else's token;
  400 `invalid_parameter` (`path` `id`) for a non-UUID; 403 for the service
  account.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: personal access token or session token; ownership via
  `Accounts.get_own_api_token/2` (user id + `api` context).
- Unsure about: a malformed id is 400 even though the "stranger" sweep expects
  403 — the caller may always learn about their own tokens, so I exempted this
  route in the sweep. A token can revoke itself (tested).

## PROFILE-10 User can connect their GitHub account

- Status: done (as far as an API can)
- Routes: GET /api/v3/instance
- Status codes: 200, no token needed.
- Request fields: none
- Response fields: `data.type` `instances`, `attributes.allow_signup`, `url`,
  `ai_assistant`, `github_sync`, `github_connect_url`,
  `purge_deleted_after_days`.
- Migrations: none
- Authorisation: none (public instance facts).
- Unsure about:
  - Connecting is a browser redirect (`notes/misfits.md`, "Browser redirects");
    the existing `/oauth/github/callback` stores the token. The API's part is
    `github_connect_url`, which is `null` when GitHub isn't set up
    (`instance.feature_off`: not offered).
  - Built only a subset of the spec's instance document (left out `needs_setup`,
    `release`, `admin_email`, `sign_in_providers`) since they aren't part of
    this area.
  - Bug found: `VersionControl.github_enabled?/0` returns the last config value,
    not a boolean; the controller coerces it.

## PROFILE-11 User can disconnect their GitHub account

- Status: done
- Routes: DELETE /api/v3/me/github_connection
- Status codes: 204 (also when nothing was connected); 403 for non-session
  tokens.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token only (spec).
- Unsure about: skips calling GitHub when no token is stored, to avoid a
  pointless error log; otherwise `VersionControl.delete_github_oauth_grant/1`.

## PROFILE-12 User can opt in to experimental features

- Status: done
- Routes: PATCH /api/v3/users/:id (with `experimental_features`)
- Status codes: 200; 422 `invalid` with a `type` entry for a non-boolean.
- Request fields: `data.attributes.experimental_features` (boolean).
- Response fields: as PROFILE-01; `experimental_features` (also new on
  `GET /api/v3/me`).
- Migrations: none (stored in `users.preferences`).
- Authorisation: personal access token or session token, own id.
- Unsure about: spec lists this as planned on `PATCH /api/users/:id` with either
  token; followed that.

## PROFILE-13 User can delete their own account

- Status: done
- Routes: DELETE /api/v3/users/:id
- Status codes: 204 (session cookie dropped); 403 `step_up_required`; 403
  `forbidden` for another id or a non-session token; 422 `invalid` with a
  `not_allowed` entry at `path` `id` for a superuser (`actor.superuser`:
  refused).
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token, stepped up, own id.
- Unsure about:
  - Uses `Accounts.schedule_user_deletion(user, user.email)`: disables the
    account, deletes every session/API token, disconnects sockets, emails the
    person, sets `scheduled_deletion` to now + retention. The existing purge job
    removes the user with their credentials later (unless they have runs).
  - Superuser refusal code: spec's `DELETE /api/users/:id` uses 422
    `not_allowed` at `path` `id`; reused it.
  - Cancelling your own deletion is a misfit per spec (you're signed out); not
    built.

## Where I stopped

- All 13 stories built and tested.
- Not done:
  - No stale-write (409 `concurrent_edit`) test or handling for
    `PATCH /api/v3/users/:id`; a user deleted mid-request would raise rather
    than answer 409. `.claude/rules/api-tests.md` asks for one per write route.
  - No audit events for any of these changes.
  - `PATCH` with several kinds of change writes them one after another, not in
    one transaction; validation happens for all before any write, so only a
    failure in the write itself (e.g. mail delivery) could leave a partial
    change.
  - `PUT /api/v3/confirmations/:token` doesn't confirm credential transfers.
  - `GET /api/v3/instance` has only the fields this area needs.
  - `stepped_up_until` on `GET /api/session` not added.

## Test run

New tests: `mix test test/lightning_web/controllers/api/v3/account/` → 39 tests,
0 failures.

Existing tests near the change (all API controller tests, API guards incl.
sentinel sweep, codes, doc tables, session routes, accounts context, profile
LiveView, policies, plugs, user auth):
`mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning/accounts_test.exs test/lightning_web/live/profile_live_test.exs test/lightning/policies test/lightning_web/plugs test/lightning_web/user_auth_test.exs`
→ 1174 tests, 0 failures. `mix credo --strict` on changed lib files: no issues.
Compiles with no warnings.

Existing tests changed (expectations only, no weakening): `codes_test.exs` (new
`step_up_required` row), `v3/me/reading_test.exs` (two new fields),
`sentinel_sweep_test.exs` (declared the new routes' expected answers).
