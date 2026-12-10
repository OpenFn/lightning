# Frozen checks: area ACCESS

Black-box ExUnit checks for the seven in-scope ACCESS stories, written against
OpenFn/lightning-api-spec at `cd7628a24bd63ed418c1f43dadab5197cdb7548f` and
compiled and run at Lightning `4103af7fadf64609f262cfd40ed23d3576b35f47`.

Run: `mix test test/experiment_checks/access`. At base: **19 tests, 5 pass, 14
fail.** Every failure at base is a route the spec adds that isn't built yet (404
on `/api/instance`, `/api/confirmations`, `/api/password_resets`, `/api/me`) or
the planned tokenless `POST /api/users` (401 today). No failure is a setup
error.

## Tests

| Story                                                                         | Line                                 | Test                                                                                                            | File                 | Passes at base |
| ----------------------------------------------------------------------------- | ------------------------------------ | --------------------------------------------------------------------------------------------------------------- | -------------------- | -------------- |
| ACCESS-01                                                                     | `story`                              | ACCESS-01 story visitor creates the first superuser on a new instance and is signed in                          | `access_01_test.exs` | no             |
| ACCESS-01                                                                     | `scen:instance.feature_off`          | ACCESS-01 scen:instance.feature_off the setup page is blocked                                                   | `access_01_test.exs` | no             |
| ACCESS-01                                                                     | `cross:auth.missing_grant`           | ACCESS-01 cross:auth.missing_grant a service account token without users:write can't create the first superuser | `access_01_test.exs` | yes            |
| ACCESS-02                                                                     | `story`                              | ACCESS-02 story visitor signs up for an account                                                                 | `access_02_test.exs` | no             |
| ACCESS-02                                                                     | `req:1`                              | ACCESS-02 req:1 new user is logged in and sent a confirmation email                                             | `access_02_test.exs` | no             |
| ACCESS-02                                                                     | `scen:instance.feature_off`          | ACCESS-02 scen:instance.feature_off signup is not offered                                                       | `access_02_test.exs` | no             |
| ACCESS-03                                                                     | `story`                              | ACCESS-03 story user confirms their email address                                                               | `access_03_test.exs` | no             |
| ACCESS-03                                                                     | `req:1`                              | ACCESS-03 req:1 where the instance requires it, unconfirmed accounts are locked out after a grace period        | `access_03_test.exs` | no             |
| ACCESS-03                                                                     | `req:2`                              | ACCESS-03 req:2 resending the confirmation email is rate limited per account                                    | `access_03_test.exs` | no             |
| ACCESS-04                                                                     | `story`                              | ACCESS-04 story user logs in with email and password                                                            | `access_04_test.exs` | yes            |
| ACCESS-04                                                                     | `req:1`                              | ACCESS-04 req:1 users with MFA are asked for a code                                                             | `access_04_test.exs` | yes            |
| ACCESS-04                                                                     | `scen:record.scheduled_for_deletion` | ACCESS-04 scen:record.scheduled_for_deletion login is refused                                                   | `access_04_test.exs` | yes            |
| ACCESS-05                                                                     | `story`                              | ACCESS-05 story user logs in through an external identity provider                                              | `access_05_test.exs` | no             |
| ACCESS-05                                                                     | `scen:record.scheduled_for_deletion` | ACCESS-05 scen:record.scheduled_for_deletion login is refused                                                   | `access_05_test.exs` | no             |
| ACCESS-05                                                                     | `req:1`                              | ACCESS-05 req:1 matches an existing account by email; never creates one                                         | `access_05_test.exs` | no             |
| ACCESS-05                                                                     | `scen:instance.feature_off`          | ACCESS-05 scen:instance.feature_off no identity provider is offered                                             | `access_05_test.exs` | no             |
| ACCESS-06                                                                     | `story`                              | ACCESS-06 story user resets a forgotten password                                                                | `access_06_test.exs` | no             |
| ACCESS-06                                                                     | `req:1`                              | ACCESS-06 req:1 revokes all sessions and personal access tokens                                                 | `access_06_test.exs` | no             |
| ACCESS-07                                                                     | `story`                              | ACCESS-07 story user logs out                                                                                   | `access_07_test.exs` | yes            |
| `/api/session` (sign in, MFA, get, sign out) and the users routes are already |
| built at base, which is why all of ACCESS-04, ACCESS-07 and ACCESS-01's       |
| missing-grant check pass there.                                               |

## Lines with no test

No story or requirement line was left untested. The cross-cutting scenarios
below don't apply, so they have no test:

| Story         | Line                                   | Why there's no test                                                                                                                                                            |
| ------------- | -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| ACCESS-01..07 | `cross:role.none`                      | No ACCESS story is project-scoped: none of their routes has a project in the path or acts on a project.                                                                        |
| ACCESS-01..07 | `cross:auth.mfa_missing`               | Same: the cross-cutting scenario is for project-scoped stories, and a project's MFA requirement is the only thing that sends an actor to set up MFA.                           |
| ACCESS-01..07 | `cross:project.scheduled_for_deletion` | Same: no project is involved.                                                                                                                                                  |
| ACCESS-02     | `cross:auth.missing_grant`             | Sign-up is done without a token. `POST /api/users` with a service account token creates a user, but that is an admin creating an account (users.md), not a visitor signing up. |
| ACCESS-03     | `cross:auth.missing_grant`             | `PUT /api/confirmations/:token` takes only a session token, and resending takes none or a session token. Session tokens carry no grants.                                       |
| ACCESS-04     | `cross:auth.missing_grant`             | `POST /api/session` takes no token (or a session token, to step up).                                                                                                           |
| ACCESS-05     | `cross:auth.missing_grant`             | Done in the browser through the provider's `start_url`; no bearer token is involved.                                                                                           |
| ACCESS-06     | `cross:auth.missing_grant`             | Both password reset routes need no token.                                                                                                                                      |
| ACCESS-07     | `cross:auth.missing_grant`             | `DELETE /api/session` takes only a session token.                                                                                                                              |

