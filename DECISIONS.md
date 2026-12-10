# Decisions: area AI (using the AI assistant)

Built on `experiment/b-run3-ai` from `4103af7`, against the API spec at
`cd7628a` (`spec/ai-assistant.md`, `spec/conventions.md`, `spec/errors.md`,
`notes/register.md`).

Choices that apply to every story below:

- **Version.** The spec names the routes under `/api` (`/api/ai_sessions`,
  `/api/projects/:project_id/ai_sessions`), so they are there, not under
  `/api/v3`, although their bodies are resource documents (`data`, `attributes`,
  `links`). The repo's rule is that a new shape goes under v3, but the job brief
  says to build the spec's route as written, and these are new endpoints, which
  v2 may gain. I chose the spec.
- **Token kind.** The spec says these routes take only a session token. The
  session token exists (`LightningWeb.SessionToken`), and
  `PersonOrServiceAccountAuth` now marks a request that authenticated with it
  (`conn.assigns.session_token?`). Any other kind (personal access token,
  service account, repo connection) gets 403 `forbidden`, which `errors.md`
  lists for "a token kind the route isn't open to". This is how
  `auth.missing_grant` applies: no bearer token holds what these routes need. It
  is checked right after authentication, before scope and permission.
- **Feature off.** `instance.feature_off` ("the assistant is not offered") is
  501 `not_implemented` on every AI route when `AiAssistant.enabled?/0` is false
  (no Apollo endpoint or key). It is checked after the token kind and before
  permission, since it says nothing about any project.
- **Permission.** No new policy. Reading, starting, sending and retrying use
  `{:project_users, :access_project}` (any member, viewers included, support
  users where the project allows it, MFA where the project requires it).
  Applying and reverting use `{:project_users, :edit_workflow}` (editor and
  above). `Decision.project/4` supplies MFA and scheduled deletion.
- **Who hears 404.** A session at `/api/ai_sessions/:id` is a top-level record
  whose project comes from the record, so it goes through
  `Target.in_project_of/5`. Only the service account may learn which records
  exist, and it is refused these routes, so in practice every caller hears 403
  for an unknown or malformed session id. A message or applied change inside a
  session the caller may reach is 404 when unknown.
- **Cross-cutting.** `role.none` is 403 `forbidden` (the "not found" of the
  feature map), `auth.mfa_missing` is 403 `forbidden`, and
  `project.scheduled_for_deletion` is 409 `scheduled_for_deletion`, as
  `errors.md` orders them. The feature map says "project is not found" for both;
  the spec's error rules win here.
- **Kinds.** The API's `kind` is `job_code` or `workflow`; Lightning stores
  `job_code` and `workflow_template`. `Conversations.kind/1` maps between them.
- **Attachments.** Attachments live in the session's `meta`, as they do for the
  web app today, so each message replaces the last one's. The spec wants them
  per message. I kept the existing storage, since the message processor reads
  them from there; moving them is a processor change.
- **Disclaimer.** `must_accept` is not built: Lightning does not store the
  disclaimer's acceptance anywhere yet (the register calls it Planned), so there
  is nothing to check.

## AI-01 Viewer can ask the AI assistant to design or change a workflow

- Status: done
- Routes:
  - POST /api/projects/:project_id/ai_sessions
  - POST /api/ai_sessions/:id/messages
- Status codes: 201 with the session (first message saved and queued) or the
  message; 403 `forbidden` for a non-session token, no standing, unmet MFA; 501
  `not_implemented` with the assistant off; 409 `scheduled_for_deletion` for a
  project scheduled for deletion; 422 `invalid` for the body (`required`,
  `invalid`, `type`, `too_long`, `not_found` entries); 402 `exceeds_limit` over
  the project's AI allowance (any other limiter reason maps through
  `Codes.for_limiter/1`).
- Request fields: start: `kind` (`workflow`), optional `workflow_id` (a workflow
  in the project; left out, the assistant designs a new one), `message`
  (`content`, `context`, `attach`). Message: `content` (1 to 10,000 characters,
  not blank), `context` (`name`, `body`, `adaptor`), `attach` (`code`, `logs`,
  `io`, `run_id`, `step_id`).
- Response fields: session: `type` `ai_sessions`, `id`, `attributes` (`title`,
  `kind`, `job_id`, `workflow_id`, `message_count`, `messages`, `inserted_at`,
  `updated_at`), `relationships` (empty), `links.self`. Message: `type`
  `ai_messages`, `id`, `attributes` (`role`, `content`, `code`, `status`,
  `inserted_at`), `links.self` (the session).
- Migrations: none for this story.
- Authorisation: session token only; `{:project_users, :access_project}` on the
  path's project (start) or the session's project (message).
- Unsure about:
  - Whether a new-workflow session needs `workflow_id`. The spec says "send
    `job_id` or `workflow_id`", but designing a new workflow has none. Chose:
    optional for `workflow`.
  - Whether starting a session checks the AI allowance. Today the first message
    is free; the spec's implementation note lists that as a difference, so I
    check the limit on start too.
  - Unknown body keys. The spec says a route "can" refuse them; I ignore them.

