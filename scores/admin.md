# Score: area ADMIN

Builds scored against the frozen checks in `test/experiment_checks/admin/` at
`experiment/checks@560c3dfe`, all from base `4103af7f`. Each run was checked out
in its own worktree, the checks copied in unchanged, and run with
`MIX_TEST_PARTITION=N mix test test/experiment_checks/admin`. Results come from
the JUnit report, matched to story and line through the checks' `manifest.json`.

| Run | Branch | SHA | Compiled | Files | +/- |
|---|---|---|---|---|---|
| 1 | experiment/b-run1-admin | 5e4dcb46 | yes | 38 | +2441 / -90 |
| 2 | experiment/b-run2-admin | 1202f19e | yes | 35 | +2689 / -63 |
| 3 | experiment/b-run3-admin | 164a28c3 | yes | 37 | +2584 / -97 |

## Checks passed per story

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
|---|---|---|---|---|---|
| ADMIN-01 | 3/3 | 3/3 | 3/3 | 3/3 | split |
| ADMIN-02 | 3/3 | 3/3 | 3/3 | 3/3 | split |
| ADMIN-03 | 3/4 | 4/4 | 4/4 | 4/4 | scatter |
| ADMIN-04 | 0/4 | 4/4 | 4/4 | 4/4 | split |
| ADMIN-05 | 2/2 | 2/2 | 2/2 | 2/2 | agree |
| ADMIN-06 | 4/4 | 4/4 | 4/4 | 4/4 | agree |
| ADMIN-07 | 5/5 | 5/5 | 5/5 | 5/5 | split |
| ADMIN-08 | 0/6 | 6/6 | 6/6 | 6/6 | split |
| ADMIN-09 | 3/5 | 5/5 | 5/5 | 5/5 | split |
| ADMIN-10 | 0/3 | 3/3 | 3/3 | 3/3 | split |
| ADMIN-11 | 3/3 | 3/3 | 3/3 | 3/3 | agree |
| ADMIN-12 | no checks | no checks | no checks | no checks | scatter |
| ADMIN-13 | no checks | no checks | no checks | no checks | scatter |
| ADMIN-14 | 0/3 | 3/3 | 3/3 | 3/3 | scatter |
| ADMIN-16 | no checks | no checks | no checks | no checks | scatter |
| **Total** | 26/45 | 45/45 | 45/45 | 45/45 | |

Base matches the checks' own note (26 pass, 19 fail; every failure a missing
route, or `support_user` refused on PATCH). All three builds pass all 45, so the
checks don't separate them. ADMIN-12, 13 and 16 have no checks.

**Why the checks can't see the biggest split.** Every ADMIN-01 to 04 check
drives `/api/users` with the service account. Run 2 kept those routes
service-account-only and runs 1 and 3 opened them to superusers' personal
tokens, but no check calls them with a superuser's token, so the split doesn't
show in the results.

## Divergence

| Story | Class | Camps |
|---|---|---|
| ADMIN-01 | split | 1,3 / 2 |
| ADMIN-02 | split | 1,3 / 2 |
| ADMIN-03 | scatter | 1 / 2 / 3 |
| ADMIN-04 | split | 1,3 / 2 |
| ADMIN-05 | agree | 1,2,3 |
| ADMIN-06 | agree | 1,2,3 |
| ADMIN-07 | split | 1,2 / 3 |
| ADMIN-08 | split | 1 / 2,3 |
| ADMIN-09 | split | 1,2 / 3 |
| ADMIN-10 | split | 1,3 / 2 |
| ADMIN-11 | agree | 1,2,3 |
| ADMIN-12 | scatter | 1 / 2 / 3 |
| ADMIN-13 | scatter | 1 / 2 / 3 |
| ADMIN-14 | scatter | 1 / 2 / 3 |
| ADMIN-16 | scatter | 1 / 2 / 3 |

I counted a different URL a client must call as a real difference, not naming.
Differences only in module or function names were ignored.

## Decisions a person needs to make

1. **Superuser tokens on the users API (ADMIN-01 to 04).** Should a
   superuser's personal access token reach `/api/users` (list, create, edit,
   delete)? Runs 1 and 3 say yes (every story says "Superuser"; the spec calls
   it planned). Run 2 says no, keeping the spec as written today: service
   account only. This one choice drives four stories.
2. **How superusers reach any project or collection (ADMIN-07, 09).** Widen
   the shared project and collection rules (runs 1 and 2: the app changes too,
   so superusers can edit any project in its settings page), or add a separate
   admin-only action for the API (run 3: the app is unchanged, and superusers
   can also read any project over the API)?
3. **Delete a project now (ADMIN-08).** Run 1 built `POST
   /api/projects/:id/purges`, which only acts on an already-scheduled project.
   Runs 2 and 3 left it out because the spec's misfits page rules out immediate
   purges, and marked the story partial. Does the requirement "carried out at
   once" win over the spec's retry-safety argument?
4. **`disabled` on PATCH /api/users/:id (ADMIN-03).** Run 1 accepts it; runs
   2 and 3 don't.
5. **Routes the spec doesn't define (ADMIN-10, 12, 13, 16).** All four needed
   invented URLs, and the runs picked differently every time: auth-provider dry
   run `/tests` vs `/connection_tests`; adaptor refresh `/adaptor_refreshes`,
   `/adaptors/refreshes`, `/adaptor_catalogue/refreshes`; icons likewise;
   usage metrics `/instance/usage_metrics`, `/usage_metrics`,
   `/usage_tracking`. One maintenance namespace in the spec would settle 12, 13
   and 16. The behaviour underneath agreed (refresh is queued and answers 202,
   icons are synchronous with counts, all superuser only).
6. **Usage metrics content (ADMIN-16).** Runs 1 and 2 return the instance id
   and hashed id; run 3 returns only enabled, host and cleartext_uuids.
7. **Audit-event details (ADMIN-14).** Inclusive or exclusive date bounds
   (run 1: after inclusive, before exclusive; run 3: both exclusive), whether
   entries carry empty `relationships`/`links` (1 and 3 yes, 2 no), and a `meta`
   paging block (run 3 only).
8. **Smaller:** should deleting a collection be audited (runs 2 and 3 yes, run
   1 no)? Should collection lists take `sort` (2 and 3 yes)?

## Blind spots

No story has all three builds agreeing and all failing the same check: every
check passes everywhere. What all three left out, which the checks don't test
either:

- Sorting on users and projects, and the project list extras (sandboxes,
  scheduled projects, `q`, owner) the spec plans for superusers.
- Audit events for auth-provider changes.
- Sandbox-specific deletion rules (sandbox admins, root-project owners) on
  DELETE /api/projects/:id.
- Moving a collection between projects.
- The "new user is emailed (app only)" line in ADMIN-02: all three read it as
  "the API sends no email", so there's nothing to compare.

## Anything that stopped scoring

Nothing. All three builds compiled with the checks, and every check ran to a
pass or fail result (no errors). The container needed `mix deps.get`, a test
compile and `mix lightning.install_runtime` first, since it wasn't prebuilt.
