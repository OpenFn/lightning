# Decisions: area ACCESS (accessing the instance)

Built from commit `4103af7`, against `OpenFn/lightning-api-spec` at `cd7628a`
(`spec/account.md`, `spec/authentication.md`, `spec/users.md`,
`spec/conventions.md`, `spec/errors.md`, `notes/register.md`).

At the base commit Lightning already had `POST`, `GET` and `DELETE /api/session`
(`LightningWeb.API.SessionController`), the session token
(`LightningWeb.SessionToken`) and the confirmation lockout on API routes. So
ACCESS-04 and ACCESS-07 were already true and tested; this branch adds the
routes for ACCESS-01, -02, -03, -05 (the API half) and -06.

Shared choices, made once for all stories:

- **Paths under `/api`, not `/api/v3`.** The repo rule puts new _shapes_ under
  `/api/v3`, but every route here is a new endpoint (allowed in v2), the spec
  names them under `/api`, and their sibling `/api/session` already lives there.
  `POST /api/users` gains only an optional, token-less mode.
- **Pipeline.** The new routes sit in the existing `:session_api` pipeline and
  read the session cookie themselves through `SessionToken`, like
  `/api/session`. `POST /api/users` moved to a new
  `:person_service_account_or_visitor_api` pipeline: the same auth plug with
  `visitors: true`, which lets a request with no `Authorization` header and no
  usable session through with `current_resource: nil`.
- **Visitors only from Lightning's own pages.** A token-less `POST /api/users`
  signs the person in with the session cookie, so, as with `POST /api/session`,
  it counts only from Lightning's own pages (`SessionToken.from_own_page?/1`).
  From anywhere else it is answered exactly as before: 401 `unauthenticated`
  with `WWW-Authenticate: Bearer`. This keeps the route's no-token answer to
  scripts unchanged.
- **Feature off = 401, not a new code.** When first setup and sign-up are both
  closed, a visitor's `POST /api/users` is a token route with no token: 401
  `unauthenticated`. Options were 403 `forbidden`, 501 `not_implemented` or 401;
  401 needs no new code, matches what the route answered before, and
  `GET /api/instance` is where the app learns what is offered.
- **CSRF.** Writes riding on an existing session (`POST /api/confirmations`
  signed in, `PUT /api/confirmations/:token`) need `x-csrf-token`, through
  `SessionToken.check_csrf/1`. Token-less writes that start nothing (password
  resets, resend by email) don't, nor does sign-up, which starts a new session,
  as `POST /api/session` with an email already does.
- **Registries updated, not weakened.** `API.md`'s route table gained the five
  routes; `sentinel_sweep_test.exs` gained their expected answers. For the two
  token-less `POST`s the sweep's body is refused with 422, whose entries it
  doesn't list (`:any`): the sweep still checks status, code and that nothing is
  quoted; the route tests hold the exact entries.

## ACCESS-01 Visitor can create the first superuser account on a new instance

- Status: done
- Routes:
  - GET /api/instance
  - POST /api/users
- Status codes:
  - `GET /api/instance`: 200 always.
  - `POST /api/users` with no token, from Lightning's own pages, while the
    instance needs setup: 201 with the user (role `superuser`) and the session
    cookie set; 422 `invalid` for the body (`unknown_key`, `taken`, `too_short`,
    `required`, …); 400 `malformed` for a non-object body.
  - Setup blocked (scenario `instance.feature_off`: `:allow_first_setup` off,
    which it is whenever a service account is configured), or a superuser
    already exists, with sign-up also off: 401 `unauthenticated`,
    `WWW-Authenticate: Bearer`.
  - Not from Lightning's own pages: 401 `unauthenticated`.
- Request fields: `email`, `password`, `first_name`, `last_name`;
  `terms_accepted` is accepted and ignored for first setup.
- Response fields: `GET /api/instance` → `data.needs_setup`, `allow_signup`,
  `url`, `release{label,commit,image_tag,branch}`, `admin_email`,
  `purge_deleted_after_days`, `sign_in_providers[]`, `ai_assistant`,
  `github_sync`. `POST /api/users` → the `users` resource as a service-account
  create returns it (`type`, `id`,
  `attributes{email,first_name,last_name,role}`, `links.self`).
- Migrations: none
- Authorisation: no token. `Accounts.needs_setup?/0` (new): the
  `:allow_first_setup` flag is on and `has_one_superuser?/0` is false. With a
  token the route is unchanged: `AuthorizeAction {:users, :write_users}`
  (service account with `users:write`; a person gets 403 `forbidden`).
