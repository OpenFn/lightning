# Decisions: AI assistant API (area AI)

Built on base commit `4103af7`, branch `experiment/b-run1-ai`, against the API
spec at `cd7628a` (`spec/ai-assistant.md`, `spec/conventions.md`,
`spec/errors.md`).

Shared choices, which every story below relies on:

- **Paths.** The spec's own paths, under `/api` (not `/api/v3`). The repo rule
  says new shapes go under `/api/v3`, but the spec is the source of truth for
  routes and names `/api/ai_sessions` and
  `/api/projects/:project_id/ai_sessions` with no version, and these are new
  endpoints (allowed in v2). Bodies use the spec's resource-object shape
  (`data.type`, `data.attributes`).
- **Session token only.** A new `:session_token_api` pipeline:
  `PersonOrServiceAccountAuth` (which now marks a session-token request with
  `assigns.session_token?`), then `LightningWeb.Plugs.RequireSessionToken`,
  which refuses any other token it accepted (personal access token, repo
  connection, service account) with 403 `forbidden`. No token is 401
  `unauthenticated`; a bad or expired one is 401 `invalid_token`.
- **Feature off** (`instance.feature_off`): every AI route answers 501
  `not_implemented` when `Lightning.AiAssistant.enabled?/0` is false (no Apollo
  endpoint or key). Checked in the controller before permission, so it applies
  to every caller who got past authentication.
