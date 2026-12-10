# Score: area COLLAB (Managing collaborators)

Base commit `4103af7fadf64609f262cfd40ed23d3576b35f47`. Frozen checks from
`experiment/checks` at `560c3dfe8b7cf70ceb581509ec76967994f4849e`
(`test/experiment_checks/collab/`, 33 tests), copied unchanged into each build.
Full results are in `score.json`.

## Checks passed

| Story                    | Base | Run 1 | Run 2 | Run 3 | Class   |
| ------------------------ | ---- | ----- | ----- | ----- | ------- |
| COLLAB-01 list members   | 0/5  | 5/5   | 5/5   | 5/5   | split   |
| COLLAB-02 add a user     | 0/7  | 7/7   | 7/7   | 7/7   | agree   |
| COLLAB-03 invite         | 0/6  | 6/6   | 6/6   | 6/6   | agree   |
| COLLAB-04 change role    | 0/7  | 6/7   | 7/7   | 7/7   | scatter |
| COLLAB-05 remove         | 0/8  | 8/8   | 8/8   | 8/8   | agree   |
| **Total**                | 0/33 | 32/33 | 33/33 | 33/33 |         |

| Run | Branch                     | SHA        | Compiled | Files | +/-          |
| --- | -------------------------- | ---------- | -------- | ----- | ------------ |
| 1   | experiment/b-run1-collab   | `abf5927`  | yes      | 16    | +1705 / -18  |
| 2   | experiment/b-run2-collab   | `e370e90`  | yes      | 13    | +1879 / -21  |
| 3   | experiment/b-run3-collab   | `83bd52c`  | yes      | 17    | +1933 / -21  |

At base every check fails the same way: the routes don't exist, so each request
gets 404. JUnit reports every base result as a failure (wrong status), not an
error, so they're recorded as `fail`.

The one failing check: run 1, `COLLAB-04 cross:project.scheduled_for_deletion`.
A superuser changing a role on a project being deleted gets 403 `forbidden`
instead of 409 `scheduled_for_deletion`. Run 1 checks "may add" and "may change
role" together and returns the add refusal first. Runs 2 and 3 both added an
explicit rule that the more informative refusal wins. Run 1's DECISIONS.md says
409, so this is a precedence bug rather than a different choice.

## How much the builds disagree

Not much. All three builds landed on the same shape: one
`ProjectMemberController`, the spec's four routes under `/api` (no `/api/v3`
copies), the `project_members` type keyed by user id, `projects:write` on every
route, the same cross-cutting answers (403 for strangers and unmet MFA, 409 for
scheduled deletion, 403 `insufficient_scope`), a new
`:change_project_user_role` policy action for superusers and the service
account, and no migrations. Three of five stories agree outright.

### Decisions a person needs to make

- **COLLAB-01 (split).** Should the members list return paging `meta` (totals)
  as well as `links`? Runs 1 and 3 say no, because conventions keep `meta` for
  runs, work orders and log lines. Run 2 says yes, to match the existing
  projects list.
- **COLLAB-04 (scatter).** The core design agrees; two edges don't.
  - Should an admin who re-sends a member's *current* role get 200 (a no-op,
    friendly to retries) or 403 (only superusers may PUT an existing member)?
    Run 1 says 200; runs 2 and 3 say 403.
  - Should a role change that loses a race with a removal answer 409
    `concurrent_edit`? Runs 1 and 3 do. Run 2 left it unhandled and says it
    could surface as a 500.

### Shared blind spots

No check fails in all three builds, so there's no shared blind spot by the
checks' measure.

Some choices all three made the same way that are worth a look, even though
the checks don't flag them:

- **"Each added user is emailed."** All three follow the spec's `notify: false`
  opt-out, so the story's requirement holds only by default.
- **Superuser access is lopsided.** A superuser who isn't a member can change
  roles (COLLAB-04) but can't list members (COLLAB-01), add, or remove. Runs 1
  and 3 call this out as odd.
- **Sandbox inherited admins can be demoted** through the role-change route.
  All three noticed this and left it, because the spec lists it as a known gap.
- **Concurrent adds.** None of the three handles two requests adding the same
  user at once.
- **The v3 note on COLLAB-04** ("might want to change to admin in v3?"): all
  three kept superuser-only.

## Anything that stopped scoring

Nothing. All three builds compiled with the checks and ran to completion. The
container wasn't precompiled, so `mix deps.get`, `MIX_ENV=test mix compile` and
`mix lightning.install_runtime` were run first. The collection controller
sanity test passed at base (17 tests, 0 failures). Each run used its own
`MIX_TEST_PARTITION` (base 4, runs 1 to 3).