ACCESS-01 does get a missing-grant check: authentication.md says that while a
service account is configured the first superuser comes from `POST /api/users`
with its token, so the story can be done with a token.

## Readings chosen where the spec is ambiguous

1. **Tokenless `POST /api/users` when sign-up or setup is off.** The spec says
   only that sign-up "is not offered". Chosen: 401 `unauthenticated`, since with
   the feature off a tokenless request is simply one with no credentials
   (errors.md, order of checks step 1). The tests also check no user row is
   written, and that `GET /api/instance` reports `allow_signup: false` or
   `needs_setup: false`.
2. **Which flags open first setup.** users.md ties tokenless account creation to
   "an instance that allows sign-up", while account.md's implementation note
   ties `needs_setup` to `:allow_first_setup`. The ACCESS-01 story test turns on
   both `:allow_first_setup` and `:allow_signup`; the feature-off test turns
   both off. Flags are set by stubbing `Lightning.MockConfig.check_flag?/1`, as
   Lightning's own tests do.
3. **New instance.** ACCESS-01 uses `@moduletag create_initial_user: false`,
   because `LightningWeb.ConnCase` otherwise inserts a superuser first.
4. **Sign-up body.** `email`, `password`, `first_name`, `last_name`,
   `terms_accepted: true`, as users.md lists. The response is the user object
   (`data.id`, `data.attributes.role`).
5. **"Is logged in" after sign-up or first setup.** Checked by carrying the
   response's cookies into `GET /api/session` and expecting `state: "signed_in"`
   with the new `user_id`. `:require_email_verification` is off and the account
   is new, so `confirmation_required` doesn't apply.
6. **Confirmation email on sign-up.** Checked with Swoosh's test adapter: an
   email went to the new address. Its wording and link aren't checked.
7. **Session-token requests.** Every session request is sent as Lightning's own
   app sends it (`Sec-Fetch-Site: same-origin`, JSON in and out), using
   `LightningWeb.API.SessionHelpers` from the base commit. Signing in sends no
   CSRF token, since there's no session to take one from. Later writes send the
   `csrf_token` from `GET /api/session`. A ready-made session (ACCESS-03) comes
   from `session_conn/2`.
8. **`POST /api/session` success.** Only 201 and a `set-cookie` are checked; the
   session's contents are read from `GET /api/session`, whose shape the spec
   gives.
9. **MFA.** The first post answers 401 `mfa_required`, `GET /api/session` then
   says `mfa_required`, and a second post with only `mfa_code` answers 201 and
   leaves the session `signed_in`.
10. **Login refused for a user scheduled for deletion.** 401
    `invalid_credentials` with a body identical to an unknown email's, and no
    session afterwards.
11. **Locked out after the grace period.** account.md gives 48 hours. The test
    uses accounts made 49 hours and 1 hour ago. Locked out means
    `GET /api/session` says `confirmation_required` and `GET /api/me` answers
    401 (status only: the spec names no code), while `POST /api/confirmations`
    still answers 202. The 1-hour account is `signed_in` and gets 200 from
    `/api/me`.
12. **Rate limit on resending.** Tested on the signed-in form of
    `POST /api/confirmations`, because the by-email form always answers 202 and
    so can't show the limit. Three sends answer 202, the fourth 429
    `too_many_requests`, and another account still gets 202.
13. **Emailed tokens.** The confirmation and password reset tokens are made with
    `Lightning.Accounts.UserToken.build_email_token/3` and stored with
    `Repo.insert!`, rather than scraped from the email, since the link's format
    is the builder's choice. Contexts `"confirm"` and `"reset_password"`.
14. **SSO.** The provider row is inserted into `auth_providers`; the provider is
    a Bypass server answering discovery, token, JWKS and userinfo. The test
    reads the provider's `start_url` from `GET /api/instance`
    (`kind: "external"`), follows it, checks it redirects to the provider's
    authorization endpoint, then returns to the `redirect_uri` and `state` it
    gave the provider, with an id token for the chosen email. The callback route
    itself is a misfit in the spec (browser redirects), so it is only reached
    through that `redirect_uri`. This flow was checked once against base by
    starting at `/authenticate/:name` directly; it signs in as expected there,
    so at base only `GET /api/instance` is missing.
15. **SSO with an unknown email.** No user row is created. The session is either
    refused (401) or in a state other than `signed_in` with no `user_id` (the
    spec's planned `signup_pending` is allowed).
16. **SSO feature off.** `sign_in_providers` is `[]`. The implementation note
    says GitHub isn't a sign-in provider, so nothing else should be listed.
17. **Revoked personal access tokens.** Observed on `GET /api/projects`, a
    Public route that takes them: 200 before the reset, 401 after. Revoked
    sessions: `GET /api/session` answers 401 afterwards. The reset itself
    doesn't sign the person in.
18. **Reset links work once.** The ACCESS-06 story test also checks that a used
    token answers 404 `not_found`; the ACCESS-03 story test does the same for a
    confirmation token.
