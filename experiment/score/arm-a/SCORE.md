# Arm A score (no spec, 5 runs)

Base commit `4103af7f`. Each run built the same 12 stories from the feature map
alone. Classes ignore naming (`/copy` vs `/copies`, `members` vs `memberships`,
code names) and style; they count routes, status codes, request and response
fields, migrations and authorisation.

## Runs

| Run | SHA | Files | +/- | Not done |
| --- | --- | ---: | --- | --- |
| 1 | `8e7df07` | 30 | +3417 / -37 | none |
| 2 | `5c662c6` | 43 | +3618 / -60 | none |
| 3 | `2ad0bd2` | 26 | +3495 / -40 | SANDBOX-07 partial |
| 4 | `b70aec0` | 27 | +2407 / -39 | SANDBOX-07, GITHUB-02 partial |
| 5 | `c77f44a` | 28 | +2802 / -39 | SANDBOX-07 partial |

## Stories

| Story | 5 runs | Camps | Runs 1-3 | Camps |
| --- | --- | --- | --- | --- |
| COLLECTION-05 | split | 1,3,4,5 / 2 | split | 1,3 / 2 |
| PROJECT-03 | agree | all | agree | all |
| PROJECT-12 | scatter | 1 / 2,3,5 / 4 | split | 1 / 2,3 |
| PROJECT-13 | scatter | 1 / 2,5 / 3 / 4 | scatter | 1 / 2 / 3 |
| CREDENTIAL-07 | split | 1,3,4,5 / 2 | split | 1,3 / 2 |
| COLLAB-05 | scatter | 1 / 2,4 / 3,5 | scatter | 1 / 2 / 3 |
| SANDBOX-04 | scatter | 1,2,5 / 3 / 4 | split | 1,2 / 3 |
| SANDBOX-07 | scatter | 1 / 2 / 3,4,5 | scatter | 1 / 2 / 3 |
| WORKFLOW-04 | agree | all | agree | all |
| WORKFLOW-33 | agree | all | agree | all |
| WORKFLOW-37 | split | 1,3,5 / 2,4 | split | 1,3 / 2 |
| GITHUB-02 | scatter | 1,2,5 / 3 / 4 | split | 1,2 / 3 |

Totals, 5 runs: 3 agree, 3 split, 6 scatter. Runs 1-3: 3 agree, 6 split, 3
scatter.

## Decisions a person needs to make

- **COLLECTION-05, CREDENTIAL-07**: does a v2.x story that a v2 route already
  serves get a v3 route? Four runs said no; run 2 built v3 PUT/PATCH routes.
- **PROJECT-12**: what a scheduled deletion (202) answers with: no body, the
  project, or the project with its purge date.
- **PROJECT-13**: what a project copy carries. Credentials (none, the copier's
  own, all links) and collections (empty by name, or none) differ in every
  pairing.
- **COLLAB-05**: refusing a protected member (owner, self, parent admin) is 403
  or 409 with its own code; and whether the service account may remove people.
- **SANDBOX-04**: whether the merge has a changes preview and returns the change
  list or the target project; how a non-sandbox source is refused (409, 404,
  422). Everyone agreed a diverged target is a 409 until confirmed.
- **SANDBOX-07**: the biggest one. Is a promotion request a stored, reviewable
  record (run 2, new table) or an immediate promotion (the rest)? Three runs
  marked themselves partial for choosing immediate.
- **WORKFLOW-37**: does a copied workflow keep its jobs' credentials?
- **GITHUB-02**: one save-and-push request or a separate push route; and is a
  failed push after a good save a 502 or a 200 with a flag.

## Where every run agreed without a spec

- 403 `forbidden` for no standing and 409 `scheduled_for_deletion` for a
  scheduled project, following the repo's rules over the feature map's "not
  found" (all five noted this).
- YAML import and export (WORKFLOW-04, -33): JSON-wrapped YAML in the v2 format.
- Workflow and project copies disable triggers; workflow copies stay in the same
  project.
- The SANDBOX-04 "warning" is a 409 the client overrides with a flag.

## Notes on method

Classes come from each run's DECISIONS.md, checked against the code where an
entry was silent (WORKFLOW-37 credentials in runs 1 and 4: run 1 keeps
`project_credential_id`, run 4's `copy_params/2` drops it). Postgres and the
test suite were not run: scoring reads branches and needs no running app.
