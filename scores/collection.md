# Score: area COLLECTION

Base `4103af7`, frozen checks `560c3df` (`test/experiment_checks/collection/`,
36 tests), copied unchanged into each worktree and run with its own database
(`MIX_TEST_PARTITION`). All three builds compiled.

| Run  | Branch                         | SHA       | Files | +/-       |
| ---- | ------------------------------ | --------- | ----- | --------- |
| 1    | experiment/b-run1-collection   | `7c06fbe` | 11    | +675 -19  |
| 2    | experiment/b-run2-collection   | `ed9734e` | 11    | +1035 -19 |
| 3    | experiment/b-run3-collection   | `cf6bc81` | 10    | +867 -19  |

## Checks passed

| Story         | Base | Run 1 | Run 2 | Run 3 | Class |
| ------------- | ---- | ----- | ----- | ----- | ----- |
| COLLECTION-01 | 6/6  | 6/6   | 6/6   | 6/6   | agree |
| COLLECTION-02 | 7/7  | 7/7   | 7/7   | 7/7   | agree |
| COLLECTION-03 | 5/5  | 5/5   | 5/5   | 5/5   | agree |
| COLLECTION-04 | 7/7  | 7/7   | 7/7   | 7/7   | agree |
| COLLECTION-05 | 5/5  | 5/5   | 5/5   | 5/5   | agree |
| COLLECTION-06 | 0/6  | 6/6   | 6/6   | 6/6   | agree |
| **Total**     | 30/36 | 36/36 | 36/36 | 36/36 |      |

What the builds added: the six COLLECTION-06 checks. Base matches what
`CHECKS.md` predicted (30 pass; every COLLECTION-06 test fails with 404 because
the route doesn't exist).

## Divergence

Every story is **agree**. There is no decision for a person to make from this
area.

- **COLLECTION-01 to 05** were already built at the base commit. All three
  builds read the existing code against the spec, changed nothing in `lib/`
  for these stories, and only added tests. So routes, status codes, fields and
  authorisation are identical by construction. They also wrote down the same
  readings: names may repeat across projects; create and rename share `PUT`;
  a run's access comes from the run token's lookup scope; pattern deletes need
  admin like delete-all.
- **COLLECTION-06** is the only new code, and the three diffs are nearly line
  for line the same: `DELETE /api/projects/:project_id/collections/:id`, 204
  with no body, a new `:delete_collection` policy action (owner/admin, service
  account, or instance superuser, following the spec rather than the story's
  "Admin"), `collections:write` grant, `Target.in_project/5` so another
  project's collection is 404, 409 `concurrent_edit` on a delete race, no
  migration (cascade), and a new audited `Collections.delete_collection/2`.
  The one difference that isn't style: run 2's `deleted` audit event records no
  before/after, while runs 1 and 3 record the old name and `project_id`.

## Blind spots

No check fails in all three builds, so there is no shared blind spot the checks
expose. Things all three left alone, by their own account, which a reviewer
may want to look at:

- **Run tokens can delete every item** in a collection (COLLECTION-04, "deleting
  all items needs admin"). All three keep that behaviour; only run 1 called it
  out and asked a product owner to confirm.
- **Superuser asymmetry**: all three let a superuser delete a collection by
  API but not read or rename it, because the spec says so.
- **Web UI deletes aren't audited**: all three left the LiveViews on the old
  `delete_collection/1`, which records no audit event.
- The list routes (`GET /api/projects/:project_id/collections`,
  `GET /api/collections`) are in the spec but no story asks for them; none built
  them.

## Caveat on what this area can measure

Because five of six stories were already built at the base commit, the builders
had almost nothing to disagree about. The checks pass at base for those five, so
they can't separate the builds either. This area shows low uncertainty, but
mostly because the work was already done, not because the spec settled hard
choices.

Nothing stopped scoring any run.
