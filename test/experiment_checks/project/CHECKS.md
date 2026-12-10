# PROJECT area: frozen checks

Black-box ExUnit checks for the PROJECT stories, written from the API spec (OpenFn/lightning-api-spec at `cd7628a`) against Lightning base commit `4103af7`. Every request goes over HTTP to the spec's routes; data is set up only with base-commit factories and schemas. Shared helpers live in `support.exs`, which each test file loads with `Code.require_file` (ExUnit prints a harmless warning that `support.exs` matches no test filter).

Totals: 67 tests, 27 pass at base.

Run: `mix test test/experiment_checks/project`

## Tests

| Story | Line | Test | File | Passes at base |
| --- | --- | --- | --- | --- |
| PROJECT-01 | `story` | PROJECT-01 story a user can create a project under a new id | project_01_test.exs | yes |
| PROJECT-01 | `req:1` | PROJECT-01 req:1 the creator becomes the new project's owner | project_01_test.exs | no |
| PROJECT-01 | `cross:auth.missing_grant` | PROJECT-01 cross:auth.missing_grant a token without projects:write can't create a project | project_01_test.exs | yes |
| PROJECT-02 | `story` | PROJECT-02 story a viewer lists the projects they belong to, and no others | project_02_test.exs | yes |
| PROJECT-02 | `cross:auth.missing_grant` | PROJECT-02 cross:auth.missing_grant a token without projects:write can't list projects | project_02_test.exs | yes |
| PROJECT-03 | `story` | PROJECT-03 story an admin edits a project's name and description | project_03_test.exs | yes |
| PROJECT-03 | `scen:project.sandbox` | PROJECT-03 scen:project.sandbox changes stay with the sandbox; a merge does not carry them | project_03_test.exs | no |
| PROJECT-03 | `cross:auth.mfa_missing` | PROJECT-03 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it | project_03_test.exs | yes |
| PROJECT-03 | `cross:auth.missing_grant` | PROJECT-03 cross:auth.missing_grant a token without projects:write can't edit a project | project_03_test.exs | yes |
| PROJECT-03 | `cross:project.scheduled_for_deletion` | PROJECT-03 cross:project.scheduled_for_deletion an admin can't edit a project scheduled for deletion | project_03_test.exs | yes |
| PROJECT-03 | `cross:role.none` | PROJECT-03 cross:role.none a non-collaborator is refused as if the project weren't there | project_03_test.exs | yes |
| PROJECT-04 | `story` | PROJECT-04 story an admin requires MFA for a project | project_04_test.exs | no |
| PROJECT-04 | `req:1` | PROJECT-04 req:1 collaborators without MFA are kept out until they set it up | project_04_test.exs | no |
| PROJECT-04 | `scen:project.sandbox` | PROJECT-04 scen:project.sandbox the MFA requirement can't be changed in a sandbox | project_04_test.exs | no |
| PROJECT-04 | `cross:auth.mfa_missing` | PROJECT-04 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it | project_04_test.exs | no |
| PROJECT-04 | `cross:auth.missing_grant` | PROJECT-04 cross:auth.missing_grant a token without projects:write can't change MFA | project_04_test.exs | no |
| PROJECT-04 | `cross:project.scheduled_for_deletion` | PROJECT-04 cross:project.scheduled_for_deletion an admin can't change MFA on a project scheduled for deletion | project_04_test.exs | no |
| PROJECT-04 | `cross:role.none` | PROJECT-04 cross:role.none a non-collaborator is refused as if the project weren't there | project_04_test.exs | no |
| PROJECT-05 | `story` | PROJECT-05 story an admin allows, then denies, support-user access | project_05_test.exs | no |
| PROJECT-05 | `scen:project.sandbox` | PROJECT-05 scen:project.sandbox support access is set separately for each sandbox | project_05_test.exs | no |
| PROJECT-05 | `cross:auth.mfa_missing` | PROJECT-05 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it | project_05_test.exs | no |
| PROJECT-05 | `cross:auth.missing_grant` | PROJECT-05 cross:auth.missing_grant a token without projects:write can't change support access | project_05_test.exs | no |
| PROJECT-05 | `cross:project.scheduled_for_deletion` | PROJECT-05 cross:project.scheduled_for_deletion an admin can't change support access on a project scheduled for deletion | project_05_test.exs | no |
| PROJECT-05 | `cross:role.none` | PROJECT-05 cross:role.none a non-collaborator is refused as if the project weren't there | project_05_test.exs | no |
| PROJECT-06 | `story` | PROJECT-06 story an admin sets a project's run concurrency | project_06_test.exs | no |
| PROJECT-06 | `cross:auth.mfa_missing` | PROJECT-06 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it | project_06_test.exs | yes |
| PROJECT-06 | `cross:auth.missing_grant` | PROJECT-06 cross:auth.missing_grant a token without projects:write can't set concurrency | project_06_test.exs | yes |
| PROJECT-06 | `cross:project.scheduled_for_deletion` | PROJECT-06 cross:project.scheduled_for_deletion an admin can't set concurrency on a project scheduled for deletion | project_06_test.exs | yes |
| PROJECT-06 | `cross:role.none` | PROJECT-06 cross:role.none a non-collaborator is refused as if the project weren't there | project_06_test.exs | yes |
| PROJECT-07 | `story` | PROJECT-07 story an admin sets a project's data retention | project_07_test.exs | no |
| PROJECT-07 | `req:1` | PROJECT-07 req:1 history and input/output data have separate periods, and keeping no data is possible | project_07_test.exs | no |
| PROJECT-07 | `cross:auth.mfa_missing` | PROJECT-07 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it | project_07_test.exs | no |
| PROJECT-07 | `cross:auth.missing_grant` | PROJECT-07 cross:auth.missing_grant a token without projects:write can't set retention | project_07_test.exs | no |
| PROJECT-07 | `cross:project.scheduled_for_deletion` | PROJECT-07 cross:project.scheduled_for_deletion an admin can't set retention on a project scheduled for deletion | project_07_test.exs | no |
| PROJECT-07 | `cross:role.none` | PROJECT-07 cross:role.none a non-collaborator is refused as if the project weren't there | project_07_test.exs | no |
| PROJECT-08 | `story` | PROJECT-08 story a viewer turns failure alerts on, then off, for themselves | project_08_test.exs | no |
| PROJECT-08 | `req:1` | PROJECT-08 req:1 each collaborator can only change their own failure alert setting | project_08_test.exs | no |
| PROJECT-08 | `cross:auth.mfa_missing` | PROJECT-08 cross:auth.mfa_missing a viewer without MFA is refused on a project that requires it | project_08_test.exs | no |
| PROJECT-08 | `cross:project.scheduled_for_deletion` | PROJECT-08 cross:project.scheduled_for_deletion a viewer can't change alerts on a project scheduled for deletion | project_08_test.exs | no |
| PROJECT-08 | `cross:role.none` | PROJECT-08 cross:role.none a non-collaborator is refused as if the project weren't there | project_08_test.exs | no |
| PROJECT-09 | `story` | PROJECT-09 story a viewer chooses how often they get the project's digest | project_09_test.exs | no |
| PROJECT-09 | `req:1` | PROJECT-09 req:1 each collaborator can only change their own digest setting | project_09_test.exs | no |
| PROJECT-09 | `cross:auth.mfa_missing` | PROJECT-09 cross:auth.mfa_missing a viewer without MFA is refused on a project that requires it | project_09_test.exs | no |
| PROJECT-09 | `cross:project.scheduled_for_deletion` | PROJECT-09 cross:project.scheduled_for_deletion a viewer can't change their digest on a project scheduled for deletion | project_09_test.exs | no |
| PROJECT-09 | `cross:role.none` | PROJECT-09 cross:role.none a non-collaborator is refused as if the project weren't there | project_09_test.exs | no |
| PROJECT-10 | `story` | PROJECT-10 story a viewer downloads a project as YAML | project_10_test.exs | yes |
| PROJECT-10 | `cross:auth.mfa_missing` | PROJECT-10 cross:auth.mfa_missing a viewer without MFA is refused on a project that requires it | project_10_test.exs | yes |
| PROJECT-10 | `cross:auth.missing_grant` | PROJECT-10 cross:auth.missing_grant a token without projects:write can't download a project | project_10_test.exs | yes |
| PROJECT-10 | `cross:project.scheduled_for_deletion` | PROJECT-10 cross:project.scheduled_for_deletion a viewer can't download a project scheduled for deletion | project_10_test.exs | yes |
| PROJECT-10 | `cross:role.none` | PROJECT-10 cross:role.none a non-collaborator is refused as if the project weren't there | project_10_test.exs | yes |
| PROJECT-11 | `story` | PROJECT-11 story an admin updates a project from a provisioning document | project_11_test.exs | yes |
| PROJECT-11 | `req:1` | PROJECT-11 req:1 creating a new project needs a superuser | project_11_test.exs | yes |
| PROJECT-11 | `req:2` | PROJECT-11 req:2 workflows, channels and collections are created or updated, and records are removed only when marked for deletion | project_11_test.exs | yes |
| PROJECT-11 | `scen:actor.service_account` | PROJECT-11 scen:actor.service_account the service account is refused | project_11_test.exs | yes |
| PROJECT-11 | `scen:actor.superuser` | PROJECT-11 scen:actor.superuser a superuser can also create a new project | project_11_test.exs | yes |
| PROJECT-11 | `cross:auth.mfa_missing` | PROJECT-11 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it | project_11_test.exs | yes |
| PROJECT-11 | `cross:auth.missing_grant` | PROJECT-11 cross:auth.missing_grant a token without projects:write can't deploy | project_11_test.exs | yes |
| PROJECT-11 | `cross:project.scheduled_for_deletion` | PROJECT-11 cross:project.scheduled_for_deletion an admin can't deploy to a project scheduled for deletion | project_11_test.exs | yes |
| PROJECT-11 | `cross:role.none` | PROJECT-11 cross:role.none a non-collaborator is refused as if the project weren't there | project_11_test.exs | yes |
| PROJECT-12 | `story` | PROJECT-12 story an owner deletes a project | project_12_test.exs | no |
| PROJECT-12 | `req:1` | PROJECT-12 req:1 deletion is scheduled; collaborators lose access and triggers stop at once | project_12_test.exs | no |
| PROJECT-12 | `req:2` | PROJECT-12 req:2 every collaborator is emailed | project_12_test.exs | no |
| PROJECT-12 | `scen:project.sandbox` | PROJECT-12 scen:project.sandbox deleting a sandbox is immediate and takes its own sandboxes | project_12_test.exs | no |
| PROJECT-12 | `cross:auth.mfa_missing` | PROJECT-12 cross:auth.mfa_missing an owner without MFA is refused on a project that requires it | project_12_test.exs | no |
| PROJECT-12 | `cross:auth.missing_grant` | PROJECT-12 cross:auth.missing_grant a token without projects:write can't delete a project | project_12_test.exs | no |
| PROJECT-12 | `cross:project.scheduled_for_deletion` | PROJECT-12 cross:project.scheduled_for_deletion deleting a project already scheduled answers 409 | project_12_test.exs | no |
| PROJECT-12 | `cross:role.none` | PROJECT-12 cross:role.none a non-collaborator is refused as if the project weren't there | project_12_test.exs | no |

