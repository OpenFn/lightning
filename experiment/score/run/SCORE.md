# Score: area RUN

Frozen checks: `test/experiment_checks/run/` at `560c3df` (44 tests).
Base commit: `4103af7`. All three builds compiled with the checks; every test
was scored pass or fail (none errored at compile or setup).

| Run | Branch                   | SHA       | Files | +/-         | Checks passed |
| --- | ------------------------ | --------- | ----- | ----------- | ------------- |
| 1   | `experiment/b-run1-run`  | `2e89631` | 19    | +2140 / -24 | 42 / 44       |
| 2   | `experiment/b-run2-run`  | `9a7e57f` | 18    | +2153 / -25 | 12 / 44       |
| 3   | `experiment/b-run3-run`  | `636053e` | 22    | +2105 / -32 | 43 / 44       |
| base| `4103af7`                |           |       |             | 12 / 44       |

## Checks by story

| Story  | Base | Run 1 | Run 2 | Run 3 | Class   |
| ------ | ---- | ----- | ----- | ----- | ------- |
| RUN-01 | 0/6  | 6/6   | 0/6   | 6/6   | split   |
| RUN-02 | 0/7  | 7/7   | 0/7   | 7/7   | split   |
| RUN-03 | 6/7  | 6/7   | 6/7   | 6/7   | agree   |
| RUN-06 | 3/6  | 6/6   | 3/6   | 6/6   | split   |
| RUN-07 | 1/5  | 5/5   | 1/5   | 5/5   | split   |
| RUN-08 | 1/8  | 7/8   | 1/8   | 8/8   | scatter |
| RUN-09 | 1/5  | 5/5   | 1/5   | 5/5   | split   |

**Reading run 2's score.** Run 2 fails exactly the same 32 checks as the base
commit, every one a 404 from the `/api` catch-all. It built all seven stories,
but under `/api/v3` with JSON:API request bodies, and the checks use the spec's
`/api` paths (CHECKS.md, reading 1). Its 12 passes are only the checks that pass
at base. So its score measures the version decision, not whether the behaviour
works; its DECISIONS.md reports 41 of its own tests passing.

## Decisions a person needs to make

1. **`/api` or `/api/v3` for new run routes?** (RUN-01, 02, 06, 07, 08, 09.)
   The spec writes `/api/...`; the repo's rules say new request/response shapes
   go under `/api/v3`. Runs 1 and 3 say `/api` (spec paths, flat bodies, v2
   shapes, "new endpoints are allowed in v2"); run 2 says `/api/v3` (JSON:API
   documents, error pointers at `#/data/attributes/...`). This one decision
   accounts for nearly all the divergence in the area.
2. **Retry in a zero-persistence project** (RUN-08). Should a retry in an
   `erase_all` project be refused on the project's policy even before the
   step's input has been wiped? Runs 2 and 3 say yes; run 1 checks only
   `wiped_at`, so it lets the retry through (201) and fails that check.
3. **Service account reading steps and dataclips** (RUN-06). The service
   account can already read runs and log lines. Runs 1 and 3 refuse it on the
   new steps/dataclip reads (the spec lists personal access tokens only); run 2
   lets it read. Not covered by a check.

Where all three agree (worth noting as settled): the "unsaved changes are saved
first" line is met by the client saving via `PATCH` workflow before running;
"run from a chosen step" means a workflow job via `job_id` on the manual-run
route; "updates live" is polling, no streaming; only `available` runs can be
cancelled, and claimed ones get 422 `not_allowed`; scheduled-for-deletion is 409
and strangers get 403, following the spec over the story map.

## Shared blind spot

**RUN-03 `cross:project.scheduled_for_deletion`.** All three builds (and base)
accept a webhook for a project scheduled for deletion: 200 with a work order,
where the check expects 404 `not_found` and no work order. No build touched
webhook code; each judged the existing `/i/` routes already met the story. The
spec's webhooks page is silent on deleted projects, so this is as much a spec
gap as a build miss.

## Method notes

- Each build ran in its own worktree with the checks copied in unchanged, and
  its own test database (`MIX_TEST_PARTITION`). Base ran the same way at
  `4103af7` and matched CHECKS.md (12 pass, 32 fail), which confirms the setup.
- The JUnit formatter wrote no report file in this environment, so results come
  from ExUnit's CLI output: each failure is listed by name, and every other
  manifest test passed. Totals were cross-checked against the "44 tests, N
  failures" line.
- Results are `pass` or `fail`. The run-2 failures raised from
  `json_response/2` (a 404 where 201 was expected) are recorded as `fail`, since
  they are status mismatches, not crashes.
- Nothing stopped a run from being scored.
