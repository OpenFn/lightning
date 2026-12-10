# Score: area WORKFLOW

Three builds from base `4103af7`, scored against the frozen checks at `560c3df` (163 tests in 29 files; WORKFLOW-04 and WORKFLOW-08 have no checks). Every run compiled with the checks. No test errored; every non-pass is a plain failure.

| | Base | Run 1 | Run 2 | Run 3 |
|---|---|---|---|---|
| Checks passed | 129/163 | **162/163** | 159/163 | **162/163** |
| SHA | 4103af7 | 9b2a8bf | 170e57f | 2747521 |
| Diff | | 22 files, +3166 -30 | 21 files, +3259 -33 | 23 files, +2963 -30 |

## Story × run (checks passed / total) and class

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
|---|---|---|---|---|---|
| WORKFLOW-01 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-02 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-03 | 4/5 | 5/5 | 5/5 | 5/5 | split |
| WORKFLOW-04 | no checks | no checks | no checks | no checks | split |
| WORKFLOW-05 | 6/6 | 6/6 | 6/6 | 6/6 | split |
| WORKFLOW-07 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-08 | no checks | no checks | no checks | no checks | split |
| WORKFLOW-10 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-11 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-12 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-13 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-14 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-15 | 7/7 | 7/7 | 7/7 | 7/7 | agree |
| WORKFLOW-16 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-17 | 8/8 | 8/8 | 8/8 | 8/8 | split |
| WORKFLOW-18 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-19 | 0/8 | 7/8 | 6/8 | 7/8 | scatter |
| WORKFLOW-20 | 0/7 | 7/7 | 5/7 | 7/7 | scatter |
| WORKFLOW-21 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-22 | 6/6 | 6/6 | 6/6 | 6/6 | agree |
| WORKFLOW-23 | 6/6 | 6/6 | 6/6 | 6/6 | agree |
| WORKFLOW-28 | 6/6 | 6/6 | 6/6 | 6/6 | agree |
| WORKFLOW-29 | 6/6 | 6/6 | 6/6 | 6/6 | agree |
| WORKFLOW-30 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-31 | 5/5 | 5/5 | 5/5 | 5/5 | agree |
| WORKFLOW-32 | 0/6 | 6/6 | 6/6 | 6/6 | split |
| WORKFLOW-33 | 5/5 | 5/5 | 5/5 | 5/5 | split |
| WORKFLOW-34 | 0/6 | 6/6 | 6/6 | 6/6 | split |
| WORKFLOW-35 | 0/6 | 6/6 | 6/6 | 6/6 | agree |
| WORKFLOW-36 | 5/5 | 5/5 | 5/5 | 5/5 | split |
| WORKFLOW-37 | 5/5 | 5/5 | 5/5 | 5/5 | split |

Tally: 18 agree, 11 split, 2 scatter.

What the builds added over base: WORKFLOW-19/20 (webhook auth methods), 32 (versions), 34 (publish as template), 35 (delete) and the WORKFLOW-03 story line went from failing to passing in all three.

## Failures

- **Shared blind spot, WORKFLOW-19 story (all three fail).** After attaching an auth method to a trigger through the workflow PATCH, the check expects the response's trigger to show `webhook_auth_method_ids`. Runs 1 and 2 accept the field but don't echo it back; run 3 attaches through its own route instead. None of them treated "show which methods a trigger uses" as part of the workflow's trigger shape.
- **Run 2 only:** WORKFLOW-19 req:1 and WORKFLOW-20 story/req:1 fail because run 2 returns auth methods as a flat object (no `data.attributes`) and refuses some edits with 422 `not_allowed` that the checks expect to succeed.

## Decisions a person needs to make

- **WORKFLOW-03 (split):** When no name is sent and the template's name is taken, should create-from-template fail 422 `taken` (runs 1, 2) or pick a unique name (run 3)?
- **WORKFLOW-04 (split):** YAML import field: `code` with error code `invalid` (run 1), or `yaml` with code `format` (runs 2, 3)?
- **WORKFLOW-05 / WORKFLOW-36 (split):** Should the v2 workflow PATCH/PUT refuse edits on main? Run 2 returns 403 for live workflows (existing `editable_state?` rule); runs 1 and 3 leave main editable. None makes all of main read-only as the story literally says, since that would block the other editor stories on main.
- **WORKFLOW-08 (split):** Serve adaptor docs at all? Only run 1 built a route (`GET .../jobs/:job_id/adaptor_docs`, links only); runs 2 and 3 did not attempt it.
- **WORKFLOW-17 (split):** Should the API show the webhook URL? Run 3 adds `webhook_url` on v3 triggers; runs 1 and 2 leave clients to build it.
- **WORKFLOW-19 (scatter):** How is an auth method attached to a trigger: `triggers[].webhook_auth_method_ids` on the workflow PATCH (runs 1, 2) or `PUT .../triggers/:id/webhook_auth_methods` (run 3)? Resource shape with `attributes` and `triggers[{id, workflow_id}]` (runs 1, 3) or flat with `trigger_ids` (run 2)? For sandboxes, the root project (run 1) or the direct parent (runs 2, 3)?
- **WORKFLOW-20 (scatter):** On edit, can the password change (runs 1, 3 yes; run 2 refuses 422 `not_allowed`)? Are `auth_type`/`username` changes silently ignored (run 1) or refused 422 (runs 2, 3)?
- **WORKFLOW-32 (split):** Build `GET /api/workflows/:id/versions` alongside snapshots (runs 1, 2) or leave it out (run 3)?
- **WORKFLOW-33 (split):** YAML export as a raw `text/yaml` body (runs 1, 3) or JSON `{"yaml": ...}` (run 2)?
- **WORKFLOW-34 (split):** Template publish response envelope `data` (runs 1, 2) or `template` (run 3)?
- **WORKFLOW-37 (split, minor):** Copy's default name "<name> (copy)" (runs 1, 3) or the name made unique, "<name> 1" (run 2)?

## Notes

- The checks don't see most of the splits: 05, 17, 33, 36 and 37 pass 100% in every run despite the builds disagreeing, so check scores alone understate the divergence.
- WORKFLOW-02: all three refuse a name-only workflow with 422 `missing_trigger_edge` (unchanged `GraphRules`); run 3's DECISIONS.md says the opposite, but its code agrees with the others.
- Divergence was classed from each build's DECISIONS.md and diff; no build's code was changed. Nothing stopped any run from being scored.
