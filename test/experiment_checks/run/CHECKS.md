# Frozen checks: area RUN

ExUnit checks for the RUN stories in scope (RUN-01, 02, 03, 06, 07, 08, 09),
written against the API spec (OpenFn/lightning-api-spec at `cd7628a`) and run
once at Lightning base commit `4103af7`. They drive everything over HTTP and set
up data only with base-commit factories and schemas, so they compile against any
build.

Run them with `mix test test/experiment_checks/run`.

**At base: 44 tests, 12 pass, 32 fail.** Most failures are routes that don't
exist yet (every one is a 404 from the `/api` catch-all). Webhooks are Public
today, so most of RUN-03 already passes.

## Tests

| Story  | Line                                   | Test                                                                                                                             | File              | Passes at base |
| ------ | -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ----------------- | -------------- |
| RUN-01 | `story`                                | RUN-01 story an editor runs a workflow by hand and gets a work order with a run                                                  | `run_01_test.exs` | no             |
| RUN-01 | `req:1`                                | RUN-01 req:1 input can be empty, custom, or an existing dataclip                                                                 | `run_01_test.exs` | no             |
| RUN-01 | `cross:role.none`                      | RUN-01 cross:role.none a caller who is not a collaborator is refused 403 and nothing runs                                        | `run_01_test.exs` | no             |
| RUN-01 | `cross:auth.mfa_missing`               | RUN-01 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403                                 | `run_01_test.exs` | no             |
| RUN-01 | `cross:project.scheduled_for_deletion` | RUN-01 cross:project.scheduled_for_deletion a project scheduled for deletion is refused 409 and nothing runs                     | `run_01_test.exs` | no             |
| RUN-01 | `cross:auth.missing_grant`             | RUN-01 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope                               | `run_01_test.exs` | no             |
| RUN-02 | `story`                                | RUN-02 story an editor runs a workflow from a chosen step and the run starts at that step                                        | `run_02_test.exs` | no             |
| RUN-02 | `req:1`                                | RUN-02 req:1 input can be chosen as for a manual run: empty, custom, or an existing dataclip                                     | `run_02_test.exs` | no             |
| RUN-02 | `req:2`                                | RUN-02 req:2 earlier steps do not run: the run starts at the chosen job, not the trigger                                         | `run_02_test.exs` | no             |
| RUN-02 | `cross:role.none`                      | RUN-02 cross:role.none a caller who is not a collaborator is refused 403 and nothing runs                                        | `run_02_test.exs` | no             |
| RUN-02 | `cross:auth.mfa_missing`               | RUN-02 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403                                 | `run_02_test.exs` | no             |
| RUN-02 | `cross:project.scheduled_for_deletion` | RUN-02 cross:project.scheduled_for_deletion a project scheduled for deletion is refused 409 and nothing runs                     | `run_02_test.exs` | no             |
| RUN-02 | `cross:auth.missing_grant`             | RUN-02 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope                               | `run_02_test.exs` | no             |
| RUN-03 | `story`                                | RUN-03 story a webhook caller starts a workflow by sending a request                                                             | `run_03_test.exs` | yes            |
| RUN-03 | `req:1`                                | RUN-03 req:1 creates a work order and a run with the request body as input                                                       | `run_03_test.exs` | yes            |
| RUN-03 | `req:2`                                | RUN-03 req:2 a refused request (a JSON body that does not parse) creates no run                                                  | `run_03_test.exs` | yes            |
| RUN-03 | `req:3`                                | RUN-03 req:3 a request body over the instance's size limit is refused 413 and creates no work order                              | `run_03_test.exs` | yes            |
| RUN-03 | `scen:trigger.disabled`                | RUN-03 scen:trigger.disabled a disabled trigger refuses 403 trigger_disabled and creates no work order                           | `run_03_test.exs` | yes            |
| RUN-03 | `scen:webhook.auth_failed`             | RUN-03 scen:webhook.auth_failed wrong webhook credentials are refused and create no work order                                   | `run_03_test.exs` | yes            |
| RUN-03 | `cross:project.scheduled_for_deletion` | RUN-03 cross:project.scheduled_for_deletion a webhook in a project scheduled for deletion is not found and creates no work order | `run_03_test.exs` | no             |
| RUN-06 | `story`                                | RUN-06 story a viewer inspects a run's state, steps, logs, input and output                                                      | `run_06_test.exs` | no             |
| RUN-06 | `req:2`                                | RUN-06 req:2 while a run is in progress, a new read shows what it has logged since                                               | `run_06_test.exs` | yes            |
| RUN-06 | `cross:role.none`                      | RUN-06 cross:role.none a caller who is not a collaborator gets 403 for the run, its steps, logs and dataclips                    | `run_06_test.exs` | no             |
| RUN-06 | `cross:auth.mfa_missing`               | RUN-06 cross:auth.mfa_missing a viewer without MFA on a project that requires it gets 403                                        | `run_06_test.exs` | no             |
| RUN-06 | `cross:project.scheduled_for_deletion` | RUN-06 cross:project.scheduled_for_deletion reading a run under a project scheduled for deletion is 409                          | `run_06_test.exs` | yes            |
| RUN-06 | `cross:auth.missing_grant`             | RUN-06 cross:auth.missing_grant a service account token without projects:write is refused 403 insufficient_scope                 | `run_06_test.exs` | yes            |
| RUN-07 | `story`                                | RUN-07 story an editor cancels a run that is still queued                                                                        | `run_07_test.exs` | no             |
| RUN-07 | `cross:role.none`                      | RUN-07 cross:role.none a caller who is not a collaborator is refused 403 and the run stays queued                                | `run_07_test.exs` | no             |
| RUN-07 | `cross:auth.mfa_missing`               | RUN-07 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403                                 | `run_07_test.exs` | no             |
| RUN-07 | `cross:project.scheduled_for_deletion` | RUN-07 cross:project.scheduled_for_deletion a run in a project scheduled for deletion cannot be cancelled                        | `run_07_test.exs` | yes            |
| RUN-07 | `cross:auth.missing_grant`             | RUN-07 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope                               | `run_07_test.exs` | no             |
| RUN-08 | `story`                                | RUN-08 story an editor retries a run from a chosen step and gets a new run                                                       | `run_08_test.exs` | no             |
| RUN-08 | `req:1`                                | RUN-08 req:1 the retry uses that step's original input and adds a run to the same work order                                     | `run_08_test.exs` | no             |
| RUN-08 | `req:2`                                | RUN-08 req:2 the retry is refused 422 dataclip_wiped when that input has been erased                                             | `run_08_test.exs` | no             |
| RUN-08 | `scen:project.zero_persistence`        | RUN-08 scen:project.zero_persistence in a project that keeps no input or output data every retry is refused                      | `run_08_test.exs` | no             |
| RUN-08 | `cross:role.none`                      | RUN-08 cross:role.none a caller who is not a collaborator is refused 403 and no run is added                                     | `run_08_test.exs` | no             |
| RUN-08 | `cross:auth.mfa_missing`               | RUN-08 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403                                 | `run_08_test.exs` | no             |
| RUN-08 | `cross:project.scheduled_for_deletion` | RUN-08 cross:project.scheduled_for_deletion a run in a project scheduled for deletion cannot be retried                          | `run_08_test.exs` | yes            |
| RUN-08 | `cross:auth.missing_grant`             | RUN-08 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope                               | `run_08_test.exs` | no             |
| RUN-09 | `story`                                | RUN-09 story an editor names a dataclip so it can be reused as input                                                             | `run_09_test.exs` | no             |
| RUN-09 | `cross:role.none`                      | RUN-09 cross:role.none a caller who is not a collaborator is refused 403 and the name is unchanged                               | `run_09_test.exs` | no             |
| RUN-09 | `cross:auth.mfa_missing`               | RUN-09 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403                                 | `run_09_test.exs` | no             |
| RUN-09 | `cross:project.scheduled_for_deletion` | RUN-09 cross:project.scheduled_for_deletion a dataclip in a project scheduled for deletion cannot be named                       | `run_09_test.exs` | yes            |
| RUN-09 | `cross:auth.missing_grant`             | RUN-09 cross:auth.missing_grant a token without the needed grant is refused 403 insufficient_scope                               | `run_09_test.exs` | no             |

