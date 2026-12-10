# Score: area PROFILE (Managing your own account)

Base `4103af7`, checks frozen at `560c3df` (`test/experiment_checks/profile/`, 37 tests).
Each build was run in its own worktree with its own test database
(`MIX_TEST_PARTITION`), the checks copied in unchanged. All three builds and the
base compiled cleanly, and every check produced a pass or fail (no errors).

| Run | Branch | SHA | Files | +/- |
| --- | --- | --- | --- | --- |
| 1 | experiment/b-run1-profile | `85ade0a` | 18 | +1840 / -21 |
| 2 | experiment/b-run2-profile | `2c8811a` | 23 | +2167 / -22 |
| 3 | experiment/b-run3-profile | `ad8a8b2` | 27 | +2277 / -20 |

## Checks passed per story

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
| --- | --- | --- | --- | --- | --- |
| PROFILE-01 | 1/2 | 1/2 | 1/2 | 2/2 | scatter |
| PROFILE-02 | 1/3 | 1/3 | 2/3 | 1/3 | scatter |
| PROFILE-03 | 1/4 | 1/4 | 2/4 | 2/4 | scatter |
| PROFILE-04 | 0/3 | 1/3 | 1/3 | 3/3 | split |
| PROFILE-05 | 0/3 | 3/3 | 3/3 | 3/3 | split |
| PROFILE-06 | 0/4 | 4/4 | 4/4 | 4/4 | scatter |
| PROFILE-07 | 0/2 | 2/2 | 2/2 | 2/2 | scatter |
| PROFILE-08 | 0/3 | 3/3 | 3/3 | 3/3 | split |
| PROFILE-09 | 0/3 | 2/3 | 2/3 | 2/3 | split |
| PROFILE-10 | 0/2 | 0/2 | 2/2 | 2/2 | scatter |
| PROFILE-11 | 0/2 | 2/2 | 2/2 | 2/2 | split |
| PROFILE-12 | 0/2 | 1/2 | 1/2 | 0/2 | scatter |
| PROFILE-13 | 0/4 | 0/4 | 4/4 | 4/4 | scatter |
| **Total** | **3/37** | **21/37** | **29/37** | **30/37** | |

The base matches the check author's note (3 pass, all of them refusals the
existing `PATCH /api/users/:id` already gives).

## The two decisions that drive most of the spread

Nearly every split and scatter comes back to two area-wide choices, which the
builders made differently and then applied to every story:

1. **v3 JSON:API or v2 flat?** The spec writes `/api/...` with flat bodies; the
   repo's rules freeze `/api` and put new shapes under `/api/v3` as JSON:API
   documents. Runs 1 and 2 built under `/api/v3` with JSON:API bodies; run 3
   built under `/api` with flat bodies, reasoning that new endpoints are allowed
   in v2. The checks try `/api/v3` first and fall back to `/api`, so both can
   pass, but it bit both camps: runs 1 and 2 fail PROFILE-04 because the check
   sends the spec's flat body to `PUT /api/v3/me/mfa`; run 3 fails PROFILE-12
   and PROFILE-02 req:1 because it added `experimental_features` and
   `pending_email` only to v2 `GET /api/me`, while the existing `GET /api/v3/me`
   is what answers first.
2. **Self-edits on `/me` or `/users/:own_id`?** Run 1 built `PATCH`/`DELETE
   /api/v3/me`; runs 2 and 3 followed the spec's `/users/:id` with your own id.
   This alone is most of run 1's lower score (PROFILE-01, 02, 03, 12, 13 all hit
   the base's `/api/users/:id`, which refuses a person).

## Decisions a person needs to make

