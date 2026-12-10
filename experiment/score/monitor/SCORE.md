# Score: area MONITOR

Base `4103af7fadf64609f262cfd40ed23d3576b35f47`. Frozen checks
`test/experiment_checks/monitor/` at `560c3dfe8b7cf70ceb581509ec76967994f4849e`
(17 tests). Each run compiled and ran cleanly in its own worktree and database
partition. Full per-test results are in `score.json`.

## Checks passed

| Story      | Base  | Run 1 | Run 2 | Run 3 |
| ---------- | ----- | ----- | ----- | ----- |
| MONITOR-01 | 6/7   | 6/7   | 6/7   | 6/7   |
| MONITOR-02 | 6/6   | 6/6   | 6/6   | 6/6   |
| MONITOR-03 | 4/4   | 4/4   | 4/4   | 4/4   |
| **Total**  | 16/17 | 16/17 | 16/17 | 16/17 |

The only failing check, everywhere, is MONITOR-01 req:2 (project summary on the
workflow list): `stats` is `nil` on `GET /api/projects/:project_id/workflows?include=stats`.
No build changed a check result relative to base.

| Run | Branch                      | SHA        | Files | +/-         |
| --- | --------------------------- | ---------- | ----- | ----------- |
| 1   | experiment/b-run1-monitor   | `4af368d7` | 7     | +1041 / -51 |
| 2   | experiment/b-run2-monitor   | `27a1476b` | 13    | +940 / -54  |
| 3   | experiment/b-run3-monitor   | `93c75412` | 15    | +1181 / -47 |

## Divergence

| Story      | Class   | Camps         |
| ---------- | ------- | ------------- |
| MONITOR-01 | scatter | [1] [2] [3]   |
| MONITOR-02 | scatter | [1] [2] [3]   |
| MONITOR-03 | scatter | [1] [2] [3]   |

All three builds attempted all three stories, made no migrations and used the
same authorisation rule (`{:project_users, :access_project}` via `Target`, with
`projects:write` for tokens where tokens are accepted). Most of the scatter
comes from one cross-cutting choice repeated per story: **which door the health
routes use**. Run 1 serves everything on both the `/api` session and `/api/v3`
tokens; run 2 keeps session only; run 3 moves to `/api/v3` tokens only.

### Decisions a person needs to make

1. **MONITOR-01: where does the project summary on the workflow list live?**
   Run 1 built its own route, `GET /api/projects/:id/health/workflows`, and
   backed out `include=stats` because an existing v3 test pinned it as refused.
   Runs 2 and 3 built `include=stats` on the v3 workflow list and changed that
   test; run 2 puts each workflow's stats in resource `meta.stats`, run 3 in
   `attributes.stats` (both put project totals in document `meta.stats`).
2. **All stories: should health be reachable by API token, by the web session,
   or both?** Run 1 both, run 2 session only, run 3 token only.
3. **MONITOR-02: does "errors over time" need a project failures slice?** Runs
   1 and 2 add project `health/outcomes` and `health/failures` beside
   `health/runs`; run 3 ships `health/runs` only and treats per-state buckets as
   the errors.
4. **MONITOR-03 (minor): should jobs with no steps in the window appear
   zero-filled?** Run 1 yes; runs 2 and 3 leave them out. The design itself
   (per-job step counts at `.../health/steps`, days 1/7/30) is the same in all
   three.

### Shared blind spots

- **MONITOR-01 req:2.** None of the three built `include=stats` on the route the
  spec names, the v2 `GET /api/projects/:project_id/workflows` with a flat
  `stats` object per workflow. Runs 2 and 3 built it on `/api/v3` in JSON:API
  shape, run 1 on a new route, so all three fail the check the same way base
  does. They disagree on the alternative, but they all missed the spec's route.
- **Period.** All three read "the period can be changed" as the fixed 1/7/30
  day set, not free `from`/`to` dates.
- **Checks don't reach the new work.** MONITOR-02 and MONITOR-03 checks pass at
  base through existing routes (the project run list with date and state
  filters; workflow `health/runs`). The builds' new project health and
  `health/steps` routes are not exercised by the frozen checks, so the 16/17
  for every run says nothing about whether that new work is right.

## Anything that stopped scoring

Nothing. One setup note: the shared `deps/` copied from the main checkout was
missing packages, so each worktree needed `mix deps.get` before the checks
would run. That was an environment fix, not a change to any build or check.
