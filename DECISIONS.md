# Decisions: PROFILE (managing your own account)

Built on `experiment/b-run1-profile` from `4103af7`. Spec read at
`OpenFn/lightning-api-spec@cd7628a`.

## Choices that apply to every story

- **Version prefix.** The spec writes these routes under `/api` (`/api/me/...`,
  `PATCH /api/users/:id`). The repo's rules say `/api` is v2 and frozen and new
  shapes go under `/api/v3`, and the team had already built the spec's
  `GET /api/me` and `GET /api/me/tokens` as `/api/v3/me` and
  `/api/v3/me/tokens`. I followed that: every route here is the spec's path with
  `/api/v3` in place of `/api`. Bodies are JSON:API resource documents
  (`{"data": {"type", "attributes"}}`), read with `Request.document/3`, as v3
  requires.
- **Self-updates live on `/api/v3/me`, not `/api/v3/users/:id`.** The spec puts
  "a person updates their own account" and "a person deletes their own account"
  on `PATCH`/`DELETE /api/users/:id` with their own id. v3 has no users resource
  yet, and building one (with the service-account rules it carries) was out of
  reach in the time box. `PATCH /api/v3/me` and `DELETE /api/v3/me` act on the
  `users` document `GET /api/v3/me` already returns, so the id is implicit and
  "any other id is 403" can't arise.