## Lines not tested

| Story  | Line                                                              | Why                                                                                                                                                                                                                                                                                                         |
| ------ | ----------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| RUN-01 | `req:2` Unsaved changes are saved first                           | Unsaved changes exist only in the editor's Y.Doc. The spec's run route (`POST /api/projects/:project_id/workflows/:workflow_id/work_orders`) takes no workflow changes, and saving goes through the collaborative channel, which the register lists as a misfit. No HTTP route can make this true or false. |
| RUN-03 | `cross:role.none`                                                 | A webhook caller isn't a Lightning user and has no project role. Nothing to be "not a collaborator".                                                                                                                                                                                                        |
| RUN-03 | `cross:auth.mfa_missing`                                          | Webhooks take no user, so there is no MFA to be missing.                                                                                                                                                                                                                                                    |
| RUN-03 | `cross:auth.missing_grant`                                        | Webhooks take no bearer token (spec/webhooks.md), so there is no grant. The `webhook.auth_failed` scenario covers credentials.                                                                                                                                                                              |
| RUN-06 | `req:1` Available in the editor and on the run page               | A statement about UI surfaces. The API has one set of routes for both; there's no HTTP-observable difference.                                                                                                                                                                                               |
| RUN-09 | `req:1` Named dataclips are kept when retention erases other data | Retention runs in a background job, and the spec gives no route that triggers it or reports what it kept. Naming is tested (`story`); its effect on retention can't be reached over HTTP.                                                                                                                   |

