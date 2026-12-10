# Score: area CREDENTIAL

Base `4103af7`; checks frozen at `560c3df` (`test/experiment_checks/credential/`,
51 tests, copied unchanged). Each run's checks used their own database
(`MIX_TEST_PARTITION`). Scored 2026-12-10.

| Run | Branch | SHA | Compiled | Files | +/- | Checks passed |
| --- | --- | --- | --- | --- | --- | --- |
| base | — | `4103af7` | yes | — | — | 26/51 |
| 1 | experiment/b-run1-credential | `0d98013` | yes | 26 | +3381 / -21 | 49/51 |
| 2 | experiment/b-run2-credential | `b330799` | yes | 27 | +3254 / -25 | 49/51 |
| 3 | experiment/b-run3-credential | `a53f05f` | yes | 24 | +2935 / -13 | 49/51 |

No build added a migration. All three fail the same two checks.

## Checks by story (passed/total)

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
| --- | --- | --- | --- | --- | --- |
| CREDENTIAL-01 | 4/4 | 4/4 | 4/4 | 4/4 | agree |
| CREDENTIAL-02 | 0/3 | 3/3 | 3/3 | 3/3 | split |
| CREDENTIAL-03 | – | – | – | – | agree |
| CREDENTIAL-04 | 6/6 | 6/6 | 6/6 | 6/6 | agree |
| CREDENTIAL-05 | 3/3 | 3/3 | 3/3 | 3/3 | agree |
| CREDENTIAL-06 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| CREDENTIAL-07 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| CREDENTIAL-08 | 0/2 | 2/2 | 2/2 | 2/2 | split |
| CREDENTIAL-09 | 0/7 | 6/7 | 6/7 | 6/7 | split |
| CREDENTIAL-10 | 0/8 | 8/8 | 8/8 | 8/8 | scatter |
| CREDENTIAL-11 | 0/3 | 2/3 | 2/3 | 2/3 | split |
| CREDENTIAL-12 | 3/5 | 5/5 | 5/5 | 5/5 | agree |
CREDENTIAL-03 has no checks: authorising with a provider is a browser redirect,
and the refresh happens inside a run.

## Decisions to make

The builds mostly agree on routes, status codes and fields. They follow the
same spec, and every new route sits in the v2 `/api` scope. Where they part
ways, it's a choice the spec leaves open:

- **CREDENTIAL-02 (split 1,2 | 3):** When an OAuth client is replaced, is
  `project_ids` the whole list, so links left out are removed, or does it only
  add links? Runs 1 and 2 replace it; run 3 only adds. Run 3 also doesn't page
  the lists.
- **CREDENTIAL-08 (split 1,3 | 2):** Should the service account get 404/400 for
  an unknown or malformed credential id on the environment routes, as it does
  on `GET /api/credentials/:id`? Run 2 says yes; runs 1 and 3 answer 403 to
  everyone.
- **CREDENTIAL-09 (split 1,2 | 3):** May a project owner or admin unlink someone
  else's credential from their project? Runs 1 and 2 say yes; run 3 keeps
  unlinking to the credential's owner and the service account.
- **CREDENTIAL-10 (scatter):** Can the service account replace and delete
  keychains, given it can't create them (`created_by_id` must be a user), and
  is the list paged? Run 1: replace and delete allowed, list paged. Run 2: all
  writes refused, list paged. Run 3: all writes refused, list not paged.
- **CREDENTIAL-11 (split 1,3 | 2):** When a transfer is already pending, does
  starting it again resend the email? Runs 1 and 3 answer 200 and send nothing;
  run 2 resends with a new token.

Agree: 01, 03, 04, 05, 06, 07 and 12. All three chose 409
`scheduled_for_deletion` over the story map's "not found" for a project being
deleted. All three followed the story over the spec in refusing the service
account on scheduled deletion (12). All three refuse the service account on
OAuth client and keychain creation, which the spec allows, because those
contexts need a user as owner.

## Shared blind spots

- **CREDENTIAL-09 req:1 (all fail, 403 vs 422):** All three check the caller's
  project role before checking that the credential's owner belongs to the
  project. So when the owner links to a project they aren't in, they get 403
  `forbidden`, not the 422 `invalid` with `no_access` at `project_id` that the
  check expects. Every build's DECISIONS.md promises the 422, but none reaches
  it when the caller is that owner.
- **CREDENTIAL-11 req:2 (all fail, 404):** None built
  `PUT /api/confirmations/:token`. All three treat it as the account area's
  route and rely on the browser page `/credentials/transfer/:token`. Whether
  this area should own that route is itself an open question.
- **CREDENTIAL-03 (no checks):** None added the planned `oauth` block
  (`scopes`, `expires_at`, `reauthorization_required`) to the credential.

## Notes

- Nothing stopped any run from being scored: all compiled and all 51 checks ran.
- Results come from the JUnit report. Every non-pass was an assertion
  failure (`fail`); there were no errors. Per-test results are in `score.json`.
- Divergence was read from each build's DECISIONS.md and router diff, with
  paging and unlink paths confirmed in code.
