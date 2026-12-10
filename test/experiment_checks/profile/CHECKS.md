# Frozen checks: area PROFILE

Black-box ExUnit checks for the 13 PROFILE stories ("Managing your own
account"), written against OpenFn/lightning-api-spec at
`cd7628a24bd63ed418c1f43dadab5197cdb7548f` and compiled and run at Lightning
`4103af7fadf64609f262cfd40ed23d3576b35f47`.

Run them with `mix test test/experiment_checks/profile`. Select one line with
`--only story:PROFILE-03` or `--only story_line:req:2`.

- One file per story, `profile_NN_test.exs`, modules under
  `LightningWeb.ExperimentChecks.Profile`.
- `helpers.exs` holds the shared HTTP and seeding helpers; each test file loads
  it with `Code.require_file/2`. It is not a test file, so `mix test` prints a
  one-line `test_load_filters` warning naming it. That warning is harmless.
- Everything goes through HTTP. Seeding uses only factories (`:user`,
  `:user_totp`, `:backup_code`, `:project`, `:project_repo_connection`),
  `Lightning.Accounts.generate_api_token/1` (to seed a personal access token,
  which the spec only lets a stepped-up session create), and reads or updates of
  `users`, `user_tokens` and `user_backup_codes`, all of which exist at the base
  commit.
- Result at base: **37 tests, 3 pass, 34 fail.** The failures are the routes and
  behaviour that aren't built yet: no `/api/me/mfa`, `/api/me/tokens` writes,
  `/api/me/github_connection` or `/api/instance`; no step-up on
  `POST /api/session` (base answers 422 `required` at `#/email`); and
  `PATCH /api/users/:id` still refuses every person (403 `forbidden`). The three
  that pass are refusals the spec already promises of today's
  `PATCH /api/users/:id`.

## Tests

| Story      | Line                      | Test                                                                                      | File                | Passes at base |
| ---------- | ------------------------- | ----------------------------------------------------------------------------------------- | ------------------- | -------------- |
| PROFILE-01 | story                     | PROFILE-01 story a user changes their own name with a personal access token               | profile_01_test.exs | no             |
| PROFILE-01 | cross:auth.missing_grant  | PROFILE-01 cross:auth.missing_grant a token without the users grant is refused            | profile_01_test.exs | yes            |
| PROFILE-02 | story                     | PROFILE-02 story a user changes their email address and confirms it                       | profile_02_test.exs | no             |
| PROFILE-02 | req:1                     | PROFILE-02 req:1 change takes effect only after confirming the new address                | profile_02_test.exs | no             |
| PROFILE-02 | cross:auth.missing_grant  | PROFILE-02 cross:auth.missing_grant a personal access token can't change the email        | profile_02_test.exs | yes            |
| PROFILE-03 | story                     | PROFILE-03 story a user changes their password                                            | profile_03_test.exs | no             |
| PROFILE-03 | req:1                     | PROFILE-03 req:1 requires the current password                                            | profile_03_test.exs | no             |
| PROFILE-03 | req:2                     | PROFILE-03 req:2 revokes all other sessions and personal access tokens                    | profile_03_test.exs | no             |
| PROFILE-03 | cross:auth.missing_grant  | PROFILE-03 cross:auth.missing_grant a personal access token can't change the password     | profile_03_test.exs | yes            |
| PROFILE-04 | story                     | PROFILE-04 story a user turns on multi-factor authentication                              | profile_04_test.exs | no             |
| PROFILE-04 | req:1                     | PROFILE-04 req:1 backup codes are issued                                                  | profile_04_test.exs | no             |
| PROFILE-04 | cross:auth.missing_grant  | PROFILE-04 cross:auth.missing_grant a personal access token can't set up MFA              | profile_04_test.exs | no             |
| PROFILE-05 | story                     | PROFILE-05 story a user views their MFA backup codes                                      | profile_05_test.exs | no             |
| PROFILE-05 | scen:auth.sudo_expired    | PROFILE-05 scen:auth.sudo_expired must re-enter their password or an MFA code first       | profile_05_test.exs | no             |
| PROFILE-05 | cross:auth.missing_grant  | PROFILE-05 cross:auth.missing_grant a personal access token can't read backup codes       | profile_05_test.exs | no             |
| PROFILE-06 | story                     | PROFILE-06 story a user regenerates their MFA backup codes                                | profile_06_test.exs | no             |
| PROFILE-06 | req:1                     | PROFILE-06 req:1 old codes stop working                                                   | profile_06_test.exs | no             |
| PROFILE-06 | scen:auth.sudo_expired    | PROFILE-06 scen:auth.sudo_expired must re-enter their password or an MFA code first       | profile_06_test.exs | no             |
| PROFILE-06 | cross:auth.missing_grant  | PROFILE-06 cross:auth.missing_grant a personal access token can't regenerate backup codes | profile_06_test.exs | no             |
| PROFILE-07 | story                     | PROFILE-07 story a user turns off multi-factor authentication                             | profile_07_test.exs | no             |
| PROFILE-07 | cross:auth.missing_grant  | PROFILE-07 cross:auth.missing_grant a personal access token can't turn off MFA            | profile_07_test.exs | no             |
| PROFILE-08 | story                     | PROFILE-08 story a user creates a personal access token                                   | profile_08_test.exs | no             |
| PROFILE-08 | req:1                     | PROFILE-08 req:1 token value is shown only once                                           | profile_08_test.exs | no             |
| PROFILE-08 | cross:auth.missing_grant  | PROFILE-08 cross:auth.missing_grant a personal access token can't create another          | profile_08_test.exs | no             |
| PROFILE-09 | story                     | PROFILE-09 story a user deletes a personal access token                                   | profile_09_test.exs | no             |
| PROFILE-09 | req:1                     | PROFILE-09 req:1 deleted token stops working immediately                                  | profile_09_test.exs | no             |
| PROFILE-09 | cross:auth.missing_grant  | PROFILE-09 cross:auth.missing_grant a token without the grant can't delete tokens         | profile_09_test.exs | no             |
| PROFILE-10 | story                     | PROFILE-10 story a user is offered a GitHub connection and sees it connected              | profile_10_test.exs | no             |
| PROFILE-10 | scen:instance.feature_off | PROFILE-10 scen:instance.feature_off not offered                                          | profile_10_test.exs | no             |
| PROFILE-11 | story                     | PROFILE-11 story a user disconnects their GitHub account                                  | profile_11_test.exs | no             |
| PROFILE-11 | cross:auth.missing_grant  | PROFILE-11 cross:auth.missing_grant a personal access token can't disconnect GitHub       | profile_11_test.exs | no             |
| PROFILE-12 | story                     | PROFILE-12 story a user opts in to experimental features                                  | profile_12_test.exs | no             |
| PROFILE-12 | cross:auth.missing_grant  | PROFILE-12 cross:auth.missing_grant a token without the grant can't opt in                | profile_12_test.exs | no             |
| PROFILE-13 | story                     | PROFILE-13 story a user deletes their own account                                         | profile_13_test.exs | no             |
| PROFILE-13 | req:1                     | PROFILE-13 req:1 account is disabled and its sessions and tokens revoked at once          | profile_13_test.exs | no             |
| PROFILE-13 | scen:actor.superuser      | PROFILE-13 scen:actor.superuser refused                                                   | profile_13_test.exs | no             |
| PROFILE-13 | cross:auth.missing_grant  | PROFILE-13 cross:auth.missing_grant a personal access token can't delete the account      | profile_13_test.exs | no             |

## Lines not tested

| Story      | Line                                                                                        | Why                                                                                                                                                                                                |
| ---------- | ------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PROFILE-02 | scen:auth.unconfirmed (correcting the address from the confirmation screen is rate limited) | No route. account.md, Get the session, says the confirmation page "lets the person correct a mistyped address (`Accounts.request_email_correction/2`, rate limited), which no route here covers."  |
| PROFILE-13 | req:1, second half ("it is purged later with its credentials")                              | Purging happens after the instance's retention period, from a background job, with no route that triggers or reports it. The first half (disabled, sessions and tokens revoked at once) is tested. |
| PROFILE-10 | cross:auth.missing_grant                                                                    | The story isn't done with a token. Connecting happens in the browser through `github_connect_url`, and `GET /api/instance` takes no token, so there is no grant to lack.                           |
| All 13     | cross:role.none, cross:auth.mfa_missing, cross:project.scheduled_for_deletion               | None of the PROFILE stories is project-scoped: every route is about the caller's own account (`/api/me…`, `/api/users/:own_id`, `/api/session`, `/api/instance`).                                  |

## Ambiguous readings chosen

1. **Path prefix and body shape (the biggest one).** The spec writes every route
   under `/api` with flat JSON bodies. The base commit already serves account
   routes under `/api/v3` (`GET /api/v3/me`, `GET /api/v3/me/tokens`), and its
   own rules (`.claude/rules/api.md`) say `/api` is v2 and frozen and every new
   request or response shape goes under `/api/v3` as a JSON:API resource
   document. So every request is sent first to the `/api/v3` form of the spec's
   path and, if that answers 404, to the spec's own `/api` path. User writes
   (`PATCH /api/users/:id`) go to v3 as
   `{"data": {"type": "users", "id": …, "attributes": {…}}}` and to v2 flat.
   Other bodies (`PUT /api/me/mfa`, `POST /api/session`) are sent flat to both,
   since the spec names no resource type for them. Responses are read in either
   shape: a resource object's `attributes` are lifted beside its `id`.
   `/api/session` exists only under `/api` at base, and the fallback reaches it.
2. **How a session token is driven.** `POST /api/session` with `email` and
   `password` (and `mfa_code` in the same body when the account has MFA, sending
   the code again alone if the build answers `mfa_required` first). Cookies
   carry over between requests. Every write first reads `csrf_token` from
   `GET /api/session` and sends it as `x-csrf-token`. Every session request
   carries `origin` set to the instance URL and `sec-fetch-site: same-origin`,
   for "only accepts it on requests from its own pages".
3. **Step-up.** "Post `password` or `mfa_code` again" while signed in: the
   checks post `{"password": …}` to `POST /api/session` and accept any 2xx.
   Whether a fresh sign-in already counts as stepped up isn't stated, so the
   sudo-expired checks (PROFILE-03 req:1, PROFILE-05 and PROFILE-06
   `scen:auth.sudo_expired`) also push the user's `user_tokens` rows ten minutes
   into the past before asking, so a step-up kept there has lapsed whichever way
   a build reads it. A failed step-up (wrong password) is only required not to
   be 2xx.
4. **"Requires the current password" (PROFILE-03 req:1).** The spec replaces the
   current-password field with a stepped-up session ("`password`, with a session
   token stepped up"). The check is that a session without a step-up, or one
   whose step-up was refused for a wrong password, gets 403 `step_up_required`
   and the stored hash doesn't change.
5. **The grant a token lacks (`cross:auth.missing_grant`).** A personal access
   token has no grants and a session token isn't a bearer token, so the check
   depends on what the route takes:
   - Routes that take a personal access token (`PATCH /api/users/:id` for names
     and `experimental_features`, `DELETE /api/me/tokens/:id`): a GitHub sync
     token, which holds only `projects:provision` and which authentication.md
     says gets 403 `insufficient_scope` on any other `/api` route. users.md says
     the same of `/api/users`.
   - Routes that take only a session token (email, password, MFA, backup codes,
     creating tokens, GitHub disconnect, account deletion): a personal access
     token, which gets 403 `forbidden` ("Sending `email` or `password` on a
     personal access token answers 403 `forbidden`"; errors.md: forbidden is
     also "sent ... to a token kind the route isn't open to"). errors.md also
     lists 401 `invalid_token` for "this route doesn't accept its kind"; the 403
     reading was taken because users.md and account.md (`GET /api/me` for a
     service account) both state 403 for a specific route.
6. **Where `GET /api/me` puts the account-page fields.** "It adds what the
   account page shows" without a location. The checks accept them under
   `data.attributes` or directly under `data`.
7. **GitHub connected.** The spec gives `github: {"connected", "expires_at"}`;
   base's v3 `/me` sends `github_connected`. Either is accepted.
8. **The confirmation link's shape.** The spec doesn't fix the emailed URL.
   PROFILE-02 reads every email delivered to the test process (Swoosh's test
   adapter), takes each link's path segments and query values of 20 or more
   characters, and tries them on `PUT /api/confirmations/:token` until one
   answers 200 with `{"confirmed": "email"}`.
9. **MFA secret encoding (PROFILE-04).** The spec shows `secret` as an opaque
   string. The authenticator key is read the way an authenticator would, from
   the base32 `secret` in `otpauth_uri`, and `secret` is sent back exactly as
   received.
10. **The token id for PROFILE-09.** Personal access tokens are seeded, and
    their `id` is read from `user_tokens` (the list masks values, and the
    masking format isn't fixed). The deleted entry is then checked through
    `GET /api/me/tokens`.
11. **Deleting your own account (PROFILE-13).** Planned additional scope in
    users.md: `DELETE /api/users/:id` on your own id with a session stepped up.
    The superuser refusal is read from the route's stated superuser answer: 422
    `invalid` with a `not_allowed` entry at `path` `id`.
12. **Experimental features (PROFILE-12).** Set with a personal access token
    (the spec says either token) and read back on `GET /api/me` with a session
    token, since the spec lists it among the session-only extras there. Off is
    `false`, not absent.
13. **GitHub feature off (PROFILE-10).** Simulated by clearing the `:github_app`
    application environment, which is what base's
    `Lightning.VersionControl.github_enabled?/0` reads. That file is
    `async: false` because the environment is global.
14. **GitHub can't be reached (PROFILE-11).** `Lightning.Tesla.Mock` (defined at
    base) is stubbed to refuse every call, so the 204 "even if GitHub can't be
    reached" is what's checked.