`auth.missing_grant` applies to every other story because each can be done with
a personal access token.

## Spec readings chosen where the spec is ambiguous

1. **Path prefix.** The spec writes routes under `/api/...`. The repo's own
   rules say new request and response shapes go under `/api/v3`. The checks use
   the spec's paths, with the prefix in one `@prefix "/api"` attribute per file
   (webhooks stay at `/i/...`). A build that puts these routes only under
   `/api/v3` will fail these checks with 404s.
2. **`project.scheduled_for_deletion`.** The cross-cutting scenario says "the
   project is not found". errors.md says a project in the path that's scheduled
   for deletion is 409 `scheduled_for_deletion`. Because the brief says to base
   statuses on errors.md, routes with the project in the path (RUN-01, RUN-02,
   and RUN-06 via `/api/projects/:project_id/runs/:id`) expect 409
   `scheduled_for_deletion`.
3. **`project.scheduled_for_deletion` on top-level routes.** For
   `PATCH /api/runs/:id`, `POST /api/runs/:id/retries` and
   `PATCH /api/dataclips/:id`, the project isn't in the path and the spec
   doesn't say what answers. These checks accept 403 `forbidden`, 404
   `not_found` or 409 `scheduled_for_deletion`, and require that nothing
   changed. **Caveat:** at base those three pass with no route at all, since the
   catch-all 404 satisfies them. They only mean something against a build that
   has the route.
4. **`project.scheduled_for_deletion` on webhooks (RUN-03).** The webhooks page
   doesn't mention deleted projects. The cross-cutting line ("the project is not
   found") and the webhook page's "404 `not_found` for an unknown trigger"
   together point to 404 with no work order. This fails at base: Lightning today
   accepts a webhook for a project scheduled for deletion.
5. **`role.none`** expects 403 `forbidden`, not 404: errors.md says only a
   caller with permission on the project hears 404.
6. **`auth.mfa_missing`** expects 403 `forbidden` (errors.md: "Also sent when
   the project requires MFA you haven't set up"). The API has nowhere to "send"
   a caller to set up MFA.
7. **`auth.missing_grant` on PAT-only routes** (RUN-01, 02, 07, 08, 09). A
   personal access token carries no grants. The token that lacks every grant
   these routes could need is the GitHub sync token, which holds only
   `projects:provision`; authentication.md says "any other `/api` route answers
   it 403 `insufficient_scope`". The checks assert the status and code but not
   the `scope` member, since the spec doesn't name a scope for PAT-only routes.
   RUN-06's read routes take a service account with `projects:write`, so its
   check uses a service account token holding only `users:read` and also asserts
   `scope` is `projects:write`.
8. **Manual-run input storage (RUN-01, RUN-02).** The spec says a manual run
   with no input "defaults to `{}`" but not how the dataclip body is stored. The
   checks read the run's dataclip from the database and accept the input either
   as stored or wrapped under `"data"`.
9. **RUN-02 req:2 "Earlier steps do not run".** No worker runs in a test, so the
   check reads where the run starts: `starting_job_id` is the chosen job,
   `starting_trigger_id` is null, and no step for the earlier job is attached to
   the run.
10. **RUN-03 req:2 "Refused requests create no run".** Disabled triggers and
    wrong credentials have their own scenario tests, so this line uses a third
    refusal: a JSON body that doesn't parse (400 `malformed`).
11. **RUN-03 `webhook.auth_failed`** expects 404 `not_found` for a wrong API
    key. The webhooks page lists "404 `not_found` for ... wrong credentials",
    and 401 only when none were sent.
12. **RUN-03 req:3** lowers `max_dataclip_size_bytes` to 1,000 bytes for the
    test, on the reading that this is "the instance's size limit". That makes
    the file `async: false`.
13. **RUN-06 req:2 "Updates live while the run is in progress".** Live updates
    over channels are a misfit for this API. The check reads the nearest HTTP
    promise: while a run is `started`, a second read of its log lines shows a
    line added after the first read.
14. **RUN-08 `project.zero_persistence`.** runs.md says "In a project that saves
    no inputs or outputs (`erase_all`), every retry is refused this way" (422
    with a `dataclip_wiped` entry). The check sets `erase_all` on the project
    but leaves the step's input unwiped, so it passes only if the build refuses
    on the project's policy, not just on `wiped_at`. A build that checks only
    `wiped_at` will fail it.
15. **Error bodies.** Checks assert `status` and `code`, plus entry codes where
    the spec names one (`dataclip_wiped`). They don't assert `title`, `detail`
    or the full entry list, which the spec says are for people or leaves open.