- **PROFILE-01** (scatter, camps [[1], [2], [3]]): Should a person's self-edits live on PATCH /me or on PATCH /users/:own_id, and under v3 (JSON:API) or v2 (flat)? Run 1 says /api/v3/me, run 2 /api/v3/users/:id, run 3 /api/users/:id.
- **PROFILE-02** (scatter, camps [[1], [2], [3]]): Where should an unconfirmed account correct its address, and does the API need its own PUT /confirmations/:token? Run 1 adds /me/email_corrections, run 2 /email_corrections, run 3 folds it into POST /confirmations and skips the PUT.
- **PROFILE-03** (scatter, camps [[1], [2], [3]]): Is a password change protected by current_password (story), a stepped-up session (spec), or both? Run 1: current_password only. Runs 2 and 3: both. None follows the spec's step-up-only reading.
- **PROFILE-04** (split, camps [[1, 2], [3]]): Do v3 action-style routes such as PUT /me/mfa take JSON:API resource documents or the spec's flat objects? Runs 1 and 2 say JSON:API, run 3 flat (and v2).
- **PROFILE-05** (split, camps [[1, 2], [3]]): Same area-wide question as PROFILE-04: v3 JSON:API or v2 flat? Behaviour agrees.
- **PROFILE-06** (scatter, camps [[1], [2], [3]]): What does regenerating backup codes answer when MFA is off? Runs 1 and 3 say 404 not_found, run 2 403 forbidden.
- **PROFILE-07** (scatter, camps [[1], [2], [3]]): Is turning off MFA idempotent? Run 1 says no (404 when already off), runs 2 and 3 yes (204).
- **PROFILE-08** (split, camps [[1, 2], [3]]): Same area-wide prefix question; run 3 also adds a second token list under v2.
- **PROFILE-09** (split, camps [[1, 2], [3]]): Same area-wide prefix question; behaviour agrees.
- **PROFILE-10** (scatter, camps [[1], [2], [3]]): Where does the GitHub connect URL come from: a per-user /me/github_connection route (run 1) or the public instance document (runs 2 and 3), and is /instance v3 (run 2) or v2 (run 3)?
- **PROFILE-11** (split, camps [[1, 2], [3]]): Same area-wide prefix question; behaviour agrees.
- **PROFILE-12** (scatter, camps [[1], [2], [3]]): Same as PROFILE-01: PATCH /me vs PATCH /users/:own_id, and v3 vs v2. Also: should new account-page fields appear on the existing GET /api/v3/me? Runs 1 and 2 yes, run 3 no.
- **PROFILE-13** (scatter, camps [[1], [2], [3]]): Is self-deletion DELETE /me or DELETE /users/:own_id, and is a superuser refused with 403 forbidden (run 1) or 422 not_allowed (runs 2 and 3)?

Smaller choices where they all agreed, worth confirming once: backup codes are
withheld as `null` rather than refused with `step_up_required` (PROFILE-05);
step-up reuses the LiveView's five-minute sudo token via `POST /api/session`;
the MFA secret travels as base32; no migrations and no audit events anywhere.

## Shared blind spots (all three agree, all three fail)

- **PROFILE-03 story and req:2.** All three require `current_password` in the
  body, following the story's "requires the current password". The spec
  replaced that with a stepped-up session, and the check sends only `password`
  on a stepped-up session, so all three answer 422 (run 1: 403, via the base
  route). The story and spec disagree; whichever is right, the story text
  needs updating to match.
- **PROFILE-09 cross:auth.missing_grant.** All three refuse a GitHub sync token
  with 403 `forbidden` (a person-only policy) where the spec says a token that
  lacks the grant gets 403 `insufficient_scope`. Run 2 does the same on
  PROFILE-01 and PROFILE-12; run 3 passes those only because it reused the
  existing `:write_users` check.

PROFILE-02's story check fails in all three, but for three different reasons
(run 1 route, run 2 response shape, run 3 no `PUT /confirmations/:token`), so
it isn't a shared blind spot.

## Notes on reading the results

- Run 2's PROFILE-02 story failure is narrow: its confirmation answers
  `{"data":{"type":"confirmations","attributes":{"confirmed":"email"}}}` with no
  `id`, and the check compares `data` exactly, so the leftover `type` key fails
  it. The behaviour (email changed after confirming) is otherwise right.
- Run 1's pass on PROFILE-01 cross:auth.missing_grant is incidental: the request
  falls through to the base's `/api/users/:id`, which already answers
  `insufficient_scope`.
- Untested lines (per the checks' CHECKS.md): PROFILE-02 `auth.unconfirmed`
  (all three built a correction route anyway, in three different places), the
  purge half of PROFILE-13 req:1, and PROFILE-10's missing-grant line.
- Nothing stopped scoring any run.