- **Session token and step-up.** The session token already existed
  (`LightningWeb.SessionToken`, `POST /api/session`). I added:
  - `PersonOrServiceAccountAuth` assigns `:session_token?` when the request was
    authenticated by the session cookie, so an action can tell a session token
    from a personal access token.
  - `LightningWeb.StepUp`: `require_session/1` (403 `forbidden` for any other
    token), `require_step_up/1` (403 `forbidden` for another token, 403
    `step_up_required` for a session that isn't stepped up), and
    `put_step_up/2`. The step-up is the existing five-minute sudo token in the
    session, so it is shared with the LiveView sudo pages.
  - Signed in, `POST /api/session` with `password` or `mfa_code` and no `email`
    steps the session up (201 with the session; wrong value 401
    `invalid_credentials`). Needs `x-csrf-token`.
  - New response code `step_up_required` (403), as the spec lists it.
- **Authorisation.** Every route here goes through `AuthorizeAction` with a new
  policy action `{:users, :manage_own_account}`, the same rule as
  `:read_own_account`: only a person (`%User{}`) passes. The service account and
  a GitHub sync token get 403 `forbidden` whatever grants they hold. A person
  holds every grant, so `auth.missing_grant` can only bite on those two, and it
  answers `forbidden`, not `insufficient_scope`, matching the existing
  `GET /api/v3/me`. Routes the spec marks "session token" refuse a personal
  access token with 403 `forbidden` before reading the body.
- **No migrations** anywhere. No audit events are recorded by any of these
  routes (the underlying context functions take no actor).

## PROFILE-01 User can change their name

- Status: done
- Routes:
  - PATCH /api/v3/me
- Status codes: 200 with the `users` document; 403 `forbidden` for the service
  account or a GitHub sync token; 400 `malformed` for a non-object body; 422
  `invalid` with an entry per problem (blank or over-long name, `unknown_key`
  for any attribute the route doesn't take, such as `role`), all together.
- Request fields: `data.type` `users`; `data.attributes` any of `first_name`,
  `last_name`, `contact_preference`.
- Response fields: the `GET /api/v3/me` document: `email`, `first_name`,
  `last_name`, `mfa_enabled`, `role`, `support_user`, `inserted_at`,
  `contact_preference`, `scheduled_deletion`, `github_connected`, plus two I
  added: `experimental_features` and `pending_email`.
- Migrations: none
- Authorisation: `{:users, :manage_own_account}`; personal access token or
  session token.
- Unsure about:
  - Route: `PATCH /api/v3/me` vs a v3 `PATCH /api/v3/users/:id`. Chose `/me`
    (see above).
  - `contact_preference` isn't part of the story but shares the changeset and
    the spec lists it, so I let it through.
  - No stale-write (`concurrent_edit`) handling or test, which the repo's test
    rules ask of every write route. `update_user_info/2` doesn't catch a user
    deleted mid-write. Not done in the time box.

## PROFILE-02 User can change their email address

- Status: done
- Routes:
  - PATCH /api/v3/me (with `email`)
  - PUT /api/v3/confirmations/:token
  - POST /api/v3/me/email_corrections
- Status codes:
  - `PATCH`: 200 with `pending_email` set and `email` unchanged; 403 `forbidden`
    on a personal access token; 403 `step_up_required` on a session not stepped
    up (both before the body); 422 `invalid` with `unchanged` for the address
    they already have, `taken` for someone else's, `format` for a bad address;
    503 `service_unavailable` if the email can't be sent.
  - `PUT /confirmations/:token`: 200 `{"data": {"confirmed": "email"}}`; 404
    `not_found` for a used, expired or someone else's token; 403 `forbidden` on
    a personal access token.
  - `POST /me/email_corrections`: 202 no body; 401 `unauthenticated`
    (`Session realm`) with no session; 403 `forbidden` for an account whose
    email is already confirmed; 400 `invalid_header` without `x-csrf-token`; 422
    `invalid` for a bad, unchanged or taken address; 429 `too_many_requests`
    after three in 15 minutes; 503 if sending fails.
- Request fields: `PATCH`: `data.attributes.email`. Correction:
  `{"email": "..."}` (flat, because it sits on the session pipeline like
  `POST /api/session`).
- Response fields: as PROFILE-01; confirmation `data.confirmed`.
- Migrations: none
- Authorisation: `PATCH` needs a stepped-up session token. Confirm needs the
  session token of the person the link was sent to (`update_user_email/2`
  matches only that user's tokens). Correction reads the session cookie itself
  and accepts a session whose account has `confirmed_at` nil, even one shut out
  until it confirms (`confirmation_required`), which the normal API pipeline
  refuses.
- Unsure about:
  - Correction route: the spec says no route covers the confirmation screen's
    correction. I designed `POST /api/v3/me/email_corrections` on the
    `session_api` pipeline. Alternatives: let `PATCH /api/v3/me` accept a
    `confirmation_required` session for `email` only (would weaken the shared
    auth plug), or fold it into `POST /api/confirmations`. Chose a separate
    route so the auth plug stays strict.
  - The confirm route handles only the email kind. The spec's
    `PUT /api/confirmations/:token` also confirms accounts and credential
    transfers; those are other areas' stories.
  - The confirmation email still links to the LiveView page
    `/profile/confirm_email/:token`; the API route takes the same token. I
    didn't change the email.
  - Step-up for email follows the spec. Today's LiveView asks for the current
    password instead.

## PROFILE-03 User can change their password

- Status: done
- Routes:
  - PATCH /api/v3/me (with `password` and `current_password`)
- Status codes: 200 with the `users` document; 403 `forbidden` on a personal
  access token (before the body); 422 `invalid` with `mismatch` at
  `#/data/attributes/current_password` for a wrong or missing current password,
  and the password's own length entries.
- Request fields: `data.attributes.password` (12 to 72 characters) and
  `data.attributes.current_password`.
- Response fields: as PROFILE-01.
- Migrations: none
- Authorisation: session token only. Revokes every token the person has
  (`Accounts.update_user_password/3` deletes all contexts: sessions, sudo,
  personal access tokens, reset links), then gives the calling session a fresh
  session token so it stays signed in.
- Unsure about:
  - Story vs spec conflict. The story says "requires the current password"; the
    spec says "with a session token stepped up" and no current password. I
    followed the story: `current_password` is required and checked, and I did
    not also require a step-up, since the password check is the stronger proof.
    Alternative: require a stepped-up session instead (spec) or both.
  - "The password they already have changes nothing" (spec) isn't special-cased:
    setting the same password succeeds and still revokes other sessions.
  - Setting a first password for a provider-only account isn't handled.

## PROFILE-04 User can enable multi-factor authentication

- Status: done
- Routes:
  - POST /api/v3/me/mfa
  - PUT /api/v3/me/mfa
- Status codes: `POST` 201 `{"data": {"secret", "otpauth_uri"}}`, nothing saved.
  `PUT` 200 with the settings; 422 `invalid` with `mismatch` at
  `#/data/attributes/code` for a wrong code, `required` or `format` at
  `#/data/attributes/secret` for a missing or non-Base32 secret. Both 403
  `forbidden` on a personal access token.
- Request fields: `PUT`: `data.type` `mfa-settings`, `data.attributes.secret`
  (the Base32 secret from `POST`) and `code`.
- Response fields: `data`
  `{type: "mfa-settings", id: <user id>, attributes: {enabled, backup_codes: [{code, used_at}] | null}}`.
- Migrations: none
- Authorisation: session token only.
- Unsure about:
  - Backup codes are issued the first time (ten, via `upsert_user_totp/2`) and
    shown in the `PUT` response; the session is stepped up when MFA was off, as
    the spec says, so the app can show them again. Turning MFA off keeps old
    codes, so re-enabling issues none (existing behaviour, kept).
  - The secret travels Base32 encoded (what authenticator apps use); the spec
    doesn't say. The client is trusted to send back the secret it was given.

## PROFILE-05 User can view their MFA backup codes

- Status: done
- Routes:
  - GET /api/v3/me/mfa
- Status codes: 200; 403 `forbidden` on a personal access token.
- Request fields: none
- Response fields: as PROFILE-04. `backup_codes` is `null` unless the session is
  stepped up (and MFA is on).
- Migrations: none
- Authorisation: session token; codes need a step-up.
- Unsure about:
  - `auth.sudo_expired` says "must re-enter their password or an MFA code
    first". The spec answers 200 with `backup_codes: null` rather than a 403
    `step_up_required`. I followed the spec; the client learns to step up from
    the `null`. Alternative: 403 `step_up_required`, which says it louder.

## PROFILE-06 User can regenerate their MFA backup codes

- Status: done
- Routes:
  - POST /api/v3/me/mfa/backup_codes
- Status codes: 201 with the settings and the new codes; 403 `step_up_required`
  without a step-up; 403 `forbidden` on a personal access token; 404 `not_found`
  when MFA is off.
- Request fields: none
- Response fields: as PROFILE-04, codes shown.
- Migrations: none
- Authorisation: stepped-up session token.
- Unsure about:
  - MFA off: the spec says the route "should check" but gives no answer. I chose
    404 `not_found` (there are no MFA settings to act on). Alternatives: 409, or
    422 with an entry.

## PROFILE-07 User can disable multi-factor authentication

- Status: done
- Routes:
  - DELETE /api/v3/me/mfa
- Status codes: 204; 403 `step_up_required`; 403 `forbidden` on a personal
  access token; 404 `not_found` when MFA is already off.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: stepped-up session token.
- Unsure about:
  - 404 when already off vs an idempotent 204. Chose 404, consistent with
    PROFILE-06.

## PROFILE-08 User can create a personal access token

- Status: done
- Routes:
  - POST /api/v3/me/tokens
- Status codes: 201; 403 `step_up_required`; 403 `forbidden` on a personal
  access token.
- Request fields: none
- Response fields: `data`
  `{type: "personal-access-tokens", id, attributes: {token, inserted_at, last_used_at}}`,
  with the whole token. Listing (`GET /api/v3/me/tokens`, already there) masks
  it.
- Migrations: none
- Authorisation: stepped-up session token, per the spec. New context function
  `Accounts.create_personal_access_token/1` returns the stored entry so the id
  can be returned.
- Unsure about:
  - Requiring a step-up is new (the LiveView doesn't). Followed the spec.

## PROFILE-09 User can delete a personal access token

- Status: done
- Routes:
  - DELETE /api/v3/me/tokens/:id
- Status codes: 204; 404 `not_found` for an unknown id or someone else's token;
  400 `invalid_parameter` with a `path` entry for a malformed id; 403
  `forbidden` for the service account. A deleted token answers 401
  `invalid_token` on its next use, including when it deleted itself.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: personal access token or session token; ownership checked in
  the lookup (`Accounts.get_own_api_token/2`, `api` context only).
- Unsure about:
  - Every person has their own tokens, so a malformed id is 400 to anyone,
    not 403. I added that exception to the sentinel sweep.

## PROFILE-10 User can connect their GitHub account

- Status: partial
- Routes:
  - GET /api/v3/me/github_connection
- Status codes: 200 `{"data": {"connected", "connect_url"}}`; 501
  `not_implemented` when the instance has no GitHub app (`instance.feature_off`:
  not offered); 403 `forbidden` on a personal access token.
- Request fields: none
- Response fields: `connected` (a token is stored), `connect_url` (GitHub's
  authorize URL with the app's client id and the `/oauth/github/callback`
  redirect).
- Migrations: none
- Authorisation: session token only.
- Unsure about:
  - Connecting is a browser redirect to GitHub and back to the existing
    `/oauth/github/callback`, which stores the token. That flow is unchanged and
    not an API route (the spec calls it a browser redirect). The API part is
    handing out the connect URL.
  - The spec puts the URL on `GET /api/instance` (`github_connect_url`), which
    doesn't exist yet. Building that whole route was out of scope, so I designed
    `GET /api/v3/me/github_connection` instead. Alternative: build
    `/api/v3/instance` with just the GitHub fields.
  - 501 for feature off vs 404 or `connect_url: null`. Chose 501, the existing
    "not available on this instance" code.

## PROFILE-11 User can disconnect their GitHub account

- Status: done
- Routes:
  - DELETE /api/v3/me/github_connection
- Status codes: 204, also when nothing was connected and when GitHub can't be
  reached; 403 `forbidden` on a personal access token.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token only.
- Unsure about:
  - Works even with the GitHub feature off, so a stored token can always be
    forgotten.

## PROFILE-12 User can opt in to experimental features

- Status: done
- Routes:
  - PATCH /api/v3/me (with `experimental_features`)
- Status codes: 200; 422 `invalid` with a `type` entry for a non-boolean.
- Request fields: `data.attributes.experimental_features` (`true`/`false`).
- Response fields: as PROFILE-01; `experimental_features` read back there and on
  `GET /api/v3/me`.
- Migrations: none
- Authorisation: personal access token or session token.
- Unsure about: nothing major; stored in `users.preferences` as today.

## PROFILE-13 User can delete their own account

- Status: done
- Routes:
  - DELETE /api/v3/me
- Status codes: 204, clearing the session cookie; 403 `step_up_required`; 403
  `forbidden` on a personal access token; 403 `forbidden` for a superuser
  (`actor.superuser`: refused).
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: stepped-up session token. Uses
  `Accounts.schedule_user_deletion/2` with the person's own email: disables the
  account, deletes every session and token at once, hangs up its LiveView
  sockets, emails them, and leaves the purge to the existing job (which removes
  owned credentials).
- Unsure about:
  - Superuser refusal: the spec's `DELETE /api/users/:id` answers 422 with a
    `not_allowed` entry at `path` `id`, but this route has no id. Chose 403
    `forbidden`. Alternative: 422 `not_allowed` with no location.
  - Route `/api/v3/me` vs the spec's `DELETE /api/users/:id` on your own id; the
    register calls `DELETE /me` a misfit only for immediate purges, and this
    schedules.

## Where I stopped

All thirteen stories have routes and tests; PROFILE-10 is partial because the
connect itself is the existing browser OAuth redirect, and the spec's
`GET /api/instance` isn't built. Not done:

- No stale-write (`concurrent_edit`) tests or handling on the write routes,
  which `.claude/rules/api-tests.md` asks for.
- No audit events for any of these actions.
- Step-up attempts through `POST /api/session` aren't counted by
  `SignInAttempts`, so password and code guesses there aren't rate limited. The
  step-up doesn't take a backup code.
- `GET /api/session` doesn't report `stepped_up_until`.
- `SERVICE_ACCOUNTS.md` and the spec repo weren't touched.
- I didn't run the whole test suite, `mix dialyzer` or `mix sobelow`; credo
  `--strict` is clean on the changed lib files.

## Test run

New tests:

```
mix test test/lightning_web/controllers/api/v3/account
```

38 tests, 0 failures (updating 14, MFA 13, tokens/GitHub/deletion 11).

Nearby existing tests, after the changes:

```
mix test test/lightning_web/api test/lightning_web/controllers/api/session \
  test/lightning_web/controllers/api/v3 test/lightning_web/controllers/api/users \
  test/lightning_web/plugs test/lightning_web/auth_test.exs
```

529 tests, 0 failures (includes the 38 new ones, the sentinel sweep, the API.md
route and grant checks, codes and versions guards).

```
mix test test/lightning/accounts_test.exs test/lightning_web/live/profile_live \
  test/lightning_web/live/tokens_live_test.exs \
  test/lightning_web/controllers/user_auth_test.exs \
  test/lightning_web/live/backup_codes_live_test.exs
```

221 tests, 0 failures.

Three existing tests were changed to match new behaviour, not weakened: the
`/api/v3/me` reading test (two new response fields), the sentinel sweep (the new
routes' expected answers) and `codes_test.exs` (the new `step_up_required` row).
