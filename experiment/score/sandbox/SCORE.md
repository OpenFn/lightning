# Score: area SANDBOX

Base `4103af7f`. Checks are the frozen ones in `test/experiment_checks/sandbox/`
at `560c3dfe` (44 tests), copied unchanged into a worktree of each build and run
with `MIX_TEST_PARTITION=N mix test test/experiment_checks/sandbox`. Everything
compiled; no run was blocked. Full per-test results are in `score.json`.

| Run | Branch                      | SHA        | Files | +/-          | Checks passed |
| --- | --------------------------- | ---------- | ----- | ------------ | ------------- |
| base | (base commit)              | `4103af7f` | 0     | 0            | 5/44          |
| 1   | experiment/b-run1-sandbox   | `3fe473c3` | 22    | +2779 / -28  | 41/44         |
| 2   | experiment/b-run2-sandbox   | `ca9ea394` | 13    | +2229 / -17  | 41/44         |
| 3   | experiment/b-run3-sandbox   | `30bc8720` | 13    | +2239 / -24  | 42/44         |

The base result matches CHECKS.md: only SANDBOX-03 passes, because
`PUT /api/projects/:id` already exists.

## Checks by story

| Story      | Base      | Run 1     | Run 2     | Run 3     | Class   |
| ---------- | --------- | --------- | --------- | --------- | ------- |
| SANDBOX-01 | 0/8       | 7/8       | 8/8       | 8/8       | scatter |
| SANDBOX-02 | 0/6       | 6/6       | 6/6       | 6/6       | split   |
| SANDBOX-03 | 5/5       | 5/5       | 5/5       | 5/5       | split   |
| SANDBOX-04 | 0/9       | 8/9       | 6/9       | 8/9       | scatter |
| SANDBOX-05 | 0/7       | 7/7       | 7/7       | 7/7       | agree   |
| SANDBOX-06 | 0/4       | 3/4       | 4/4       | 3/4       | split   |
| SANDBOX-07 | no checks | no checks | no checks | no checks | scatter |
| SANDBOX-08 | 0/5       | 5/5       | 5/5       | 5/5       | split   |

Failures:

- Run 1: SANDBOX-01 `req:1` (channels aren't copied); SANDBOX-04 `req:1` (422,
  not 403); SANDBOX-06 `cross:auth.mfa_missing` (restore skips MFA).
- Run 2: SANDBOX-04 `req:1` (422, not 403); SANDBOX-04 `req:3` (error: the
  preview is wrapped in `data`, so the check finds no top-level `workflows`);
  SANDBOX-04 `cross:project.scheduled_for_deletion` (422 on the body, not 409).
- Run 3: SANDBOX-04 `req:1` (422, not 403); SANDBOX-06 `cross:auth.mfa_missing`.

## Decisions a person needs to make

- **SANDBOX-01 (scatter).** Should a new sandbox get the parent's channels, and
  if so switched on or off? Run 1 doesn't copy them (base `provision/3` never
  did), run 2 copies them as they are, run 3 copies them switched off so a
  sandbox never proxies live traffic.
- **SANDBOX-02 (split).** Does "collaborates on" include support access? Run 1
  lists membership rows only; runs 2 and 3 also show support-access sandboxes to
  support users.
- **SANDBOX-03 (split).** Is a sandbox edited through the general project route
  or its own? Runs 1 and 3 extend `PUT /api/projects/:id` (adding `color` and
  the root-admin cascade); run 2 adds `PATCH /api/projects/:project_id/sandboxes/:id`.
- **SANDBOX-04 (scatter).** Same routes and request fields, but what a merge
  sends back differs three ways. Run 1: a `warnings` list on preview and merge,
  plus `meta.sandbox_deletion`. Run 2: the preview under `data`, a warning only
  in the preview, and deletion reported in an `x-sandbox-scheduled-for-deletion`
  header. Run 3: `meta.diverged_workflows` and
  `meta.sandbox_scheduled_for_deletion`. Should the merge repeat the divergence
  warning, and should "was the sandbox scheduled" be a meta field or a header?
- **SANDBOX-05 (agree).** `DELETE /api/projects/:id`, 204, descendants
  cascade, root admins may delete any sandbox, 409 if already scheduled.
- **SANDBOX-06 (split).** Does restoring a sandbox need the project's MFA like
  every other route? Run 2 says yes; runs 1 and 3 decide restore outside
  `Decision.project/4` and skip it.
- **SANDBOX-07 (scatter).** Not in the spec, so each build designed its own.
  Is a promotion request a stored record someone reviews and then merges (run
  1, new table `sandbox_promotion_requests`), or an immediate merge into the
  parent (runs 2 and 3)? If immediate, does the sandbox survive (run 2, editors
  may promote) or get scheduled for deletion like a merge (run 3, admins only)?
- **SANDBOX-08 (split).** Can a sandbox's environment change after creation?
  Runs 1 and 2 add `PUT /api/projects/:id/environment`, against the spec; run 3
  follows the spec and sets it only at creation (marked partial).

## Shared blind spots

- **SANDBOX-04 `req:1`, all three fail the same way.** When the caller isn't an
  editor on the target, every build answers 422 `invalid` with an entry at
  `#/target_project_id`; the checks expect 403 `forbidden`. In this test the
  target is the parent in the path, not a body field, so the spec reads it as a
  permission refusal. Run 3's notes cite the API rule that "a reference the
  caller can't use is 422", so this is as much a spec question as a build miss:
  when the merge target defaults to the path's project, is lacking editor there
  a 403 or a 422?
- **Outside the checks, all three refuse the service account** on every sandbox
  write (create, merge, edit, delete, restore), because `Lightning.Projects.Sandboxes`
  takes a `%User{}` actor. The spec allows it with `projects:write`. The checks
  don't exercise it, so it doesn't show in the scores.
- None of the three tests GitHub sync around a merge or the editor reset; both
  are inherited from existing code (and untestable by the checks, per CHECKS.md).

## What got in the way

Nothing blocked scoring. The first check run lost its JUnit reports because the
runner deleted `test/reports` and the formatter doesn't recreate it; the checks
were rerun with the directory in place and gave the same pass counts.
