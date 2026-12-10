# Decisions: area ACCESS (accessing the instance)

Built on `experiment/b-run2-access` from `4103af7`, against the API spec at
`OpenFn/lightning-api-spec@cd7628a` (`spec/account.md`, `spec/users.md`,
`spec/authentication.md`, `spec/conventions.md`, `spec/errors.md`).

Cross-cutting choices that apply to every story below:

- **Paths.** The spec puts these routes under `/api` (not `/api/v3`), and the
  existing session routes (`/api/session`) already live there, so I followed the
  spec. The repo rule "a new shape goes under `/api/v3`" pulls the other way;
  new endpoints are allowed in v2 by the same rule, and these are new endpoints,
  not changed shapes. Bodies follow the spec's `{"data": {...}}` shapes, not
  JSON:API resource documents, except `POST /api/users`, which keeps the
  existing user resource shape it already answers with.
- **Session-cookie routes** (`/api/instance`, `/api/password_resets`,
  `/api/confirmations`) sit in the existing `:session_api` pipeline and read the
  session themselves through `LightningWeb.SessionToken`, like
  `SessionController`. Writes riding on a session need its `x-csrf-token`.
- **Guard tables.** The new routes are registered in
  `test/lightning_web/api/sentinel_sweep_test.exs` (what each answers to a
  request with no token, a garbage token, planted ids and a JSON array) and in
  `API.md`'s route table. The sweep's `@session_api` table gained an optional
  per-attempt map, because `POST /api/password_resets` answers 202 to every
  object but 400 `malformed` to a JSON array. That is a registration, not a
  weakened assertion.
- **Project-scoped cross-cutting scenarios** (`role.none`, `auth.mfa_missing`,
  `project.scheduled_for_deletion`) don't apply: none of these stories is
  project-scoped. `auth.missing_grant` applies only to `POST /api/users` with a
  token, which already answers 403 `insufficient_scope` without `users:write`
  (existing tests); the other routes take no token or only the session.

## ACCESS-01 Visitor can create the first superuser account on a new instance

- Status: done
- Routes:
  - GET /api/instance
  - POST /api/users (without a token)
- Status codes: 201 with the user, and sets the session cookie (signed in); 401
  `unauthenticated` (Bearer challenge) when first setup is not open (a superuser
  exists and sign-up is off, or `:allow_first_setup` is off) or the request
  isn't from Lightning's own pages; 400 `malformed` for a non-object body; 422
  `invalid` for field errors and `unknown_key` for extra keys.
- Request fields: `email`, `password`, `first_name`, `last_name`
  (`terms_accepted` accepted but not required in first setup).
- Response fields: the user resource as `POST /api/users` already answers it
  (`type`, `id`, `attributes.email/first_name/last_name/role`, `links.self`),
  `role` = `superuser`. `GET /api/instance` answers `needs_setup`.
- Migrations: none
- Authorisation: no token. `PersonOrServiceAccountAuth` gained an
  `anonymous: true` option, used only by a new pipeline that carries only
  `POST /api/users`: a request from Lightning's own pages with no credentials
  passes as nobody. The controller then allows first setup only while
  `:allow_first_setup` is on and no superuser exists
  (`Accounts.has_one_superuser?/0`), and uses `Accounts.register_superuser/1`. A
  token-bearing request goes through the existing `users:write` grant check.
- Unsure about:
  - "The setup page is blocked" (feature off). Options: 401 as for any request
    without credentials, 403, or 501 `not_implemented`. Chose 401
    `unauthenticated`: with setup and sign-up closed, a tokenless
    `POST /api/users` is just a request with no token, which is what it answered
    before this change, so nothing leaks about instance state beyond
    `GET /api/instance`.
  - Whether tokenless sign-up should be open to any client or only Lightning's
    own pages. The spec says the response signs the person in (sets the cookie),
    which is what `POST /api/session` restricts to own pages, so I restricted it
    the same way. A script without a token still hears 401.
  - Whether first setup needs `terms_accepted`. The web first-setup form's
    changeset (`superuser_registration_changeset`) doesn't, so the API doesn't.
  - Whether the first superuser is emailed a confirmation. `register_superuser`
    sends nothing, matching the web first setup, so neither does the API.
  - `needs_setup` checks `:allow_first_setup` too, as the spec's implementation
    note asks (the flag is off when a service account is configured).

## ACCESS-02 Visitor can sign up for an account