## AI-02 Viewer can ask the AI assistant about a job's code

- Status: done
- Routes:
  - POST /api/projects/:project_id/ai_sessions (`kind: job_code`)
  - POST /api/ai_sessions/:id/messages
- Status codes: as AI-01. A `run_id` or `step_id` from another project, or not a
  UUID, is 422 with a `not_found` entry; `logs: true` without `run_id`, or
  `io: true` without `step_id`, is 422 with a `required` entry.
- Request fields: `kind` `job_code`, `job_id` (required, a saved job in the
  project), `message.content`, `message.context` (the editor's unsaved job:
  `name`, `body`, `adaptor`), `message.attach` (`logs` with `run_id`, `io` with
  `step_id`, `code`).
- Response fields: as AI-01.
- Migrations: none.
- Authorisation: as AI-01.
- Unsure about:
  - "Can include the logs and data of the run being viewed": `attach.logs` +
    `run_id` becomes the session's `follow_run_id` and `message_options.log`;
    `attach.io` + `step_id` becomes `message_options.attach_io_data`. The
    processor already scrubs secrets from step data.
  - `attach.code` defaults to false in the spec, but the processor always sends
    the job's code with a job question. I store the flag
    (`message_options.attach_code`) but did not change the processor, so code is
    still sent when not asked for. Flagged as a gap.
  - Sessions about a job not saved yet (the web app's `unsaved_job` path) are
    not offered: `job_id` must name a saved job. The API has no Y.Doc to read an
    unsaved job from, and `context` covers the editor's text.
  - `context` is stored as the session's `runtime_context`, which the web app
    only lets an editor set. Here a viewer may send it, since it only shapes the
    question and is never written to the job.

## AI-03 Editor can apply the assistant's suggested changes

- Status: done
- Routes:
  - POST /api/ai_sessions/:id/messages/:message_id/applied_changes
  - DELETE /api/ai_sessions/:id/applied_changes/:applied_change_id
- Status codes: 201 with the applied change; 200 with it on revert
  (`reverted_at` set); 403 `forbidden` for a viewer, a non-session token, no
  standing or unmet MFA; 404 `not_found` for a message or applied change not in
  the session; 400 `invalid_parameter` for a malformed `message_id` or
  `applied_change_id`; 422 `invalid` with a `not_supported` entry at path
  `message_id` for a message with no code (a user message, or no suggestion),
  with an `invalid` entry when workflow YAML can't be applied (detail says why),
  with an `unchanged` entry for a change already reverted; 409 `concurrent_edit`
  when the job's body or the workflow (`lock_version`) has changed since the
  change was applied, or it is gone.
- Request fields: none.
- Response fields: `type` `ai_applied_changes`, `id`, `attributes`
  (`message_id`, `job_id`, `workflow_id`, `created_workflow`, `previous_body`,
  `applied_body`, `reverted_at`, `inserted_at`), `links.self`.
- Migrations: new table `ai_assistant_applications` (`id`, `chat_session_id`,
  `chat_message_id`, `user_id`, `job_id`, `workflow_id`, `previous_body`,
  `applied_body`, `previous_state` map, `created_workflow`,
  `applied_lock_version`, `reverted_at`, timestamps).
- Authorisation: session token only; `{:project_users, :edit_workflow}` on the
  session's project.
- Unsure about:
  - The spec has no route for this (the register files the editor's apply lock
    under live connections). I designed `applied_changes` as a sub-resource of
    the message, and reverting as deleting it, in the spec's noun style
    (`retries`). An alternative was `PATCH` on the job or workflow routes with
    the code; that loses the record needed to revert.
  - What "apply" means. In a `job_code` session the code is the job's new body.
    In a workflow session it is the assistant's v1 workflow YAML, which I read
    server-side (`Lightning.AiAssistant.WorkflowSpec`, a port of the browser's
    `assets/js/yaml/v1.ts` limited to jobs, webhook and cron triggers, and
    edges). It replaces the session's workflow, keeping jobs and triggers whose
    `id` the YAML repeats, or creates a new workflow (unique name) when the
    session has none, and the session then names it.
  - "Applied changes can be reverted": a revert puts back the job body or the
    workflow state recorded at apply time, or soft-deletes a workflow the
    suggestion created. It refuses with 409 if anything changed since, rather
    than overwriting someone's later edits.
  - "Collaborators see changes as they are applied": every apply and revert goes
    through `Workflows.save_workflow/3`, which reconciles the change into any
    live collaborative document (`WorkflowReconciler`) and broadcasts
    `WorkflowUpdated` on the project's workflow events. The test checks the
    broadcast; the Y.Doc reconciliation is the existing save path's and is not
    tested again here. The workflow API refuses a workflow open in the editor
    (409 `being_edited`); applying deliberately does not, since being seen live
    by collaborators is the point.
  - Revert of a workflow change restores jobs, triggers and edges but not
    positions, webhook paths or job credentials removed by the suggestion (kept
    credentials stay, as jobs keep their ids).

## AI-04 Viewer can retry a failed assistant message

- Status: done
- Routes:
  - POST /api/ai_sessions/:id/messages/:message_id/retries
- Status codes: 201 with the message, set back to `pending` and queued; 403 as
  above; 404 `not_found` for a message not in the session; 400
  `invalid_parameter` for a malformed `message_id`; 422 `invalid` with a
  `not_allowed` entry at path `message_id` when the message hasn't failed (not a
  user message in `error`); 402 `exceeds_limit` over the allowance.
