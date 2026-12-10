# Frozen checks: area SANDBOX

ExUnit checks for the SANDBOX stories, written against the API spec
(OpenFn/lightning-api-spec at `cd7628a24bd63ed418c1f43dadab5197cdb7548f`) and
the base commit `4103af7fadf64609f262cfd40ed23d3576b35f47`. They drive the API
over HTTP only, and set up data with factories and Repo inserts of schemas that
exist at the base commit. Shared helpers are in `support.exs`, which each file
loads with `Code.require_file/2`. (`mix test` prints a harmless warning that
`support.exs` matches no test load filter.)

Run: `mix test test/experiment_checks/sandbox`. At the base commit: 44 tests, 5
pass (all of SANDBOX-03, because `PUT /api/projects/:id` already exists), 39
fail. Every failure at base is the route answering 404 `not_found` because it
isn't built yet; setup ran cleanly in all of them.

## Tests

| Story      | Line                                   | Test                                                                                                                                 | File                  | Passes at base |
| ---------- | -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | --------------------- | -------------- |
| SANDBOX-01 | `story`                                | SANDBOX-01 story an editor creates a sandbox from a project                                                                          | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `req:1`                                | SANDBOX-01 req:1 copies workflows, channels, named dataclips, credential links, collaborators and settings; collections arrive empty | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `req:2`                                | SANDBOX-01 req:2 triggers arrive switched off                                                                                        | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `scen:project.sandbox`                 | SANDBOX-01 scen:project.sandbox refused beyond the instance's nesting depth                                                          | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `cross:role.none`                      | SANDBOX-01 cross:role.none a non-collaborator is refused as if the project were not there                                            | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `cross:auth.mfa_missing`               | SANDBOX-01 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused                                         | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `cross:project.scheduled_for_deletion` | SANDBOX-01 cross:project.scheduled_for_deletion a parent being deleted can't get a sandbox                                           | `sandbox_01_test.exs` | no             |
| SANDBOX-01 | `cross:auth.missing_grant`             | SANDBOX-01 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_01_test.exs` | no             |
| SANDBOX-02 | `story`                                | SANDBOX-02 story a viewer lists a project's sandboxes                                                                                | `sandbox_02_test.exs` | no             |
| SANDBOX-02 | `req:1`                                | SANDBOX-02 req:1 lists only sandboxes the actor collaborates on                                                                      | `sandbox_02_test.exs` | no             |
| SANDBOX-02 | `cross:role.none`                      | SANDBOX-02 cross:role.none a non-collaborator is refused as if the project were not there                                            | `sandbox_02_test.exs` | no             |
| SANDBOX-02 | `cross:auth.mfa_missing`               | SANDBOX-02 cross:auth.mfa_missing a viewer without MFA on a project requiring it is refused                                          | `sandbox_02_test.exs` | no             |
| SANDBOX-02 | `cross:project.scheduled_for_deletion` | SANDBOX-02 cross:project.scheduled_for_deletion a project being deleted is refused                                                   | `sandbox_02_test.exs` | no             |
| SANDBOX-02 | `cross:auth.missing_grant`             | SANDBOX-02 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_02_test.exs` | no             |
| SANDBOX-03 | `story`                                | SANDBOX-03 story an admin edits a sandbox's details                                                                                  | `sandbox_03_test.exs` | yes            |
| SANDBOX-03 | `cross:role.none`                      | SANDBOX-03 cross:role.none a non-collaborator is refused as if the sandbox were not there                                            | `sandbox_03_test.exs` | yes            |
| SANDBOX-03 | `cross:auth.mfa_missing`               | SANDBOX-03 cross:auth.mfa_missing an admin without MFA on a sandbox requiring it is refused                                          | `sandbox_03_test.exs` | yes            |
| SANDBOX-03 | `cross:project.scheduled_for_deletion` | SANDBOX-03 cross:project.scheduled_for_deletion a sandbox being deleted is refused                                                   | `sandbox_03_test.exs` | yes            |
| SANDBOX-03 | `cross:auth.missing_grant`             | SANDBOX-03 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_03_test.exs` | yes            |
| SANDBOX-04 | `story`                                | SANDBOX-04 story an admin merges a sandbox into its parent                                                                           | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `req:1`                                | SANDBOX-04 req:1 needs editor on the target                                                                                          | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `req:2`                                | SANDBOX-04 req:2 chooses which workflows and credentials to bring across                                                             | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `req:3`                                | SANDBOX-04 req:3 warns when the target changed since the sandbox was made                                                            | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `req:4`                                | SANDBOX-04 req:4 the sandbox is scheduled for deletion afterwards                                                                    | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `cross:role.none`                      | SANDBOX-04 cross:role.none a non-collaborator is refused as if the project were not there                                            | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `cross:auth.mfa_missing`               | SANDBOX-04 cross:auth.mfa_missing an admin without MFA on projects requiring it is refused                                           | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `cross:project.scheduled_for_deletion` | SANDBOX-04 cross:project.scheduled_for_deletion a target being deleted is refused                                                    | `sandbox_04_test.exs` | no             |
| SANDBOX-04 | `cross:auth.missing_grant`             | SANDBOX-04 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_04_test.exs` | no             |
| SANDBOX-05 | `story`                                | SANDBOX-05 story an admin deletes a sandbox                                                                                          | `sandbox_05_test.exs` | no             |
| SANDBOX-05 | `req:1`                                | SANDBOX-05 req:1 its own sandboxes go too                                                                                            | `sandbox_05_test.exs` | no             |
| SANDBOX-05 | `req:2`                                | SANDBOX-05 req:2 root project admins can delete any sandbox in the workspace                                                         | `sandbox_05_test.exs` | no             |
| SANDBOX-05 | `cross:role.none`                      | SANDBOX-05 cross:role.none a non-collaborator is refused as if the sandbox were not there                                            | `sandbox_05_test.exs` | no             |
| SANDBOX-05 | `cross:auth.mfa_missing`               | SANDBOX-05 cross:auth.mfa_missing an admin without MFA on a sandbox requiring it is refused                                          | `sandbox_05_test.exs` | no             |
| SANDBOX-05 | `cross:project.scheduled_for_deletion` | SANDBOX-05 cross:project.scheduled_for_deletion deleting a sandbox already being deleted is refused                                  | `sandbox_05_test.exs` | no             |
| SANDBOX-05 | `cross:auth.missing_grant`             | SANDBOX-05 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_05_test.exs` | no             |
| SANDBOX-06 | `story`                                | SANDBOX-06 story an admin restores a sandbox scheduled for deletion                                                                  | `sandbox_06_test.exs` | no             |
| SANDBOX-06 | `cross:role.none`                      | SANDBOX-06 cross:role.none a non-collaborator is refused as if the sandbox were not there                                            | `sandbox_06_test.exs` | no             |
| SANDBOX-06 | `cross:auth.mfa_missing`               | SANDBOX-06 cross:auth.mfa_missing an admin without MFA on a sandbox requiring it is refused                                          | `sandbox_06_test.exs` | no             |
| SANDBOX-06 | `cross:auth.missing_grant`             | SANDBOX-06 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_06_test.exs` | no             |
| SANDBOX-08 | `story`                                | SANDBOX-08 story an editor chooses the environment a sandbox's runs use                                                              | `sandbox_08_test.exs` | no             |
| SANDBOX-08 | `cross:role.none`                      | SANDBOX-08 cross:role.none a non-collaborator is refused as if the project were not there                                            | `sandbox_08_test.exs` | no             |
| SANDBOX-08 | `cross:auth.mfa_missing`               | SANDBOX-08 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused                                         | `sandbox_08_test.exs` | no             |
| SANDBOX-08 | `cross:project.scheduled_for_deletion` | SANDBOX-08 cross:project.scheduled_for_deletion a parent being deleted is refused                                                    | `sandbox_08_test.exs` | no             |
| SANDBOX-08 | `cross:auth.missing_grant`             | SANDBOX-08 cross:auth.missing_grant a token without projects:write is refused                                                        | `sandbox_08_test.exs` | no             |