Why the base fails what it fails: most failing tests hit routes the base doesn't have yet (`/data_retention`, `/mfa_requirement`, `/support_access`, `DELETE /api/projects/:id`, `/members/:user_id/notifications`, `/sandboxes/:id/merges`), which answer 404 `not_found` before authentication. The others are planned scope on an existing route: PROJECT-01 req:1 (any user creating a project with their own token; the base gives 403 to a non-superuser) and PROJECT-06 story (`concurrency` on `PUT /api/projects/:id`; the base answers 422 `unknown_key`). The PROJECT-06 refusal tests pass at base because refusals come before the body is read.

## Untestable lines

| Story | Line | Reason |
| --- | --- | --- |
| PROJECT-01 | `cross:role.none`, `cross:auth.mfa_missing`, `cross:project.scheduled_for_deletion` | Creating a project isn't project-scoped: there is no existing project for the caller to be outside of, to owe MFA on, or to be scheduled. (Replacing a scheduled project is PROJECT-03's.) |
| PROJECT-02 | `cross:role.none`, `cross:auth.mfa_missing`, `cross:project.scheduled_for_deletion` | Listing isn't project-scoped. The spec only says scheduled projects are left out of the list and doesn't say a project you owe MFA on is left out, so there's no scoped promise to check. |
| PROJECT-07 | `req:2` Data older than the period is erased | No route does or triggers the erasure; it's a background job. Nothing over HTTP can make this line true or false. |
| PROJECT-08 | `cross:auth.missing_grant` | The route takes only a personal access token, which carries no grants. The spec doesn't say what a service account token gets here (the "token kind the route isn't open to" answer could be 401 `invalid_token` or 403 `forbidden`, and order of checks puts scope before permission), so no grant-specific answer is promised. |
| PROJECT-09 | `cross:auth.missing_grant` | Same as PROJECT-08: same route. |
| PROJECT-11 | `req:3` Workflows open in the editor are reset to what was deployed, dropping unsaved changes | Needs a live collaborative-editor session (Yjs over a Phoenix channel). Not observable over the HTTP API. |
| PROJECT-12 | `req:3` Purging removes its sandboxes, workflows and history | Purging happens later, in a background job after the retention period. No route triggers it. |
| PROJECT-13 | All lines (`story`, `cross:role.none`, `cross:auth.mfa_missing`, `cross:project.scheduled_for_deletion`, `cross:auth.missing_grant`) | The spec at `cd7628a` has no route for copying a project. `notes/api-gaps.md` lists it as a gap ("would need `POST /api/projects/:id/copies`"), so there's nothing specified to test against. |

