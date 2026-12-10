# Decisions: area ACCESS

Built on `4103af7`. Where the base commit already did what a story asks, I say
so and point to the tests that hold it. Every new route sits under `/api` at the
path the spec gives, not `/api/v3`: the spec names `/api/...` paths for all of
them, and `.claude/rules/api.md` allows new endpoints in v2. The new tokenless
routes join the existing `session_api` pipeline, which reads the session cookie
itself (`LightningWeb.SessionToken`).

## ACCESS-01 Visitor can create the first superuser account on a new instance

- Status: done
- Routes:
  - GET /api/instance
  - POST /api/users
- Status codes:
  - `GET /api/instance`: 200 always, no token needed.
  - `POST /api/users` without a token, from Lightning's own pages: 201 with the
    user, and the session cookie set (the person is signed in).
  - Setup blocked (a superuser exists, or first setup is off because a service
    account is configured) and sign-up off: 501 `not_implemented`, before the
    body is read.
  - Body not a JSON object: 400 `malformed`. Any body problem: 422 `invalid`
    with every entry together (`unknown_key`, `required`, `taken`, `too_short`,
    `must_accept`, ...).
  - No token from outside Lightning's pages (a script): 401 `unauthenticated`,
    as before this change.
- Request fields: `email`, `password` (12 to 72), `first_name`, `last_name`,
  `terms_accepted` (must be `true`). `role` and `confirmed` are refused as
  `unknown_key`.
- Response fields: `GET /api/instance`: `data.needs_setup`, `data.allow_signup`,
  `data.url`, `data.sign_in_providers[]` (`name`, `kind`, `start_url`).
  `POST /api/users`: the user as `GET /api/users/:id` shows it (`type`, `id`,
  `attributes.email/first_name/last_name/role`, `links.self`).
- Migrations: none
- Authorisation: no token. `PersonOrServiceAccountAuth` takes a new
  `visitors: true` option, used only by a new pipeline
  `person_service_account_or_visitor_api` that only `POST /api/users` goes
  through. A request from Lightning's own pages
  (`SessionToken.from_own_page?/1`) with no `Authorization` header and no
  signed-in session is let through with `:visitor` set. `UserController.create`
  skips `AuthorizeAction` for a visitor; a service account or person still needs
  `users:write`. `Accounts.needs_setup?/0` is `:allow_first_setup` and no
  superuser; `Accounts.sign_up_kind/0` picks first superuser, user or closed.
- Unsure about:
  - Which code for "the setup page is blocked". Options: 403 `forbidden`, 404,
    501 `not_implemented`. Chose 501: its meaning is "not available on this
    instance", and the existing `/api/users/register` uses it when the instance
    has no registration.
  - Whether a tokenless request from a script may sign up. The spec says
    "without a token ... anyone can create an account", and also that the answer
    signs the person in, which only matters to a browser. Chose own pages only,
    for the same login-CSRF reason `POST /api/session` refuses other sites, and
    because it keeps today's 401 for scripts (no change to v2 behaviour for
    existing clients). A script on a fresh instance still uses the service
    account.
  - Whether first setup needs `terms_accepted`. The LiveView first-setup form
    doesn't ask. The spec lists the same five fields for both, so I required it
    for both.
  - Two visitors racing on a fresh instance can both become superuser: the check
    and the insert aren't atomic. Left as is; noted here.
  - `GET /api/instance` returns only `needs_setup`, `allow_signup`, `url` and
    `sign_in_providers`. The spec's other fields (`release`, `admin_email`,
    `purge_deleted_after_days`, `ai_assistant`, `github_sync`,
    `github_connect_url`) belong to other stories and are not built.
  - The 201 doesn't carry a CSRF token; the app reads it from
    `GET /api/session`, as after `POST /api/session`.

## ACCESS-02 Visitor can sign up for an account

- Status: done
- Routes:
  - POST /api/users
  - GET /api/instance (`allow_signup`)
- Status codes: 201 with the user and the session cookie; 501 `not_implemented`
  when sign-up is off (`:allow_signup`) and the instance doesn't need setup; 400
  `malformed`; 422 `invalid`; 401 `unauthenticated` from outside Lightning's
  pages.
- Request fields: `email`, `password`, `first_name`, `last_name`,
  `terms_accepted`.