## Untestable lines

| Story      | Line                                                                                                            | Why                                                                                                                                                                                                                                                                                    |
| ---------- | --------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| SANDBOX-04 | `req:5` A GitHub-connected target is synced to the repo before and after the merge                              | Seeing the sync needs a real or stubbed GitHub. Which GitHub calls a build makes, and through which HTTP client or mock, isn't something the spec fixes, so a black-box check can't stub it without guessing the implementation. The spec gives no route that reports a sync happened. |
| SANDBOX-04 | `req:6` Workflows open in the editor are reset to the merged version, dropping unsaved changes                  | The editor is a live Phoenix Channel / Yjs session, not an HTTP route. The spec (notes/misfits.md, "Live connections") keeps live connections out of the API.                                                                                                                          |
| SANDBOX-04 | `req:2`, the collections part                                                                                   | The spec's merge body has `workflow_ids` and (planned) `credential_ids`, but no field to choose collections, and says a merge "creates any collections the target is missing by name". The test for `req:2` covers workflows and credentials only.                                     |
| SANDBOX-06 | `cross:project.scheduled_for_deletion`                                                                          | Doesn't apply: restoring is done _to_ a project scheduled for deletion, and the spec says this is "the one route that doesn't answer 409 `scheduled_for_deletion`".                                                                                                                    |
| SANDBOX-07 | `story` Editor can create a promotion request from a sandbox                                                    | No route in the spec. Nothing under projects.md or the endpoint list names promotion requests.                                                                                                                                                                                         |
| SANDBOX-07 | `req:1` Lists what the sandbox changes against its parent                                                       | No promotion-request route. (The merge preview does something similar, but it belongs to SANDBOX-04 and writes nothing.)                                                                                                                                                               |
| SANDBOX-07 | `req:2` Merges the changes into the parent as a new version, including what the sandbox removed                 | No promotion-request route.                                                                                                                                                                                                                                                            |
| SANDBOX-07 | `cross:role.none`, `cross:auth.mfa_missing`, `cross:project.scheduled_for_deletion`, `cross:auth.missing_grant` | No route to apply them to.                                                                                                                                                                                                                                                             |