- Status: done
- Routes:
  - POST /api/users (without a token)
  - GET /api/instance (`allow_signup`)
- Status codes: 201 with the user and the session cookie set; 401
  `unauthenticated` when `:allow_signup` is off (and setup isn't pending) or not
  from Lightning's own pages; 400 `malformed`; 422 `invalid` with entries
  `required`/`must_accept` at `#/terms_accepted`, `taken` at `#/email`,
  `too_short` etc. at `#/password`, `unknown_key` for any other key (`role`
  included).
- Request fields: `email`, `password`, `first_name`, `last_name`,
  `terms_accepted` (must be `true`).
- Response fields: the user resource, `role` = `user`.
- Migrations: none
- Authorisation: as ACCESS-01; `Accounts.register_user/1`, which also emails the
  confirmation link ("New user is logged in and sent a confirmation email"). A
  signed-in person (session token) who posts here is authenticated and so goes
  through the `users:write` check: 403 `forbidden`.
- Unsure about:
  - The spec lists this as planned scope on `POST /api/users`, while the
    existing `POST /api/users/register` delegates to a registration extension
    (501 without one). I left `/register` alone and built the planned tokenless
    `POST /api/users`, as the spec's register notes direct.
  - `register_user/1` doesn't require `terms_accepted` (a missing key passes its
    changeset). The spec says sign-up sends `terms_accepted: true`, so the
    controller requires it before calling the context.
  - "Signup is not offered" is 401 here, as for ACCESS-01; `allow_signup: false`
    on `GET /api/instance` is how the app learns not to offer it.

## ACCESS-03 User can confirm their email address

- Status: done
- Routes:
  - PUT /api/confirmations/:token
  - POST /api/confirmations
- Status codes: PUT: 200
  `{"data": {"confirmed": "account" | "email" | "credential_transfer"}}`; 404
  `not_found` for a used, expired, unknown or someone else's token; 401
  `unauthenticated` (Session challenge) without a session; 400 `invalid_header`
  without the CSRF token. POST: 202 no body; 429 `too_many_requests` after three
  resends in 15 minutes (signed in); 503 `service_unavailable` when sending
  fails; 401 `unauthenticated` with neither an email nor a session; 400
  `malformed` for a non-object body.
- Request fields: PUT none. POST `email` (optional; omitted when signed in).
- Response fields: `confirmed`.
- Migrations: none
- Authorisation: session token only, accepted in state `signed_in` or
  `confirmation_required` (so a locked-out account can still confirm and
  resend), never `mfa_required`. The account token must belong to the session's
  person (`Accounts.get_user_by_confirmation_token/1` compared with the session
  user before `Accounts.confirm_user/1`). Email-change tokens only match the
  session's user (`Accounts.update_user_email/2`); transfers check the owner
  (`Credentials.confirm_transfer/2`).
- Lockout requirement: already enforced by `Accounts.locked_out?/1` behind
  `:require_email_verification` (48 hours): session tokens and personal access
  tokens both get 401 on API routes, and `GET /api/session` reports
  `confirmation_required`. Tested.
- Rate limit requirement: `Accounts.remind_account_confirmation/1` (three in 15
  minutes per account), mapped to 429. Tested.
- Unsure about:
  - Resending to an already confirmed signed-in account. The spec is silent;
    chose 202 and send nothing.
  - The 429 carries no `retry-after`, because the context's rate limiter doesn't
    say how long is left. Options: compute it from the token timestamps, or
    leave it out. Left it out.
  - By-email resend: errors (rate limited, already confirmed) are swallowed into
    202, so it can't find accounts, as the spec says.
  - The credential-transfer branch isn't covered by a test of its own (time).

## ACCESS-04 User can log in with email and password

- Status: done (the route existed at the base commit; I added story tests)
- Routes:
  - POST /api/session
  - GET /api/session
- Status codes: 201 with the session; 401 `mfa_required` when the account has
  MFA and no code was sent; 401 `invalid_credentials` for every refusal,
  including an account scheduled for deletion; 429 `too_many_requests` at the
  attempt limit; 403 `forbidden` from another site.
- Request fields: `email`, `password`, `mfa_code`, `backup_code`.
- Response fields: `state`, `user_id`, `csrf_token`.
- Migrations: none
- Authorisation: none to sign in; `Accounts.login_blocked?/1` refuses disabled
  and scheduled-for-deletion accounts with the same `invalid_credentials`.
