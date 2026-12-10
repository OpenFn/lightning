# PROJECT area: score

Three independent builds of area PROJECT, all from base `4103af7`, scored against the frozen checks in `test/experiment_checks/project/` at `560c3df` (67 tests; 27 pass at base). Every build compiled with the checks and ran cleanly. Raw per-test results are in `score.json`.

| Run | Branch | SHA | Files | +/- |
| --- | --- | --- | --- | --- |
| 1 | experiment/b-run1-project | f83f434 | 16 | +1787 / -19 |
| 2 | experiment/b-run2-project | 86efe15 | 11 | +1605 / -21 |
| 3 | experiment/b-run3-project | 36f5d95 | 29 | +2065 / -28 |

None of the three added a migration: every setting the stories need already has a column.

## Checks passed, story by run

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
| --- | --- | --- | --- | --- | --- |
| PROJECT-01 | 2/3 | 2/3 | 2/3 | 2/3 | agree |
| PROJECT-02 | 2/2 | 2/2 | 2/2 | 2/2 | agree |
| PROJECT-03 | 5/6 | 5/6 | 5/6 | 5/6 | agree |
| PROJECT-04 | 0/7 | 7/7 | 7/7 | 7/7 | agree |
| PROJECT-05 | 0/6 | 6/6 | 6/6 | 6/6 | scatter |
| PROJECT-06 | 4/5 | 4/5 | 5/5 | 5/5 | split |
| PROJECT-07 | 0/6 | 6/6 | 6/6 | 6/6 | split |
| PROJECT-08 | 0/5 | 5/5 | 5/5 | 5/5 | scatter |
| PROJECT-09 | 0/5 | 5/5 | 5/5 | 5/5 | scatter |
| PROJECT-10 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| PROJECT-11 | 9/9 | 9/9 | 9/9 | 9/9 | split |
| PROJECT-12 | 0/8 | 8/8 | 8/8 | 8/8 | scatter |
| PROJECT-13 | no checks | no checks | no checks | no checks | split |
| **Total** | 27/67 | 64/67 | 65/67 | 65/67 | |

The builds take the area from 27 to 64 or 65 of 67. The failures:

- **PROJECT-01 req:1** fails in all three (see blind spots).
- **PROJECT-03 sandbox scenario** fails in all three (see blind spots).
- **PROJECT-06 story** fails in run 1 only: it put concurrency on its own `PUT /api/projects/:id/concurrency`, so `concurrency` on `PUT /api/projects/:id` gets 422 `unknown_key`.

## How much the builds disagree

Agree: PROJECT-01, 02, 03, 04, 10. Split: PROJECT-06, 07, 11, 13. Scatter: PROJECT-05, 08, 09, 12.

The agreement is strongest where the spec names a route and a body. All three built the same five new routes with the same paths (`mfa_requirement`, `support_access`, `data_retention`, `members/:user_id/notifications`, `DELETE /api/projects/:id`), the same cross-cutting answers (403 for role.none and mfa_missing, 409 for scheduled_for_deletion, 403 `insufficient_scope` before lookup) and the same request fields. The disagreements sit in what the spec leaves open: what comes back in the response, how much a refusal reveals, and the edges around sandboxes.

## Decisions a person needs to make

1. **PROJECT-05/06/07: should the project resource carry the new settings?** (`allow_support_access`, `concurrency`, retention periods, `parent_id`). Run 3 adds them to every project response, v2 and v3. Run 1 returns them only from the new settings routes. Run 2 returns none of them, because the v2 view is pinned by exact-match tests. Today a run 2 client can set support access but can't read it back.
2. **PROJECT-06: is concurrency set on `PUT /api/projects/:id` or its own route?** Runs 2 and 3 follow the spec's planned scope (optional key on the project PUT; absent keeps the value, `null` clears). Run 1 made `PUT /api/projects/:id/concurrency` so it didn't have to decide what an absent key means on a replace. The checks side with runs 2 and 3.
3. **PROJECT-07: do allowed retention periods come from the plan?** Runs 1 and 3 ask `ProjectLimiter.get_data_retention_periods/1`; run 2 checks only the fixed list.
4. **PROJECT-08/09: how much does the notifications route reveal when the `user_id` isn't yours?** Run 1: 403 for everything, malformed ids included. Run 2: 400 for a malformed id, 403 otherwise. Run 3: 400 malformed, 404 if the user isn't a member, 403 if they are.
5. **PROJECT-11: should an API deploy reset open editors?** The story says yes. Runs 1 and 3 turned on `reconcile_collaboration: true`; run 2 assumed it already happened (it only did on sandbox merge). This is closer to a miss in run 2 than a design choice, and the checks can't see it.
6. **PROJECT-12: is deleting a sandbox immediate or scheduled, and who may do it?** Run 1: scheduled, sandbox owner only. Run 2: scheduled, sandbox owners/admins and root owners/admins. Run 3: immediate (the story's word), same wider rule. Run 3 alone also records an audit event for scheduling a root deletion. The checks accept either timing.
7. **PROJECT-13: copy request shape.** All three chose `POST /api/projects/:id/copies`, owner-only, people-only, workflows with triggers off, no credentials, collections, channels or history. Runs 2 and 3 require `name` and accept a client-chosen `id`; run 1 defaults the name to `<name>-copy` and assigns the id. What a copy carries was decided the same way three times without a spec, so a person should confirm it.

## Shared blind spots

- **PROJECT-01 req:1 (all three fail).** The spec's planned scope says any user can create a project through `PUT /api/projects/:id` with their own token and becomes owner. All three left the v2 PUT superuser-only and pointed at the existing `POST /api/v3/projects`, because turning a 403 into a 201 on a released route looked like a breaking change under the repo's API rules. That's a real tension between the spec and `.claude/rules/api.md`; the fix is a ruling on where "any user creates" lives, not a build change.
- **PROJECT-03 sandbox scenario (all three fail).** The check merges through `POST /api/projects/:project_id/sandboxes/:id/merges`, which doesn't exist (404). That route belongs to the sandbox area, so no PROJECT builder was going to build it. All three argued the behaviour holds because a merge copies workflows, not name/description; run 3 tested that through the context.
- **Untestable lines nobody touched:** PROJECT-07 req:2 (erasure job) and PROJECT-12 req:3 (purge) rely on existing Oban jobs in all three. PROJECT-11's omitted-workflow 500 (`on_replace: :raise`) is noted by run 1 and fixed by none.

## Anything that stopped scoring

Nothing. All three runs compiled with the checks and every test produced a result. One note on method: the first pass ran without a `test/reports` directory, so JUnit couldn't write; the suite was re-run with the directory present and the counts were identical.