- **Policy.** New `Lightning.Policies.AiSessions` on `Decision.project/4`, grant
  `ai_sessions:write`. A person holds every grant, and only a session token
  reaches these routes, so the grant names the resource rather than narrowing
  anyone; it is not added to the service account's grantable list.
  - `:access_ai_sessions` (list, read): `Scope.has_standing?/1`, so any member
    or a support user on a project that allows support access.
  - `:use_ai_assistant` (start, send, retry): any project role, viewer up. A
    support user without membership is refused (they may read, not spend the
    project's allowance).
  - `:apply_ai_changes` (apply, revert): editor, admin or owner.
- **Cross-cutting.** `role.none` and an unknown or malformed project id: 403
  `forbidden` (404 and 400 only to a superuser on the project routes).
  `auth.mfa_missing`: 403 `forbidden` from `Decision`. The scenario text says
  "sent to set up MFA"; the API's answer for that is 403, as `errors.md` lists.
  `project.scheduled_for_deletion`: 409 `scheduled_for_deletion`, as `errors.md`
  orders it. The scenario text says "the project is not found"; I followed the
  spec's error page. `auth.missing_grant`: holds through `Decision`, though no
  session token can lack the grant today.
- **Top-level session ids.** `/api/ai_sessions/:id` has no project in the path.
  It uses `Target.in_project_of/5`, locating the project from the session (its
  `project_id`, else its workflow's, else its job's workflow's). So an unknown
  or malformed session id is 403 to every caller who can reach the route; only
  the service account would hear 404, and it can't use these routes.
- **Quota.** `Lightning.AiAssistant.Limiter.validate_quota/1` is checked last
  (after the body), on start, send and retry, answering 402 `exceeds_limit`.
- **Stale writes.** A project, session or message deleted mid-write, or a job or
  workflow changed mid-apply, answers 409 `concurrent_edit`. To get there I
  added `foreign_key_constraint/2` to `ChatSession.changeset/2` (project,
  workflow, job, user) and `ChatMessage.changeset/2` (session), which turns a
  raise into a changeset error. Existing AI tests still pass.

## AI-01 Viewer can ask the AI assistant to design or change a workflow

- Status: done
- Routes:
  - POST /api/projects/:project_id/ai_sessions (with `kind: "workflow"`)
  - POST /api/ai_sessions/:id/messages
- Status codes:
  - 201 with the session (first message `pending`, queued for the assistant)
  - 201 with the message, for a later message
  - 401 `unauthenticated` / `invalid_token` without a usable session token
  - 403 `forbidden`: another token kind; no standing; support user without
    membership; MFA unmet; unknown or malformed ids (non-superusers)
  - 404 `not_found` / 400 `invalid_parameter`: unknown / malformed project id,
    superusers only
  - 409 `scheduled_for_deletion`: project scheduled for deletion
  - 409 `concurrent_edit`: project or session deleted mid-write
  - 400 `malformed`: body not a JSON object
  - 422 `invalid`: entries `required`, `not_allowed` (kind), `too_long`,
    `not_found` (workflow_id or run/step not in the project), `invalid` (bad
    context or attach), `unknown_key`
  - 402 `exceeds_limit`: the project's AI allowance is spent
  - 501 `not_implemented`: the instance has no assistant
- Request fields: `kind` (`workflow` or `job_code`), `workflow_id` (optional for
  `workflow`: none designs a new one), `content` (1 to 10,000 chars), `context`
  (`name`, `body`, `adaptor`), `attach` (`code`, `logs`, `io`, `run_id`,
  `step_id`). A message takes `content`, `context`, `attach`.
- Response fields: session: `type`, `id`, `attributes.title`, `kind`, `job_id`,
  `workflow_id`, `message_count`, `messages[]` (`id`, `role`, `content`, `code`,
  `status`, `applied`, `inserted_at`), `inserted_at`, `updated_at`,
  `relationships`, `links.self`. Message: `type: "ai_messages"`, `id`, the same
  message attributes.
- Migrations: none
- Authorisation: `AiSessions` policy `:use_ai_assistant` (viewer and up) through
  `Target.project/3` or `Target.in_project_of/5`; session token required by the
  pipeline.
- Unsure about:
  - `kind` names. Lightning stores `workflow_template`; the spec says
    `workflow`. I map between them in `Lightning.AiAssistant.Sessions.kind/1`
    and in `create`.
  - Whether starting a session checks quota. The implementation note says the
    channel doesn't; the spec lists 402 under sending. I check on start too,
    since the first message spends allowance like any other.
  - Whether the session-only refusal is 401 `invalid_token` ("this route doesn't
    accept its kind") or 403 `forbidden` ("a token kind the route isn't open
    to"). Chose 403, matching how `/api/users` refuses a personal token.
  - The disclaimer (422 `must_accept`) is not built. Lightning stores no
    acceptance and `PATCH /api/users/:id` doesn't take `ai_disclaimer_accepted`
    yet; that belongs to the users area. Enforcing it without a way to accept
    would block every caller.

## AI-02 Viewer can ask the AI assistant about a job's code

- Status: done
- Routes:
  - POST /api/projects/:project_id/ai_sessions (with `kind: "job_code"`,
    `job_id`)
  - POST /api/ai_sessions/:id/messages
- Status codes: as AI-01. `job_id` missing is a 422 `required` entry; a job
  outside the project is a 422 `not_found` entry at `#/job_id`.
- Request fields: as AI-01, with `job_id` required. `attach.logs` and
  `attach.io` with a `run_id` or `step_id` from the project carry the logs and
  data of the run being viewed. `logs` or `io` without either is a 422
  `required` entry at `#/attach`.
- Response fields: as AI-01, `kind: "job_code"` and `job_id` set.
- Migrations: none
- Authorisation: as AI-01.
- Unsure about:
  - Where attachments live. The processor reads them from the session's `meta`
    (`message_options`, `follow_run_id`, `runtime_context`). I write them there,
    as the channel does, and also onto the message's `meta`, so a retry can send
    them again. A step's run becomes `follow_run_id`, taken from `run_steps`.
  - `attach.code: false` is accepted but not honoured: the processor always
    sends the job's code. Changing that means changing `MessageProcessor`.
  - The spec says secrets are removed from step data first. The existing
    processor does that (`Invocation.scrubbed_io_for_run`,
    `fetch_and_scrub_io_data`); I added nothing.
  - Only saved jobs. The spec's unsaved-job path
    (`create_session_for_unsaved_job`) is not exposed: a `job_id` must name a
    job in the project.

## AI-03 Editor can apply the assistant's suggested changes

- Status: partial
- Routes (not in the spec; designed in its style, as a singleton under the
  message, idempotent `PUT` like the spec's other `PUT`s):
  - PUT /api/ai_sessions/:id/messages/:message_id/application
  - DELETE /api/ai_sessions/:id/messages/:message_id/application
- Status codes:
  - PUT: 201 when it applies; 200 when already applied and the job still holds
    the code (nothing written)
  - DELETE: 204
  - 403 `forbidden`: a viewer, any role below editor, or the refusals in AI-01,
    whether or not the message exists
  - 404 `not_found`: unknown message for a permitted caller; DELETE on a message
    never applied; the job is gone
  - 400 `invalid_parameter`: malformed `message_id`, permitted caller
  - 409 `concurrent_edit`: the job changed since it was read, or the workflow
    was saved mid-write (lock version); on DELETE, the job no longer holds the
    applied code
  - 422 `invalid`: `not_allowed` at path `message_id` (not an assistant reply
    with code); `not_supported` at path `id` (not a session about a saved job)
  - 501 `not_implemented`: no assistant
- Request fields: none
- Response fields: the message resource, with `applied: {job_id, applied_at}`.
  The message's `meta.application` keeps `previous_body` and `applied_by` for
  the revert.
- Migrations: none (the application is recorded in the message's `meta`)
- Authorisation: `AiSessions` policy `:apply_ai_changes` (editor, admin, owner).
- Unsure about:
  - Workflow sessions aren't applied. Their `code` is workflow YAML, which
    Lightning only parses in the browser (`YamlFormat.V2` only serialises).
    Applying it on the server needs a YAML-to-workflow parser.
  - "Collaborators see changes as they are applied": the write goes through
    `Workflows.save_workflow/2`, which reconciles any live SharedDoc
    (`WorkflowReconciler`). A test opens a collaboration document and sees the
    job body change. Other collaborators' unsaved edits to that job's body would
    be overwritten in the doc the same way a LiveView save does.
  - "Applied changes can be reverted": DELETE restores the body from before the
    apply, only while the job still holds the applied code, otherwise 409. Chose
    refusing over overwriting someone's later edit.
  - The existing `ai_apply_lock` channel frames (register marks them a misfit)
    are not used.
  - Two writes, not one transaction: the workflow save, then the message's
    `meta`. A crash between them leaves the job changed with no record to revert
    from.

## AI-04 Viewer can retry a failed assistant message

- Status: done
- Routes:
  - POST /api/ai_sessions/:id/messages/:message_id/retries
- Status codes:
  - 201 with the message, `pending`, queued again
  - 403, 404, 400, 409 `scheduled_for_deletion`, 501 as AI-01 and AI-03
  - 409 `concurrent_edit`: the message was deleted mid-write
  - 422 `invalid` with `not_allowed` at path `message_id`: not a user message
    with status `error`
  - 402 `exceeds_limit`: allowance spent (the message stays `error`)
- Request fields: none (a body with keys is a 422 `unknown_key`)
- Response fields: the message resource
- Migrations: none
- Authorisation: `AiSessions` policy `:use_ai_assistant` (viewer and up).
- Unsure about:
  - Which message is "the failed assistant message". In Lightning the user's
    message goes to `error` when the assistant fails, and the retry takes that
    message's id. I accept only a user message in `error`.
  - "Asks again with what the message sent the first time": the message's own
    `meta` attachments and context are put back on the session before it is
    queued. Messages sent before this API (from the channel) have none in their
    meta, so they retry with the session's current ones, as today.
  - 422 for a message that isn't retryable, rather than 409: the problem is
    which message was named, and `errors.md` keeps 409 for record state codes
    that don't fit.

## AI-05 Viewer can return to earlier assistant conversations

- Status: done
- Routes:
  - GET /api/projects/:project_id/ai_sessions?job_id=:job_id
  - GET /api/projects/:project_id/ai_sessions?workflow_id=:workflow_id
  - GET /api/ai_sessions/:id
- Status codes:
  - 200
  - 400 `invalid_parameter`: neither `job_id` nor `workflow_id` (`required` at
    `job_id`), both (`exclusive` at `workflow_id`), or one not a UUID (`type`)
  - 403, 404, 400 (project id), 409 `scheduled_for_deletion`, 501 as AI-01
- Request fields: `job_id` or `workflow_id` (exactly one), `page`, `page_size`
- Response fields: list: `data[]` of sessions without `messages`, `meta`
  (`total_entries`, `total_pages`, `page_number`, `page_size`), `links` (`self`,
  `first`, `last`, `next`, `prev`). Read: the session with `messages` oldest
  first, cancelled ones left out, and top-level `links.self`.
- Migrations: none
- Authorisation: `AiSessions` policy `:access_ai_sessions` (any standing,
  support users included). Every session in the project is listed to every
  collaborator, whoever started it, which is "shared with all the project's
  collaborators".
- Unsure about:
  - A job or workflow id outside the project lists nothing rather than refusing,
    as the spec's web-app route treats `job_id` as a filter.
  - Sessions with no project left (job and workflow deleted) can't be located,
    so they read as 403 to everyone, their owner included. The channel lets the
    owner read them.
  - Newest first by `updated_at`, then id for a stable order.
  - Sessions about a job not yet saved (matched by `meta.unsaved_job.id` in the
    web-app route) are not listed by `job_id` here.

## Where I stopped

- AI-03 applies only job-code suggestions. Workflow (YAML) suggestions are
  refused with 422 `not_supported`; building that needs a server-side
  YAML-to-workflow parser.
- The disclaimer check (422 `must_accept`) is not built, for want of stored
  acceptance (users area).
- `attach.code: false` is not honoured by the processor.
- `project_mfa_enforcement_test.exs` doesn't sweep the new routes (it is a
  deliberate sample of bearer-token routes); MFA is covered in
  `ai_sessions/who_may_reach_it_test.exs` instead.
- `mix dialyzer` and `mix sobelow` were not run. `mix credo --strict` on the
  changed files is clean.

## Test run

New tests (`test/lightning_web/controllers/api/ai_sessions/`):

```
mix test test/lightning_web/controllers/api/ai_sessions
40 tests, 0 failures
```

New and existing tests near the change (the API controllers and guards,
including the route sweep, `API.md` table and token-kind table, the auth plugs,
the AI assistant context and channel, the workflow reconciler and the MFA
enforcement sweep):

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning_web/auth_test.exs test/lightning_web/plugs \
  test/lightning/ai_assistant test/lightning_web/channels/ai_assistant_channel_test.exs \
  test/lightning/collaboration/workflow_reconciler_test.exs \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs
1314 tests, 0 failures
```

The whole suite was not run.