No `sandbox_07_test.exs` exists, since SANDBOX-07 has no testable line.

## Ambiguous readings chosen

- **Cross-cutting "the project is not found" (`role.none`,
  `project.scheduled_for_deletion`).** The feature map says the project "is not
  found". The API spec's version of that is: a non-member hears 403 `forbidden`
  whether or not the project exists (errors.md, "Who hears 404"), and a member
  hears 409 `scheduled_for_deletion` for a project being deleted (errors.md,
  order of checks step 4; projects.md, "Delete a project": "every route on the
  project answers 409"). The checks follow the API spec.
- **`auth.mfa_missing`.** "Sent to set up MFA" becomes 403 `forbidden` over the
  API (errors.md: `forbidden` is "also sent when the project requires MFA you
  haven't set up"). For sandbox-addressed routes (SANDBOX-03, 05, 06) the checks
  set `requires_mfa` on the sandbox itself; for parent-addressed routes (01,
  02, 08) on the parent; for the merge (04) on both.
- **`auth.missing_grant`.** A service account token with `users:read` and no
  `projects:write`, expecting 403 `insufficient_scope` with `scope` =
  `projects:write` and the matching `WWW-Authenticate` header
  (authentication.md, "Scopes"; every sandbox route names `projects:write`).
- **SANDBOX-01 `req:1`, "named dataclips".** The spec copies only the dataclips
  in `dataclip_ids`; notes/api-gaps.md says the design wants every saved
  dataclip. The check sends the named dataclip's id in `dataclip_ids` and
  asserts it arrives, which both readings satisfy.
- **SANDBOX-01 `req:1`, "collaborators".** Per projects.md: the caller becomes
  owner, the parent's owner becomes admin, everyone else keeps their role. The
  check asserts exactly that map.
- **SANDBOX-01 `req:1`, "project settings".** The check asserts the three
  retention settings (`retention_policy`, `history_retention_period`,
  `dataclip_retention_period`). Other settings are not asserted.
- **SANDBOX-01 `scen:project.sandbox`.** "The instance's nesting depth" is read
  from `Lightning.Config.max_sandbox_nesting_depth/0` (exists at base, default
  5), with the root at depth 0. The parent at that depth is refused with 422
  `invalid` (no entry asserted: api-gaps.md notes the 422 has no code or
  pointer); one level up is still allowed.
- **SANDBOX-03 route.** notes/register.md maps editing a sandbox to
  `PUT /api/projects/:id`. Admin of the sandbox, editing `name` and
  `description`. Colour and env changes are planned scope and not checked.
- **SANDBOX-04 path project.** `:project_id` in the merge routes is the
  sandbox's parent (api-gaps.md suggests this meanwhile). The target defaults to
  the parent; no test passes `target_project_id`.
- **SANDBOX-04 `req:2`.** `credential_ids` is planned additional scope on the
  merge; the check uses credential ids (not project-credential ids), as the
  spec's field and the preview's `credential_id` name them.
- **SANDBOX-04 `req:3`, "warns".** The warning is the preview's `diverged: true`
  (projects.md, "Preview a sandbox merge"). To make the target change "since the
  sandbox was made", the check creates the sandbox through
  `PUT /api/projects/:project_id/sandboxes/:id` and then changes the parent's
  workflow through the Public `PATCH /api/projects/:project_id/workflows/:id`.
  So this check also depends on the SANDBOX-01 route working.
- **SANDBOX-04 `cross:project.scheduled_for_deletion`.** The project in the
  path, the parent (target), is the one scheduled.
- **SANDBOX-05 `req:1`, "its own sandboxes go too".** The spec doesn't say
  whether descendants are scheduled at once or removed later with the sandbox.
  The check passes if each descendant is either scheduled for deletion or
  already gone right after the call, and checks a sibling is untouched.
- **SANDBOX-05 `req:2`.** "Root project admins" is an admin of the root who is
  not a member of the sandbox, deleting a grandchild sandbox.
- **SANDBOX-05 `cross:project.scheduled_for_deletion`.** Deleting a sandbox that
  is already scheduled answers 409 (projects.md).
- **SANDBOX-06.** A sandbox admin (who may delete it) may also cancel its
  deletion: "For a sandbox, the tokens that may delete it may also cancel."
- **SANDBOX-08.** The only spec route that picks a sandbox's environment is
  `env` at creation; projects.md says it "can't be changed afterwards", so the
  checks don't try to change it later.
