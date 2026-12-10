# Score: area GITHUB

The checks are frozen at `560c3dfe` (`test/experiment_checks/github/`, 42
tests). The base and all three builds start from `4103af7f`. All three builds
compiled with the checks added, and nothing stopped any run from being scored.

| Run  | Build SHA  | Files | +/-        | Checks passed |
| ---- | ---------- | ----- | ---------- | ------------- |
| base | `4103af7f` |       |            | 4/42          |
| 1    | `86905712` | 16    | +1868/-18  | 4/42          |
| 2    | `65396464` | 20    | +2149/-15  | 4/42          |
| 3    | `d22b908b` | 21    | +1883/-16  | 4/42          |

## Checks passed by story

| Story     | Base | Run 1 | Run 2 | Run 3 | Class   |
| --------- | ---- | ----- | ----- | ----- | ------- |
| GITHUB-01 | 0/10 | 0/10  | 0/10  | 0/10  | scatter |
| GITHUB-02 | 0/5  | 0/5   | 0/5   | 0/5   | agree   |
| GITHUB-03 | 0/5  | 0/5   | 0/5   | 0/5   | split   |
| GITHUB-04 | 4/4  | 4/4   | 4/4   | 4/4   | agree   |
| GITHUB-05 | 0/6  | 0/6   | 0/6   | 0/6   | scatter |
| GITHUB-06 | 0/6  | 0/6   | 0/6   | 0/6   | split   |
| GITHUB-07 | 0/6  | 0/6   | 0/6   | 0/6   | agree   |

The builds added nothing the checks can see. The 4 that pass are GITHUB-04, on
the existing `POST /api/provision`, and they pass at the base commit too. In
every run, all 38 failures are a 404.

## The shared blind spot (this explains every failure)

The spec writes the routes as `/api/projects/:project_id/repo_connection[/syncs]`.
Each builder read the repo's rule ("`/api` is v2 and frozen, a new shape goes
under `/api/v3`") and built them under `/api/v3/...` only. All three also read
the connect body as a JSON:API resource document (`{"data": {...}}`). The checks
follow the spec literally: unversioned paths and flat attributes. So the checks
can't reach any of the work in GITHUB-01, 02, 03, 05, 06 or 07. None of the three
added `github_sync` / `github_connect_url` to `GET /api/instance` either, which
GITHUB-05's feature-off check reads.

**Decision needed:** should the GitHub routes live where the spec writes them
(`/api/projects/...`) or under `/api/v3/projects/...`? All three builds chose
`/api/v3`, and the checks expect `/api`. Settle this between the spec and the
repo's versioning rule first. Until then, these check results say nothing about
how good the builds are.

## Where the builds disagree

- **GITHUB-01 (scatter).**
  - What does connecting answer when the admin has no GitHub account linked?
    Run 1 says 422 `no_access` on `github_installation_id`; runs 2 and 3 say
    403 `forbidden`.
  - Should the API check that the caller can reach the installation? Run 1 says
    yes; runs 2 and 3 say no.
  - Is an export name clash 409 `export_conflict` (runs 1 and 2) or a bare 422
    (run 3)?
  - Also: run 1 uses the type `repo-connections` where runs 2 and 3 use
    `repo_connections`, and run 3 checks feature-off after permission where
    runs 1 and 2 check it before.
- **GITHUB-03 (split, 1 against 2+3).**
  - Is the sync body a v3 resource document (run 1) or a flat
    `{"commit_message"}` as the spec shows (runs 2 and 3)?
  - Can the service account start a sync? Run 1 says yes; runs 2 and 3 say no.
- **GITHUB-05 (scatter).**
  - Should `problems` list every missing piece (runs 1 and 3) or only the first
    (run 2)?
  - Can the service account read the connection? Run 1 says yes; runs 2 and 3
    say no.
  - The spec has no last-sync fields, so their names need choosing: run 1 uses
    `last_synced_to_github_at` / `last_deployed_from_github_at`, runs 2 and 3
    use `last_synced_at` / `last_deployed_at`. All three store the times in
    Lightning; none asks GitHub for its Action runs.
- **GITHUB-06 (split, 1+3 against 2).** Must a reconnect PUT restate `repo`,
  `branch` and `github_installation_id` (run 2), or may it leave them out and
  keep the stored ones (runs 1 and 3)? All three refuse a *changed* repo or
  branch with 422 `not_allowed`, so moving a connection means disconnecting and
  connecting again.

## Where all three agree

- **GITHUB-02.** No combined route: save with the existing workflow PATCH, then
  `POST .../syncs`.
- **GITHUB-04.** The existing provisioning route, plus recording the
  last-deployed time.
- **GITHUB-07.** DELETE answers 204 even when GitHub fails, keeps the
  project's files on the branch (`delete_files: false`), and answers a raced
  delete with 409 `concurrent_edit`.
- **Feature off.** All three answer 501 `not_implemented`.
- **Shared choices across the area:**
  - 403 for non-members and for unmet MFA, and 409 for a project scheduled for
    deletion.
  - The sync token gets 403 `insufficient_scope`.
  - "Last synced" means the time Lightning dispatched the sync, not the time
    the sync finished.