- Response fields: as ACCESS-01, with `role` `user`.
- Migrations: none
- Authorisation: as ACCESS-01 (visitor on Lightning's own pages).
- Unsure about:
  - Sign-up uses `Accounts.register_user/1`, which emails the confirmation link
    and records the `user_registered` event. The web form also makes a starter
    project when `:init_project_for_new_user` is on; the API route doesn't,
    since the spec doesn't mention it.
  - Sign-up off answers 501 for the same reason as ACCESS-01; the spec's
    scenario "signup is not offered" is also visible ahead of time in
    `allow_signup: false`.

## ACCESS-03 User can confirm their email address

- Status: done
- Routes:
  - POST /api/confirmations
  - PUT /api/confirmations/:token
- Status codes:
  - `POST` with `{"email"}`: 202 no body, always (unknown, confirmed or
    rate-limited accounts included). 422 `invalid` for a missing email or other
    keys; 400 `malformed`.
  - `POST` with no body and a session (signed in, or shut out pending
    confirmation): 202 when sent or already confirmed; 429 `too_many_requests`
    after three in 15 minutes; 503 `service_unavailable` when sending fails; 400
    `invalid_header` without `x-csrf-token`.
  - `PUT`: 200
    `{"data": {"confirmed": "account" | "email" | "credential_transfer"}}`; 404
    `not_found` for an unknown, used or expired token, or one sent to someone
    else; 401 `unauthenticated` (`Session realm="Lightning"`) without a usable
    session; 400 `invalid_header` without `x-csrf-token`.
- Request fields: `POST`: `email` (optional when signed in). `PUT`: none.
- Response fields: `PUT`: `data.confirmed`.
- Migrations: none
- Authorisation: `POST` needs no token; with no body it uses the session from
  `SessionToken.read/1`. `PUT` needs a session in state `signed_in` or
  `confirmation_required`; a `confirmation_required` session may only confirm
  its own account. The lockout itself was already built:
  `Accounts.locked_out?/1` behind `:require_email_verification` with a 48-hour
  grace period, and `PersonOrServiceAccountAuth` refuses such a session
  with 401. The per-account rate limit is the existing Hammer bucket in
  `Accounts.remind_account_confirmation/1`.
- Unsure about:
  - A signed-in, already confirmed person asking to resend. Options: 202 doing
    nothing, 409, 422. Chose 202, nothing sent.
  - No session and no body. Options: 401, 422. Chose 422 with `required` at
    `#/email`, since the body is what's missing.
  - The by-email path is rate limited too (by
    `deliver_user_confirmation_instructions/1`) but still answers 202, so it
    can't be used to find accounts.
  - Whether `PUT` should need the session at all: the emailed link is proof on
    its own in the web app's `POST /users/confirm/:token`. The spec says
    "session token of the person the link was sent to", so I followed it. The
    tokens don't say what they are for, so the route tries account, then email
    change, then credential transfer.
  - Whether a shut-out person may confirm an email change or a credential
    transfer. Chose no: only the account, which is what lets them back in.

## ACCESS-04 User can log in with email and password

- Status: done (already built at the base commit)
- Routes:
  - POST /api/session
- Status codes: 201 with the session; 401 `mfa_required` when the account has
  MFA and no code was sent (sets a session that only takes the code); 401
  `invalid_credentials` for every refusal alike, including an account disabled
  or scheduled for deletion; 429 `too_many_requests` after too many failures;
  403 `forbidden` from another site.
- Request fields: `email`, `password`, `mfa_code`, `backup_code`.
- Response fields: `data.state`, `data.user_id`, `data.csrf_token`.
- Migrations: none
- Authorisation: none needed; own pages only (`SessionToken.from_own_page?/1`);
  `Accounts.login_blocked?/1` refuses scheduled-for-deletion accounts.
- Unsure about:
  - Nothing new built. The promises are held by
    `test/lightning_web/controllers/api/session/signing_in_test.exs` (MFA,
    scheduled for deletion) and `attempt_limits_test.exs`. I added a journey
    test (sign up, sign out, sign in again) in `access/signing_up_test.exs`.

## ACCESS-05 User can log in through an external identity provider (SSO)

- Status: done (the sign-in itself was already built; the API adds the provider
  list)
- Routes:
  - GET /api/instance (`sign_in_providers`)
  - GET /authenticate/:provider and GET /authenticate/:provider/callback
    (existing browser routes, not API)
- Status codes: `GET /api/instance` 200. The browser routes redirect; an unknown
  email or a blocked account goes back to `/users/log_in` with an error and no
  session.
- Request fields: none
- Response fields: `sign_in_providers[]`: `name`, `kind` (always `external`),
  `start_url` (`<url>/authenticate/<name>`). Empty when no provider is
  configured.
- Migrations: none
- Authorisation: none for the list. The callback matches an existing account by
  email (`Accounts.get_user_by_email/1`), never creates one, and refuses an
  account that `Accounts.login_blocked?/1` blocks (disabled or scheduled for
  deletion).
- Unsure about:
  - The spec treats the redirect flow as a browser concern (`notes/misfits.md`,
    browser redirects), so I built no JSON route for the callback. `start_url`
    is the existing `/authenticate/:provider`.
  - `kind`: every handler today is OIDC, so all are `external`; nothing stores a
    kind.
  - I extended the existing OIDC test for an unknown email to assert that no
    account is created. Scheduled for deletion was already tested there.

## ACCESS-06 User can reset a forgotten password

- Status: done
- Routes:
  - POST /api/password_resets
  - PUT /api/password_resets/:token
- Status codes: `POST`: 202 no body always; 422 `invalid` for a missing email or
  other keys; 400 `malformed`. `PUT`: 204 no body; 404 `not_found` for an
  unknown, used or expired token (checked before the body); 422 `invalid` for a
  bad password (link stays usable); 400 `malformed`.
- Request fields: `POST`: `email`. `PUT`: `password`.
- Response fields: none
- Migrations: none
- Authorisation: none; the emailed token is the proof.
  `Accounts.reset_user_password/2` deletes every `users_tokens` row for the
  person (sessions, sudo, and personal access tokens) and disconnects their
  sockets. The answer sets no cookie, so no one is signed in.
- Unsure about:
  - Not limited to Lightning's own pages, since it signs no one in.
  - No rate limit on `POST`: the spec notes nothing limits it today, and doesn't
    ask for one.
  - The emailed link points at the web app's `/users/reset_password/:token`
    page, since that is the page that exists.

## ACCESS-07 User can log out

- Status: done (already built at the base commit)
- Routes:
  - DELETE /api/session
- Status codes: 204 whether or not there was a session; 400 `invalid_header`
  without `x-csrf-token` when the session holds CSRF state.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: session token.
- Unsure about:
  - Nothing new built. Held by
    `test/lightning_web/controllers/api/session/reading_and_signing_out_test.exs`,
    plus my journey test.

## Cross-cutting scenarios

- `role.none`, `auth.mfa_missing`, `project.scheduled_for_deletion`: none of
  these stories is project-scoped, so they don't apply.
- `auth.missing_grant`: the only story route that takes a bearer token is
  `POST /api/users`, which still needs `users:write` for a service account (held
  by the existing users and API.md grant tests). Personal access tokens carry no
  grants; the session-token routes take no grants.

## Repo changes outside the stories

- `API.md` route table has rows for the five new routes (its routes test
  requires it).
- `test/lightning_web/api/sentinel_sweep_test.exs` knows the new pipeline and
  the new `session_api` routes, including body-reading routes whose answer
  varies by attempt.

## Where I stopped

All seven stories are built and tested, and I stopped well inside the time box.
Left undone:

- The other `GET /api/instance` fields from the spec, which belong to other
  areas.
- The first-setup race (two concurrent visitors could both become superuser).
- I did not run the whole suite, only the suites near the change (below).

## Test run

`mix test test/lightning_web/controllers/api test/lightning_web/api test/lightning_web/controllers/oidc_controller_test.exs test/lightning_web/controllers/user_registration_controller_test.exs test/lightning_web/controllers/user_session_controller_test.exs test/lightning_web/controllers/user_confirmation_controller_test.exs test/lightning_web/controllers/user_reset_password_controller_test.exs test/lightning_web/plugs test/lightning_web/auth_test.exs test/lightning/accounts_test.exs`

1088 tests, 0 failures. My new tests alone
(`mix test test/lightning_web/controllers/api/access`): 31 tests, 0 failures.
`mix credo --strict` on the changed files: no issues.