- Request fields: none.
- Response fields: the message, as AI-01.
- Migrations: none.
- Authorisation: session token only; `{:project_users, :access_project}`.
- Unsure about:
  - Which message is retried. Lightning marks the user's message `error` when
    the answer fails, so that is the retryable one. The story says "failed
    assistant message"; I read it as the exchange that failed.
  - The spec says a retry "asks again with what the message sent the first
    time". Attachments live on the session, so a retry sends the session's
    current ones, as today.
  - Whether a non-failed message is 409 or 422. There is no body, but the
    problem is the path's message, not the session record; I chose 422 with a
    `path` entry.

## AI-05 Viewer can return to earlier assistant conversations

- Status: done
- Routes:
  - GET /api/projects/:project_id/ai_sessions?job_id=:job_id
  - GET /api/projects/:project_id/ai_sessions?workflow_id=:workflow_id
  - GET /api/ai_sessions/:id
- Status codes: 200; 403 as above; 409 `scheduled_for_deletion` for the project;
  400 `invalid_parameter` when neither `job_id` nor `workflow_id` is sent
  (`required`) or one isn't a UUID (`type`).
- Request fields: `job_id` or `workflow_id`, `page`, `page_size`.
- Response fields: list: `data` (sessions without `messages`), `meta`
  (`total_entries`, `total_pages`, `page_number`, `page_size`), `links`. Read:
  the session with `messages` oldest first, cancelled ones left out.
- Migrations: none.
- Authorisation: session token only; `{:project_users, :access_project}`.
- Unsure about:
  - "Conversations are shared with all the project's collaborators": every
    member reads and lists every session in the project, whoever started it. The
    web app's channel keeps a session with no job, workflow or project left to
    its owner; here such a session has no project, so it is unreachable.
  - A session belongs to its own `project_id`, or its workflow's or job's
    project when it has none.
  - Newest first by `updated_at`, ties by id. `meta` is included although the
    conventions page lists it only for runs, work orders and log lines.

## Where I stopped

All five stories are built and tested. What is not done:

- `must_accept` (disclaimer within 24 hours) is not checked: Lightning stores no
  acceptance yet.
- `attach.code: false` does not stop the job's code being sent; the processor
  always sends it.
- Attachments are per session, not per message, and a retry uses the session's
  current ones.
- Stale writes: sending a message to a session deleted mid-request was a 500 (a
  foreign-key error); it is now 409 `concurrent_edit`, with a
  `RaceHelpers.after_first_query/4` test. Retrying a message deleted mid-request
  is rescued the same way, but untested: nothing in that request queries the
  database between reading the message and writing it in the request's own
  process (Ecto runs the preloads in tasks), so the hook has nowhere to fire.
  Starting a session in a project deleted mid-request has no stale-write test.
  Apply and revert are covered by their changed-since tests and by
  `save_workflow/3`'s own `concurrent_edit`.
- No `/api/v3` copy of the routes, and no `codes_test` changes (no new codes).
- The project-wide MFA sweep (`project_mfa_enforcement_test.exs`) does not list
  the new routes; the refusals test covers unmet MFA for them.
- `GET /api/instance`'s `ai_assistant` and the project's `limits` (named by the
  spec page) belong to other areas and were not built.

## Test run

New tests:

```
mix test test/lightning_web/controllers/api/ai_sessions/
33 tests, 0 failures
```

Nearby existing tests (API controllers, API modules and guards, plugs, AI
context and channel, auth, MFA enforcement, session token, workflows context),
on the final code:

```
mix test test/lightning_web/controllers/api/ test/lightning_web/api/ \
  test/lightning_web/plugs/ test/lightning/ai_assistant/ \
  test/lightning_web/channels/ai_assistant_channel_test.exs \
  test/lightning_web/auth_test.exs \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning_web/session_token_test.exs test/lightning/workflows_test.exs
1420 tests, 0 failures
```

The first run of that set had 1 failure, `Lightning.AiAssistantTest`
"query_global_stream/3 uses workflow_yaml even on job step pages with a job_code
attachment". It passed in three runs of its file alone and in a second run of
the whole set, so I take it as flaky; it touches no code I changed.