## Ambiguous readings chosen

1. **Paths are `/api/...`, not `/api/v3/...`.** The base has a separate `/api/v3` scope, but the spec writes every route under `/api`. The checks use the spec's paths.
2. **role.none means 403 `forbidden`, not 404.** The cross-cutting scenario says "the project is not found", but `errors.md` (order of checks, "who hears 404") says a caller with no standing hears 403 `forbidden` whether or not the project exists. The checks assert 403 `forbidden` for an existing project *and* for an unknown id, so a non-member can't tell them apart, which is how the spec makes it "not found" to that caller.
3. **auth.mfa_missing means 403 `forbidden`.** "Sent to set up MFA instead" is the web app's behaviour. Over the API, `errors.md` and `projects.md` say members who haven't set up MFA get 403 `forbidden` from every route on the project.
4. **project.scheduled_for_deletion means 409 `scheduled_for_deletion` for a member.** Again the scenario says "not found", but the spec says a member or the service account hears 409 on a project being deleted (a stranger still hears 403). The checks use a member with the role the story needs.
5. **auth.missing_grant uses a service account token carrying only `users:read`.** It expects 403 `insufficient_scope` with `scope: "projects:write"` in the body, for an existing project and an unknown id alike (scope is checked before the record).
6. **PROJECT-01 story uses a superuser's token with `members`; req:1 uses an ordinary user's token with no `members`.** Today's spec needs a superuser to create with a personal access token. "Any user can create a project … and becomes its owner. They send no `members`" is planned additional scope, and it's the only reading under which "creator becomes its owner" holds, so req:1 checks it. A superuser creating with a `members` list makes the listed owner the owner, so req:1 doesn't use a superuser.
7. **PROJECT-03 sandbox scenario.** "Changes stay with the sandbox" is checked by renaming the sandbox through `PUT /api/projects/:id` and seeing the parent unchanged. "A merge does not carry them" is checked by merging the sandbox (`POST /api/projects/:project_id/sandboxes/:id/merges`, empty body, 201) and seeing the parent's name and description still unchanged. The sandbox holds one workflow so the merge has something to carry.
8. **PROJECT-04 req:1** is checked through `GET /api/projects/:id`: a viewer without MFA reads it before the requirement, gets 403 `forbidden` after it, and reads it again once their account has MFA (`mfa_enabled` plus a TOTP row). A viewer who already has MFA keeps access throughout.
9. **PROJECT-04 sandbox:** 422 `invalid` with a `not_allowed` entry at `#/requires_mfa`, as the spec states. The checks look for that entry among `errors` and don't require it to be the only one.
10. **PROJECT-05 story** checks the effect from outside: with support access on, a support user who isn't a member reads the project (200); with it off, they get 403 `forbidden`.
11. **PROJECT-06** uses `concurrency` on `PUT /api/projects/:id` (planned additional scope; it's the only route the spec gives for concurrency). Because that `PUT` replaces the name and description, the body also carries the project's current name. `null` clears the limit.
12. **PROJECT-07 req:1** "including keeping no data" is read as `retention_policy: "erase_all"` (no step inputs/outputs saved, `dataclip_retention_period` cleared). Periods used (7, 14, 30, 90) are in both the base's fixed list and any likely plan list; the test limiter is stubbed to allow.
13. **PROJECT-08 and PROJECT-09:** both fields are required on the notifications route, so each test sends the other field at its default (`digest: "never"` or `failure_alert: false`). "Only their own setting" is checked with a viewer targeting an admin, and an admin and the owner targeting a viewer, all 403 `forbidden` ("anyone else, whatever their role"). The response is the member, so `data.id` is the user id and the attributes carry the changed field.
14. **PROJECT-10** asserts 200, a `text/yaml` content type and that the body names the project and its workflow. The YAML's exact layout isn't specified, so it isn't checked.
15. **PROJECT-11 req:2:** the spec says "send all existing entities", and "to delete a workflow or collection, include it with `delete: true`". The test sends every workflow on the second deploy, marks one for deletion, and renames another. It leaves the collection and channel out, and they must survive. It doesn't leave a workflow out: at base that raises inside Ecto (`on_replace: :raise`), and the spec doesn't promise what happens to an omitted workflow. A deleted workflow counts as removed if its row is gone or has `deleted_at` set.
16. **PROJECT-11 service account:** 403 `forbidden` with `projects:write`, for an existing project and an unknown id alike ("whatever the body names").
17. **PROJECT-11 story** uses an admin (not the owner) updating an existing project, and checks 201, the `Location` header and the new workflow row.
18. **PROJECT-12 sandbox scenario:** the spec says the same `DELETE` route deletes a sandbox and its own sandboxes, but doesn't say whether a sandbox is purged at once or scheduled; the story says "immediate". The check accepts either (row gone, or `scheduled_deletion` set) for the sandbox and its nested sandbox, requires the parent untouched and still readable, and requires a `GET` on the deleted sandboxes to be anything but 200 (403, 404 or 409).
19. **PROJECT-12 req:1** "collaborators lose access" is checked as 409 `scheduled_for_deletion` on `GET /api/projects/:id` for the owner and a viewer. "Triggers stop" is checked as the trigger row's `enabled` turning false.
20. **PROJECT-12 req:2** collects every email the Swoosh test adapter delivered to the test process and checks each of the four collaborators (owner, admin, editor, viewer) is among the recipients. This assumes the build sends the mail in the request process or an inline Oban job, as the base's test config does.
21. **Error assertions** check status, `code` and (for scope) `scope`, plus named entries where the spec names them. They don't check `detail` wording, which the spec says may change.