- Unsure about:
  - How to route a token-less create on a route that takes tokens. Options: a
    separate path (e.g. `/api/signup`), a dispatcher controller, or letting the
    auth plug admit visitors on this one route. Chose the plug option, with a
    controller clause on `current_resource: nil`, so the spec's path holds and
    the token path is untouched.
  - Whether `needs_setup` should be `true` with a service account configured.
    Spec's implementation note says check both; `:allow_first_setup` is set to
    `is_nil(service_account)` at boot, so checking the flag covers it.
  - The first superuser is not marked confirmed and gets no confirmation email,
    matching the web first-setup page. Left as is.
  - `github_connect_url` from the spec is not returned: its builder is a private
    helper in `GithubComponents`; out of the ACCESS stories' scope.
  - `release` drops `vsn`, which the spec doesn't list.

## ACCESS-02 Visitor can sign up for an account

- Status: done
- Routes:
  - POST /api/users
  - GET /api/instance (`allow_signup`)
- Status codes: 201 with the user, signed in; 422 `invalid` (`required` at
  `#/terms_accepted` when missing, `must_accept` when `false`, `taken`,
  `too_short`, `unknown_key`, …) with no session set; 400 `malformed`; 401
  `unauthenticated` when sign-up isn't offered (scenario `instance.feature_off`)
  or not from Lightning's own pages.
- Request fields: `email`, `password` (12–72), `first_name`, `last_name`,
  `terms_accepted` (must be `true`).
- Response fields: the `users` resource, role `user`; session cookie set;
  `cache-control: no-store`.
- Migrations: none
- Authorisation: no token; the `:allow_signup` flag, checked only after first
  setup (first setup wins when both apply).
- Unsure about:
  - `terms_accepted`: the context's changeset only checks it when sent, so a
    missing key would pass. The spec says send `terms_accepted: true`, so the
    route requires it (`validate_required` in the controller, not the context,
    to leave the web form alone).
  - Response body: the user, not the session. The spec says the response "signs
    the person in" but gives no shape; returning the same body as
    `POST /api/users` keeps one shape per route. The app reads the session (and
    CSRF token) with `GET /api/session` afterwards, which the test does.
  - `init_project_for_new_user` (the web form makes a starter project) is not
    done here: the feature map assumes every flag off.
  - Confirmation email: `Accounts.register_user/1` sends it (rate limited per
    account), as the web form does.

## ACCESS-03 User can confirm their email address

- Status: done
- Routes:
  - PUT /api/confirmations/:token
  - POST /api/confirmations
- Status codes:
  - `PUT`: 200 `{"data":{"confirmed":"account"|"email"|"credential_transfer"}}`;
    404 `not_found` for a used, expired, unknown or someone else's token; 401
    `unauthenticated` (`Session realm="Lightning"`) without a session; 400
    `invalid_header` without `x-csrf-token`.
  - `POST` signed in (or shut out pending confirmation): 202; 202 sending
    nothing when already confirmed; 429 `too_many_requests` after three in 15
    minutes; 503 `service_unavailable` when sending fails; 422 for any body key;
    400 `invalid_header` without CSRF.
  - `POST` with no session: 202 whether or not an account has the email; 422
    `invalid` (`required` at `#/email`, `unknown_key`).
- Request fields: `PUT` none. `POST` `email` (no session) or nothing.
- Response fields: `confirmed` on `PUT`; none on `POST`.
- Migrations: none
- Authorisation: session token of a person in state `signed_in` or
  `confirmation_required` (the shut-out person must be able to confirm and
  resend); a token for another person's account is 404.
- Requirement "locked out after a grace period": already enforced before this
  branch (`Accounts.locked_out?/1`, 48 hours, behind
  `:require_email_verification`); a shut-out session is treated as no token by
  `PersonOrServiceAccountAuth`. Tested: such a session on `GET /api/v3/me` is
  401, while it can still confirm and resend.
- Requirement "resending is rate limited per account":
  `remind_account_confirmation/1` and `deliver_user_confirmation_instructions/1`
  share Hammer buckets per account; tested signed in (fourth send is 429).
- Unsure about:
  - 429 carries no `retry-after`: the limiter doesn't say how long is left, and
    the sign-in path's `{:rate_limited, seconds}` clause needs seconds.
  - Already confirmed + signed-in resend: spec silent; chose 202 and send
    nothing, rather than 409 or resending.
  - Credential transfer confirmation is wired (`Credentials.confirm_transfer/2`)
    but not tested here; it is outside the ACCESS stories.
  - The by-email resend ignores the limiter result, so it can't reveal accounts;
    the limiter still stops the email.

## ACCESS-04 User can log in with email and password

- Status: done (before this branch; verified, not changed)
- Routes:
  - POST /api/session
  - GET /api/session
- Status codes: 201 signed in; 401 `mfa_required` (MFA account, no code; sets a
  session that only takes the code); 401 `invalid_credentials` for every
  refusal, scheduled-for-deletion and disabled accounts included; 429
  `too_many_requests` after repeated failures; 403 `forbidden` from another
  site; 400 `invalid_header` without CSRF when finishing MFA; 422 `invalid`.
