# Frozen checks: area AI

Black-box ExUnit checks for the AI stories, judged against the API spec
(OpenFn/lightning-api-spec at `cd7628a`). Every request goes through the router
over HTTP; setup uses only factories, ConnCase and test-support helpers, and
Repo inserts of schemas that exist at Lightning `4103af7`. Shared setup lives in
`helpers.exs`, loaded by each file with `Code.require_file/2`. (mix prints a
warning that `helpers.exs` matches no test filter; that is expected.)

Run: `mix test test/experiment_checks/ai`. At the base commit: **30 tests,
8 pass, 22 fail**. The failures are all 404 `not_found` from the
unknown-route catch-all: the `/api/ai_sessions` routes aren't built yet.

## Tests

| Story | Line | Test | File | Passes at base |
| --- | --- | --- | --- | --- |
| AI-01 | cross:auth.mfa_missing | AI-01 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden | ai_01_test.exs | no |
| AI-01 | cross:auth.missing_grant | AI-01 cross:auth.missing_grant a personal access token or service account token can't start a session | ai_01_test.exs | no |
| AI-01 | cross:project.scheduled_for_deletion | AI-01 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion | ai_01_test.exs | no |
| AI-01 | cross:role.none | AI-01 cross:role.none a caller who isn't a collaborator is refused 403 forbidden | ai_01_test.exs | no |
| AI-01 | scen:instance.feature_off | AI-01 scen:instance.feature_off the assistant is not offered when the instance has it off | ai_01_test.exs | yes |
| AI-01 | story | AI-01 story a viewer starts a workflow session with a first message and gets it back pending | ai_01_test.exs | no |
| AI-02 | cross:auth.mfa_missing | AI-02 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden | ai_02_test.exs | no |
| AI-02 | cross:auth.missing_grant | AI-02 cross:auth.missing_grant a personal access token or service account token can't start a session | ai_02_test.exs | no |
| AI-02 | cross:project.scheduled_for_deletion | AI-02 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion | ai_02_test.exs | no |
| AI-02 | cross:role.none | AI-02 cross:role.none a caller who isn't a collaborator is refused 403 forbidden | ai_02_test.exs | no |
| AI-02 | req:1 | AI-02 req:1 a message can attach the logs and step data of a run in the project | ai_02_test.exs | no |
| AI-02 | scen:instance.feature_off | AI-02 scen:instance.feature_off the assistant is not offered when the instance has it off | ai_02_test.exs | yes |
| AI-02 | story | AI-02 story a viewer starts a job_code session about a job and gets it back with the first message pending | ai_02_test.exs | no |
| AI-03 | cross:auth.mfa_missing | AI-03 cross:auth.mfa_missing an editor without MFA on a project that requires it is refused 403 forbidden | ai_03_test.exs | yes |
| AI-03 | cross:auth.missing_grant | AI-03 cross:auth.missing_grant a service account token without projects:write is refused 403 insufficient_scope | ai_03_test.exs | yes |
| AI-03 | cross:project.scheduled_for_deletion | AI-03 cross:project.scheduled_for_deletion a project scheduled for deletion answers 409 scheduled_for_deletion | ai_03_test.exs | yes |
| AI-03 | cross:role.none | AI-03 cross:role.none a caller who isn't a collaborator is refused 403 forbidden and the job is unchanged | ai_03_test.exs | yes |
| AI-03 | req:1 | AI-03 req:1 an applied suggestion can be reverted to the code before it | ai_03_test.exs | yes |
| AI-03 | story | AI-03 story an editor saves the assistant's suggested code to the job | ai_03_test.exs | no |
| AI-04 | cross:auth.mfa_missing | AI-04 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden | ai_04_test.exs | no |
| AI-04 | cross:auth.missing_grant | AI-04 cross:auth.missing_grant a personal access token or service account token can't retry | ai_04_test.exs | no |
| AI-04 | cross:project.scheduled_for_deletion | AI-04 cross:project.scheduled_for_deletion a session in a project scheduled for deletion can't be retried | ai_04_test.exs | yes |
| AI-04 | cross:role.none | AI-04 cross:role.none a caller who isn't a collaborator is refused 403 forbidden | ai_04_test.exs | no |
| AI-04 | story | AI-04 story a viewer retries a failed message and gets it back pending | ai_04_test.exs | no |
| AI-05 | cross:auth.mfa_missing | AI-05 cross:auth.mfa_missing a member without MFA on a project that requires it is refused 403 forbidden | ai_05_test.exs | no |
| AI-05 | cross:auth.missing_grant | AI-05 cross:auth.missing_grant a personal access token or service account token can't list or read conversations | ai_05_test.exs | no |
| AI-05 | cross:project.scheduled_for_deletion | AI-05 cross:project.scheduled_for_deletion listing a project scheduled for deletion answers 409 scheduled_for_deletion | ai_05_test.exs | no |
| AI-05 | cross:role.none | AI-05 cross:role.none a caller who isn't a collaborator can neither list nor read the project's conversations | ai_05_test.exs | no |
| AI-05 | req:1 | AI-05 req:1 a conversation one collaborator started is listed and readable by every other collaborator | ai_05_test.exs | no |
| AI-05 | story | AI-05 story a viewer lists their earlier conversations newest first and reopens one with its messages oldest first | ai_05_test.exs | no |

