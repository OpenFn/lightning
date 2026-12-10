# Score: area ACCESS

Three independent builds from `4103af7`, scored against the frozen checks in
`test/experiment_checks/access/` at `560c3dfe` (copied in unchanged). All three
builds compiled with the checks, and every check ran (no errors).

| Run | Branch | SHA | Files | +/- | Checks passed |
| --- | --- | --- | --- | --- | --- |
| base | — | `4103af7` | — | — | 5/19 |
| 1 | `experiment/b-run1-access` | `78988ac` | 16 | +1442 / -32 | 13/19 |
| 2 | `experiment/b-run2-access` | `a508529` | 14 | +1469 / -23 | 15/19 |
| 3 | `experiment/b-run3-access` | `619c5dd` | 15 | +1414 / -28 | 18/19 |

## Checks passed by story

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
| --- | --- | --- | --- | --- | --- |
| ACCESS-01 first superuser | 1/3 | 2/3 | 3/3 | 3/3 | split (1 / 2,3) |
| ACCESS-02 sign up | 0/3 | 2/3 | 3/3 | 3/3 | split (1 / 2,3) |
| ACCESS-03 confirm email | 0/3 | 2/3 | 2/3 | 2/3 | scatter |
| ACCESS-04 log in | 3/3 | 3/3 | 3/3 | 3/3 | agree |
| ACCESS-05 SSO | 0/4 | 1/4 | 1/4 | 4/4 | split (1,2 / 3) |
| ACCESS-06 reset password | 0/2 | 2/2 | 2/2 | 2/2 | split (1,3 / 2) |
| ACCESS-07 log out | 1/1 | 1/1 | 1/1 | 1/1 | agree |

ACCESS-04 and ACCESS-07 were already built at base; no build changed them.

What the failures were:

- **Run 1**: the two `instance.feature_off` checks for ACCESS-01 and -02 (got
  501, the check expects 401); the three ACCESS-05 provider checks (empty
  `sign_in_providers`); ACCESS-03 req:1 (shared, below).
- **Run 2**: the three ACCESS-05 provider checks (empty `sign_in_providers`);
  ACCESS-03 req:1.
- **Run 3**: ACCESS-03 req:1 only.

## Decisions a person needs to make

The builds agree on the broad shape: every new route goes under `/api` (not
`/api/v3`) as the spec names it, tokenless `POST /api/users` is only accepted
from Lightning's own pages via a new option on `PersonOrServiceAccountAuth`, no
migrations, and the existing context functions do the work. What differs:

1. **Status when setup or sign-up is off (ACCESS-01, -02).** Should a tokenless
   `POST /api/users` answer 501 `not_implemented` or 401 `unauthenticated`?
   Run 1 says 501 (matching the existing `/api/users/register`); runs 2 and 3
   say 401 (what the route answered before). The checks expect 401.
2. **Terms on first setup (ACCESS-01).** Must the first superuser send
   `terms_accepted`? Run 1 yes; runs 2 and 3 no, like the web first-setup form.
3. **Resend with nothing to go on (ACCESS-03).** With no session and no email,
   is `POST /api/confirmations` a 422 (missing field) or a 401 (no one to send
   to)? Runs 1 and 3 say 422; run 2 says 401.
4. **What a locked-out session may confirm (ACCESS-03).** Only its own account,
   or also an email change or credential transfer? Run 1 says account only;
   runs 2 and 3 allow all three.
5. **Where the SSO provider list comes from (ACCESS-05).** Should
   `sign_in_providers` list every configured provider (stored config), or only
   those whose handler has been loaded (the handler cache)? Run 3 reads the
   config; runs 1 and 2 read the cache, which hides a newly configured provider
   until someone uses it. This is the one difference that changes what a real
   user sees, and it accounts for six of the failed checks.
6. **Password-reset request without an email (ACCESS-06).** 422 or 202? Runs 1
   and 3 refuse with 422; run 2 answers 202 to any object. Run 2 also sends no
   reset email to disabled or scheduled-for-deletion accounts; runs 1 and 3 do.

## Shared blind spot

**ACCESS-03 req:1 fails in all three builds for the same reason.** The check
proves a locked-out session is refused by calling `GET /api/me`, and gets 404
everywhere. Lightning serves that route at `/api/v3/me`. The builds put every
new ACCESS route under `/api` to follow the spec but left `/me` where it was
(it's a profile route, outside this area). The lockout itself already works at
base, and runs 2 and 3 test it against `/api/v3/me`. So this is a path
disagreement between the spec/check and the codebase, not missing behaviour.
It's worth settling whether `/me` belongs under `/api` or `/api/v3` before the
PROFILE area is scored, since the same mismatch will likely show up there.

## Notes on scoring

- Nothing stopped any run from being scored. Each run used its own worktree
  and database partition (`MIX_TEST_PARTITION` 1 to 3, base on 4), with deps
  shared by symlink (no build changed `mix.lock`).
- Results come from each worktree's JUnit report; `score.json` lists every
  check by story and story line.
- Classes count behaviour, routes, status codes, fields and auth approach.
  Differences only in naming, module layout or test files were ignored. The
  builds also differ on how many of the spec's other `GET /api/instance`
  fields they return (run 1 four, runs 2 and 3 most of them); those fields
  belong to other stories, so they don't affect the classes here.
