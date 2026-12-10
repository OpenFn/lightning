# Decisions: area AI (using the AI assistant)

Built against OpenFn/lightning-api-spec at `cd7628a`, page
`spec/ai-assistant.md`, from Lightning base `4103af7`.

Choices that apply to every story below:

- **Routes live under `/api/v3`, not `/api`.** The spec writes
  `/api/projects/:project_id/ai_sessions` and `/api/ai_sessions/...`. The repo's
  rules (`.claude/rules/api.md`) freeze `/api` as v2 and put every new shape
  under `/api/v3`, and recent commits map spec routes the same way (for example
  `GET /api/v3/projects/:project_id/workflows`). The paths are otherwise the
  spec's.
- **Session token only.** The spec says the `/api/ai_sessions` routes take only
  a session token. Lightning's `PersonOrServiceAccountAuth` plug already reads
  the web app's session cookie on the v3 pipeline; I made it mark the conn
  `session_token?: true` and the controller refuses anything else with 403
  `forbidden` (errors.md: "403 forbidden ... to a token kind the route isn't
  open to"). Options seen: 401 `invalid_token` ("this route doesn't accept its
  kind") or 403. Chose 403 because the caller is authenticated, and the sentinel
  sweep already treats person-only routes that way.
- **Feature off (`instance.feature_off`).** When `AiAssistant.enabled?/0` is
  false (no Apollo endpoint or key), every route answers 501 `not_implemented`,
  after the token-kind check and before permission. Options: 404 (route not
  offered), 403, 501. 501 is the code errors.md defines for "not available on
  this instance"; it leaks nothing about projects.
- **Policy.** New `Lightning.Policies.AiAssistant` with two actions:
  `:use_ai_assistant` (any standing in the project: viewer and up, or support
  access) and `:apply_ai_changes` (editor, admin, owner, or support access with
  no row, matching `ProjectUsers`' `:edit_workflow`). The token grant is
  `projects:write`, which a person always holds; it is moot in practice because
  only session tokens get past the controller's first plug.
- **Cross-cutting scenarios.** `role.none`: 403 `forbidden` (the API's form of
  "not found", per errors.md order of checks). `auth.mfa_missing`: 403
  `forbidden` via `Decision` (the API can't redirect to MFA setup).
  `project.scheduled_for_deletion`: 409 `scheduled_for_deletion`, following
  errors.md rather than the feature map's "not found", since the spec is the
  source of truth for the API. `auth.missing_grant`: any non-session token
  (personal access token, service account, repo connection) is 403 `forbidden`
  whatever grants it holds.
- **Top-level session ids.** `/api/v3/ai_sessions/:id` has the instance as its
  parent, so I used `Target.in_project_of/5` as jobs and runs do: only the
  service account (which can never reach these routes) would hear 404 or 400;
  every person hears 403 for an unknown or malformed session id. A message id
  under a session the caller may reach is 404 or 400 as usual.
- **Disclaimer (`must_accept`).** Not built. Lightning doesn't store acceptance
  (spec register: Planned), and storing it belongs to the account/users area.
- **Body shape.** v3 resource documents:
  `{"data": {"type": "ai_sessions" | "ai_messages", "attributes": {...}}}`, read
  with `Request.document/3`. Responses are `ai_sessions` and `ai_messages`
  resource objects.

## AI-01 Viewer can ask the AI assistant to design or change a workflow

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/ai_sessions
  - POST /api/v3/ai_sessions/:id/messages
- Status codes:
  - 201 with the session (start) or the message (send), message `pending`
  - 403 `forbidden`: not a member, MFA not met, or not a session token
  - 409 `scheduled_for_deletion`: project scheduled for deletion
  - 400 `invalid_parameter`/404 `not_found`: project id, to superusers only
    (from `Target.project/3`)
  - 400 `malformed`: body not a JSON object
  - 422 `invalid`: entries `required`, `not_allowed` (`kind`, or
    `job_id`/`workflow_id` with the wrong kind), `not_found` (a `workflow_id`,
    `step_id` or `run_id` not in the project), `too_long` (content over 10,000),
    `type`, `unknown_key`
  - 402 `exceeds_limit`: project used its AI allowance
    (`Limiter.validate_quota/1`)
  - 501 `not_implemented`: instance has no assistant
- Request fields: start: `kind` (`workflow`), `workflow_id` (optional; left out
  to design a new workflow), `message` {`content`, `context`, `attach`}. Send:
  `content`, `context` {`name`, `body`, `adaptor`}, `attach` {`code`, `logs`,
  `io`, `step_id`, `run_id`}.
- Response fields: session `title`, `kind`, `job_id`, `workflow_id`,
  `message_count`, `messages` [`id`, `role`, `content`, `code`, `status`,
  `application`, `inserted_at`], `inserted_at`, `updated_at`, `links.self`.
- Migrations: none. Sessions use `ai_chat_sessions` as `workflow_template`; what
  a message sent is kept in `ai_chat_messages.meta["request"]`.
- Authorisation: `{:ai_assistant, :use_ai_assistant}` (any standing, viewers
  included) through `AuthorizeAction` then `Target.project/3` /
  `Target.in_project_of/5`; session token required.
- Unsure about:
  - Kind names: the spec says `workflow`, Lightning stores `workflow_template`.
    API says `workflow`, mapped in `Conversations`.
  - Quota on the first message: spec notes the app doesn't check it. I check it
    on start too, as the spec's "Limits" intent reads.
  - Whether the first message's fields sit flat in `attributes` or in a
    `message` object. Chose a `message` object, so send and start share one
    shape.

## AI-02 Viewer can ask the AI assistant about a job's code

- Status: done
- Routes:
  - POST /api/v3/projects/:project_id/ai_sessions (`kind: job_code`)
  - POST /api/v3/ai_sessions/:id/messages
- Status codes: as AI-01; a `job_id` not in the project (or missing) is a 422
  entry `not_found` (`required`).
- Request fields: `kind` `job_code`, `job_id` (required, a saved job in the
  project), `message`. `attach.logs`/`attach.io` with `run_id` or `step_id`
  include the run's logs and the step's input/output; `attach.code` sends the
  job's code (from `context.body` if given, else the saved job).
- Response fields: as AI-01, `kind: job_code`, `job_id` set.
- Migrations: none.
- Authorisation: as AI-01.
- Unsure about:
  - "Nothing is sent that wasn't asked for": the processor always sends the
    session's expression, so with `attach.code` false I send an empty job body
    via `meta.runtime_context`. Logs and io are off unless asked.
  - `logs`/`io` without a `step_id` or `run_id` is a 422 `required` at
    `attach/run_id`.
  - Unsaved jobs (only in the editor's Y.Doc) aren't supported: `job_id` must be
    saved. The app's unsaved-job sessions sit in no project and the API treats
    them as missing.
  - Attachments are stored per message (spec) but `MessageProcessor` reads them
    from the session's meta, so the session's meta is rewritten from the message
    before it's queued.

## AI-03 Editor can apply the assistant's suggested changes

- Status: partial
- Routes:
  - POST /api/v3/ai_sessions/:id/messages/:message_id/application (apply)
  - DELETE /api/v3/ai_sessions/:id/messages/:message_id/application (revert)
- Status codes:
  - 201 apply, 200 revert, with the message and its `application`
  - 403 `forbidden`: viewer, not a member, MFA not met, not a session token
  - 404/400 for the message id, to a permitted caller
  - 409 `being_edited`: workflow open in the editor (Presence)
  - 409 `concurrent_edit`: revert after the job's code changed since applying
  - 422 `invalid` entries at `path: message_id`: `not_supported` (no code, or a
    workflow chat), `unchanged` (already applied), `not_allowed` (revert of
    something not applied)
  - 501 `not_implemented`: feature off
- Request fields: none.
- Response fields: message with `application` {`applied_at`, `applied_by`,
  `reverted_at`} or null.
- Migrations: none; the application is kept in the message's
  `meta["application"]` with the job's previous body.
- Authorisation: `{:ai_assistant, :apply_ai_changes}`: editor and up, or support
  access with no row.
- Unsure about:
  - The spec has no route for this (the app's `ai_apply_lock` is listed as a
    live-connection Misfit). I designed a singleton sub-resource `application`
    per message, so apply is POST and revert is DELETE.
  - Applying is through `Workflows.save_workflow/2` (lock_version bump,
    snapshot, audit, `WorkflowUpdated` event), not a bare job update.
  - "Collaborators see changes as they are applied": not met live. The API
    refuses with 409 `being_edited` while anyone has the workflow open, as
    `PATCH` on a workflow does, so the Y.Doc isn't overwritten. Collaborators
    see the change when they next open the workflow. Live application belongs to
    the realtime surface the spec hasn't specified.
  - Workflow chats suggest YAML for the whole workflow. Lightning has no
    server-side YAML-to-workflow apply, so these answer `not_supported`.
    Unfinished.
  - Revert is refused with 409 when the job changed since, rather than
    overwriting someone's later edit.

## AI-04 Viewer can retry a failed assistant message

- Status: done
- Routes:
  - POST /api/v3/ai_sessions/:id/messages/:message_id/retries
- Status codes: 201 with the message `pending`; 403 as AI-01; 404/400 for the
  message id; 422 `invalid` with `not_allowed` at `path: message_id` for a
  message that isn't a failed user message; 402 `exceeds_limit`; 501.
- Request fields: none.
- Response fields: the message.
- Migrations: none.
- Authorisation: `{:ai_assistant, :use_ai_assistant}`.
- Unsure about:
  - Which messages are retryable: chose a user message with status `error` (the
    one that failed). The spec says "a failed message"; the app's function
    accepts any.
  - The spec says retry sends "what the message sent the first time": the
    session's attachments are restored from the message's stored `request`
    before re-queuing.
  - Refusal code for a non-failed message: 422 with a path entry, rather than
    409 (which errors.md keeps for the URL's record state of deletion/edits).

## AI-05 Viewer can return to earlier assistant conversations

- Status: done
- Routes:
  - GET /api/v3/projects/:project_id/ai_sessions?job_id=… | ?workflow_id=…
  - GET /api/v3/ai_sessions/:id
- Status codes: 200; 403 as AI-01; 400 `invalid_parameter` for a missing filter
  (`required` at `parameter: job_id`), both filters (`exclusive`), or a non-UUID
  filter; 409 scheduled for deletion; 501.
- Request fields: `job_id` or `workflow_id`, `page`, `page_size`.
- Response fields: list of sessions without `messages`, `meta` (`total_entries`,
  ...), `links` (paging, keeping the filter). Get: the session with its messages
  oldest first, cancelled ones left out.
- Migrations: none.
- Authorisation: `{:ai_assistant, :use_ai_assistant}`; every collaborator sees
  every chat in the project, whoever started it.
- Unsure about:
  - A session's project: Lightning sets `project_id` on workflow sessions and on
    job sessions made from a saved job, but not always. I read it from the
    session, else its workflow, else its job's workflow.
  - Both filters at once: refused (`exclusive`). The spec says "Send `job_id` or
    `workflow_id`".
  - Listing with no filter: refused as `required`, following the spec's "Send
    `job_id` or `workflow_id`".
  - Deleted (`is_deleted`) sessions are hidden and count as missing.

## Where I stopped

- AI-03 is partial: workflow-kind suggestions can't be applied (no server-side
  YAML apply), and collaborators don't see applied changes live; the route
  refuses while the workflow is open instead.
- The disclaimer check (`must_accept`) isn't built; acceptance isn't stored.
- No stale-write test (`RaceHelpers.after_first_query/4`) for the new write
  routes, which `.claude/rules/api-tests.md` asks for. Apply and revert do
  answer 409 `concurrent_edit` when the job changed between apply and revert.
- Tests assert key fields and codes rather than whole bodies with
  `assert_problem/4` as the test rules prefer.
- `project_mfa_enforcement_test.exs` doesn't sweep the new routes; MFA is
  covered by one test in the new refusals file.

## Test run

- `mix test test/lightning_web/controllers/api/v3/ai_sessions/`: 30 tests, 0
  failures.
- `mix test test/lightning_web/api test/lightning_web/controllers/api test/lightning/ai_assistant test/lightning/policies test/lightning_web/plugs`
  (the new tests plus the API guards, every API controller test, the AI
  assistant context, policies and plugs): 1258 tests, 0 failures.
- Before teaching `sentinel_sweep_test.exs` that these routes refuse a personal
  token, two of its tests failed on the new routes (403 where the sweep expected
  400 for a member); the sweep now expects 403 for them.
- `mix credo --strict` on the new files: no issues. `MIX_ENV=test mix compile`
  with warnings as errors: clean.