### Why some pass at base

- **AI-03 (all but `story`)**: applying a suggestion is saving the job's code
  with `PATCH /api/projects/:project_id/workflows/:id`, which is Public and
  already accepts session tokens. Only the `story` test also reads the
  suggestion from `GET /api/ai_sessions/:id`, which isn't built.
- **AI-01 / AI-02 `scen:instance.feature_off`**: the check is that no session
  starts and nothing is saved when the assistant is off. A missing route meets
  that too. The spec gives no status for this refusal, so the check can't be
  stricter without inventing one.
- **AI-04 `cross:project.scheduled_for_deletion`**: the session route has no
  project in its path, so the spec doesn't fix the status (see readings
  below). The check accepts 403, 404 or 409 and that the message stays failed;
  the catch-all's 404 meets it.

## Untestable lines

| Story | Line | Reason |
| --- | --- | --- |
| AI-03 | req:2 "Collaborators see changes as they are applied" | Live editing goes over the collaborative editor's channel (Y.Doc sync, AI apply lock). The spec lists those as misfits ("Live connections"), so no HTTP route can show a collaborator seeing a change as it is applied. |
| AI-04 | scen / req | AI-04 has no scenarios or requirements beyond its story line; nothing left out. |

## Ambiguous spec readings chosen

1. **Paths.** The checks use the spec's paths (`/api/projects/:project_id/ai_sessions`,
   `/api/ai_sessions/:id`, `.../messages`, `.../messages/:message_id/retries`),
   not a `/api/v3` prefix, though Lightning at base has a `/api/v3` scope.
   The spec is the source of truth and names no version prefix.
2. **Authentication.** The AI routes take only a session token. The checks
   build one with `LightningWeb.API.SessionHelpers.session_conn/2` (session
   cookie, same-origin request, `x-csrf-token`), which is how base already
   tests session-token routes.
3. **`auth.missing_grant`.** Session tokens carry no grants, so for the
   session-only AI routes the check is that a personal access token and a
   service account token (with `projects:write`) are refused. errors.md gives
   both 401 `invalid_token` ("this route doesn't accept its kind") and 403
   `forbidden` ("a token kind the route isn't open to") for this; the check
   accepts either, or 403 `insufficient_scope`, and that nothing was written.
   For AI-03, which goes through the workflow update route, it is a service
   account token with only `users:read`: 403 `insufficient_scope` naming
   `projects:write`.
4. **`role.none`.** The cross-cutting definition says "the project is not
   found"; errors.md says a caller without permission hears 403 `forbidden`
   whether or not the record exists. The checks follow errors.md: 403
   `forbidden`.
5. **`auth.mfa_missing`.** Over the API, "sent to set up MFA" is 403
   `forbidden` (errors.md: "Also sent when the project requires MFA you
   haven't set up").
6. **`project.scheduled_for_deletion`.** With the project in the path (start,
   list, workflow update): 409 `scheduled_for_deletion`. On the top-level
   `/api/ai_sessions/:id` routes the project isn't in the path, so step 4 of
   the order of checks doesn't apply as written; those checks accept 403
   `forbidden`, 404 `not_found` or 409 `scheduled_for_deletion`, and that
   nothing changed.
7. **Starting body.** "Send `kind`, `job_id` or `workflow_id`, and the first
   `message` (see sending a message)": read as `message` being an object like
   the send-a-message body, `{"content": "..."}`. `kind` is the spec's
   `workflow` / `job_code`, not Lightning's `workflow_template`.
8. **Message answers.** "Answers 201 with the message" doesn't show the
   envelope. The checks read `data.attributes` if present, else `data`.
9. **`pending` on answers.** The checks require the returned message to be
   `pending`, as the spec says. The test env runs Oban inline, with Apollo
   stubbed to fail, so a build that renders the message after its job ran
   would show `error` and fail these checks.
10. **Disclaimer.** Sending needs the disclaimer accepted in the last 24 hours.
    The checks accept it through the route the spec names
    (`PATCH /api/users/:id` with `ai_disclaimer_accepted: true`, own id) and
    don't judge that answer. A build that enforces `must_accept` but not that
    route will fail the start/send/retry checks.
11. **Feature off.** "The assistant is not offered": starting a session must
    not succeed and must save nothing. If `GET /api/instance` answers 200, its
    `ai_assistant` must be `false`; if that route isn't built, that part is
    skipped, since it belongs to another area.
12. **AI-03 "apply".** Applying a suggestion over HTTP is reading the
    assistant message's `code` from the session and saving it as the job's
    `body` with the workflow update route (sending every job, trigger and edge
    as read, since lists replace). Reverting is saving the previous body the
    same way.
13. **AI-02 req:1.** "Can include the logs and data of the run being viewed" is
    a message with `attach: {code, logs, io: true, run_id}` for a run in the
    project, answered 201. Whether the logs actually reach Apollo can't be seen
    from outside.
14. **AI-05 listing.** Uses the Private `GET /api/projects/:project_id/ai_sessions?workflow_id=`,
    not the Public web-app route `GET /api/ai_assistant/sessions`, since the
    Private route is what's being built. "Newest first" is read as by
    `updated_at`, as the Public route documents.