- Unsure about:
  - Nothing new; the existing implementation already matches the spec. The
    spec's `stepped_up_until` and `pending_signup` on `GET /api/session` are not
    built (other stories' scope).

## ACCESS-05 User can log in through an external identity provider (SSO)

- Status: done (API part); the redirect flow existed
- Routes:
  - GET /api/instance (`sign_in_providers`)
  - GET /authenticate/:provider and GET /authenticate/:provider/callback
    (existing browser routes; the spec's misfits list the callback as a browser
    redirect, not an API route)
- Status codes: 200 for `/api/instance`; the provider routes redirect.
- Request fields: none.
- Response fields: `sign_in_providers`: `[{name, kind, start_url}]`, empty when
  no provider is set up ("No identity provider is offered").
- Migrations: none
- Authorisation: none. Matching by email and never creating an account, and
  refusing an account scheduled for deletion, are in
  `LightningWeb.OidcController.log_in_by_email/2` and covered by the existing
  `test/lightning_web/controllers/oidc_controller_test.exs` ("does not log a
  user scheduled for deletion in via SSO", "shows an error when the person
  doesn't exist"). I didn't duplicate those.
- Unsure about:
  - `kind`: Lightning has no notion of it; every OIDC handler is `external`
    (GitHub isn't a sign-in provider). Chose the constant `"external"`.
  - The spec's `signup_pending` flow for unknown emails conflicts with the
    story's "never creates one"; the story wins, so unknown emails stay refused.

## ACCESS-06 User can reset a forgotten password

- Status: done
- Routes:
  - POST /api/password_resets
  - PUT /api/password_resets/:token
- Status codes: POST 202 always (400 `malformed` for a non-object body). PUT
  204; 404 `not_found` for a used, expired or unknown token; 422 `invalid`
  (`too_short`/`too_long`/`required` at `#/password`, `unknown_key` for others);
  400 `malformed`.
- Request fields: POST `email`. PUT `password` (12 to 72 characters).
- Response fields: none.
- Migrations: none
- Authorisation: none; the emailed token is the authorisation. The link points
  at the app's existing page `/users/reset_password/:token`.
- Requirement "revokes all sessions and personal access tokens":
  `Accounts.reset_user_password/2` deletes every `UserToken` of the user (all
  contexts, `api` included) and disconnects sockets. Tested: the old session and
  the personal access token stop working; no cookie is set.
- Unsure about:
  - Order of checks on PUT: the token is looked up before the body is checked,
    so a bad token with a bad body is 404. That matches "the id" before "body"
    in the spec's order of checks.
  - Accounts that may not sign in (disabled or scheduled for deletion) get no
    reset email; the answer is still 202. Spec doesn't say; chose not to send.
  - No rate limit on reset emails (the spec notes none exists today); not added.
  - `password_confirmation` isn't accepted (spec has only `password`); sending
    it is 422 `unknown_key`.

## ACCESS-07 User can log out

- Status: done (the route existed at the base commit; I added story tests)
- Routes:
  - DELETE /api/session
- Status codes: 204 always, with or without a session; 400 `invalid_header`
  without the CSRF token on a session that holds CSRF state.
- Request fields: none.
- Response fields: none.
- Migrations: none
- Authorisation: the session token itself.
- Unsure about: nothing new.

## Where I stopped

All seven stories have routes and tests. Not done:

- `GET /api/instance`'s `github_connect_url` and `purge_deleted_after_days` are
  built but only shape-tested; `release` and `url` too.
- No test of the credential-transfer branch of `PUT /api/confirmations/:token`.
- The 429 on resending a confirmation has no `retry-after`.
- I didn't run the whole suite, `mix dialyzer` or `mix sobelow`; I did run
  `mix credo --strict` on the changed files (clean) and the suites nearest the
  change (below).
- The sweep's per-attempt map in `@session_api` is a small change to a shared
  guard test; a reviewer should confirm it's the shape they want.

## Test run

```
mix test test/lightning_web/controllers/api/access
35 tests, 0 failures

mix test test/lightning_web/api/ test/lightning_web/controllers/api \
  test/lightning_web/controllers/oidc_controller_test.exs \
  test/lightning_web/controllers/user_confirmation_controller_test.exs \
  test/lightning_web/controllers/user_reset_password_controller_test.exs
726 tests, 0 failures

MIX_ENV=test mix compile --warnings-as-errors
clean
```