- Request fields: `email`, `password`, `mfa_code` or `backup_code`.
- Response fields: `data.state`, `user_id`, `csrf_token`.
- Migrations: none
- Authorisation: none to sign in; `Accounts.login_blocked?/1` refuses
  scheduled-for-deletion and disabled accounts.
- Unsure about: nothing new. Covered by
  `test/lightning_web/controllers/api/session/signing_in_test.exs` (the
  `record.scheduled_for_deletion` scenario and MFA requirement) and
  `attempt_limits_test.exs`.

## ACCESS-05 User can log in through an external identity provider (SSO)

- Status: done
- Routes:
  - GET /api/instance (`sign_in_providers`)
  - (browser) GET /authenticate/:provider and its callback, unchanged
- Status codes: 200 for the instance. The browser flow answers with redirects,
  as the spec's register calls the callback a misfit for the API.
- Request fields: none
- Response fields:
  `sign_in_providers: [{"name", "kind": "external", "start_url"}]`, empty when
  no provider is set up (scenario `instance.feature_off`: no identity provider
  is offered).
- Migrations: none
- Authorisation: none for the instance. The callback
  (`LightningWeb.OidcController`) matches an existing account by verified email,
  never creates one (unknown email → "Could not find user account"), and refuses
  a scheduled-for-deletion account through `login_blocked?/1`; both already
  tested in `oidc_controller_test.exs`.
- Unsure about:
  - Read providers from the stored config (`AuthProviders.get_existing/0`)
    rather than the handler cache (`get_handlers/0`), because the cache is empty
    until first use after boot.
  - `start_url` built from the endpoint URL with `url(~p"/authenticate/…")`.
  - The `signup_pending` state for an unknown SSO email is planned in the spec;
    not built, since the story says never create an account.

## ACCESS-06 User can reset a forgotten password

- Status: done
- Routes:
  - POST /api/password_resets
  - PUT /api/password_resets/:token
- Status codes: `POST` 202 always (known or unknown email), 422 `invalid`
  (`required`, `unknown_key`), 400 `malformed`. `PUT` 204; 404 `not_found` for a
  used, expired or unknown token (checked before the body, so even a malformed
  body hears 404); 422 `invalid` (`too_short`, `too_long`, `unknown_key`,
  `required`).
- Request fields: `POST` `email`; `PUT` `password`.
- Response fields: none.
- Migrations: none
- Authorisation: none; possession of the emailed token.
- Requirement "revokes all sessions and personal access tokens":
  `Accounts.reset_user_password/2` deletes every `UserToken` (all contexts,
  `api` included) and disconnects sockets. Tested: the old session's
  `GET /api/session` is 401 and the old PAT on `GET /api/v3/me` is 401
  `invalid_token`. The person is not signed in.
- Unsure about:
  - The emailed link points at the existing web page
    `/users/reset_password/:token`, since that is what the app shows today.
  - `password_confirmation` is not accepted (spec has only `password`), so an
    extra key is 422 `unknown_key`.
  - No rate limit on reset requests; the spec notes none exists today.
  - Order: token lookup (404) before body (400/422), per the spec's order of
    checks (record before body).

## ACCESS-07 User can log out

- Status: done (before this branch; verified, not changed)
- Routes:
  - DELETE /api/session
- Status codes: 204 always, with or without a session; 400 `invalid_header` when
  a usable session sends no CSRF token.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: the session token; ends session and sudo tokens and hangs up
  the person's LiveView and channel connections.
- Unsure about: nothing new. Covered by
  `test/lightning_web/controllers/api/session/reading_and_signing_out_test.exs`.

## Where I stopped

All seven stories are done. Not done, and why:

- `github_connect_url` on `GET /api/instance` (not an ACCESS story).
- Credential-transfer confirmation through `PUT /api/confirmations/:token` is
  wired but untested (not an ACCESS story).
- No `retry-after` on the confirmation 429 (the limiter doesn't report the time
  left).
- `SERVICE_ACCOUNTS.md` and the spec's own pages were not edited.
- Didn't run the full suite (`mix test`), only the suites near the change;
  didn't run `mix dialyzer`.

## Test run

New tests:

```
mix test test/lightning_web/controllers/api/access
31 tests, 0 failures
```

New and nearby existing tests together:

```
mix test test/lightning_web/api test/lightning_web/controllers/api \
  test/lightning_web/plugs test/lightning_web/controllers/oidc_controller_test.exs \
  test/lightning_web/controllers/user_confirmation_controller_test.exs \
  test/lightning_web/controllers/user_reset_password_controller_test.exs \
  test/lightning_web/controllers/user_registration_controller_test.exs \
  test/lightning/accounts_test.exs test/lightning_web/user_auth_test.exs
1026 tests, 0 failures
```

`mix credo --strict` on every changed file: no issues.
`MIX_ENV=test mix compile --force`: no warnings.
