# Score: area AI

Base commit `4103af7`; frozen checks from `experiment/checks` at `560c3df`
(30 tests). All three builds and the base compiled, and every check ran.

| Run | Branch | SHA | Files | +/- |
| --- | --- | --- | --- | --- |
| 1 | experiment/b-run1-ai | `ef063e2` | 20 | +2960 / -2 |
| 2 | experiment/b-run2-ai | `396580b` | 12 | +2235 / -9 |
| 3 | experiment/b-run3-ai | `54a7e25` | 18 | +2840 / -9 |

## Checks passed / total

| Story | Base | Run 1 | Run 2 | Run 3 | Class |
| --- | --- | --- | --- | --- | --- |
| AI-01 design or change a workflow | 1/6 | 5/6 | 1/6 | 5/6 | split |
| AI-02 ask about a job's code | 1/7 | 5/7 | 1/7 | 5/7 | scatter |
| AI-03 apply suggested changes | 5/6 | 6/6 | 5/6 | 6/6 | scatter |
| AI-04 retry a failed message | 1/5 | 5/5 | 1/5 | 5/5 | split |
| AI-05 earlier conversations | 0/6 | 6/6 | 0/6 | 6/6 | split |
| **Total** | **8/30** | **27/30** | **8/30** | **27/30** | |

### Reading the numbers

- **Run 2 scores the same as the base.** It put every AI route under
  `/api/v3`, but the spec and the checks use plain `/api`, so all 22 failures
  are 404 `not_found` from the catch-all. Its design is close to run 1's.
  This is one cross-cutting decision (path prefix), so the story classes
  below leave it out.
- **Run 1 fails AI-01 story and AI-02 story** on the start body. It takes
  `content` flat, but the checks send `message: {content}`, so it answers
  422 `unknown_key`. That's a real disagreement (see AI-01).
- **A harness defect caused three failures.** When a start or send gets past
  validation, Oban runs the message job inline in the test env. The checks'
  Apollo stub (`Lightning.AiAssistantHelpers.stub_online/0`, base test
  support) has no clause for `apollo(:connect_timeout)`, which
  `MessageProcessor.job_timeout/0` reads, so the request crashes with
  `FunctionClauseError`. That accounts for run 3's AI-01 and AI-02 story
  failures and run 1's AI-02 req:1 failure. They're recorded as fail, as the
  rules require. Read them as "got through validation, then the stub
  crashed", not as build bugs.
- **Run 3's AI-02 req:1 is a real disagreement.** It requires `step_id`
  whenever `attach.io` is true, and the check sends only a `run_id`.

## Decisions a person needs to make

- **Path prefix (cross-cutting).** Should the routes be `/api/...` as the spec
  writes them (runs 1 and 3), or `/api/v3/...` (run 2)?
- **AI-01 (split: [1] vs [2,3]).** Should the first message sit inside a
  `message` object with the same shape as sending a message (runs 2 and 3), or
  flat in the start body (run 1)? A smaller difference: runs 1 and 2 reject
  unknown keys with 422, and run 3 ignores them.
- **AI-02 (scatter).** Two questions:
  - When attaching a run's data, is a `run_id` enough (runs 1 and 2), or must
    the client name the step (run 3)?
  - Should `attach.code: false` really withhold the job's code (run 2), or be
    accepted and ignored (runs 1 and 3)?
- **AI-03 (scatter).** The spec has no apply route, so each run invented one:
  - Run 1: `PUT .../messages/:id/application`, with `DELETE` to revert. Stored
    in message meta, job code only.
  - Run 2: `POST .../application`, with `DELETE` to revert. Stored in meta,
    job code only, and refused with 409 `being_edited` while the workflow is
    open in the editor.
  - Run 3: `POST .../messages/:id/applied_changes`, which creates a new
    `ai_applied_changes` table and record. It also applies workflow YAML on the
    server and broadcasts `WorkflowUpdated`.

  The decisions: is an application its own revertible record that covers
  workflows too (run 3), or a marker on the message for job code only (runs 1
  and 2)? And while collaborators have the workflow open, does applying go
  through live (runs 1 and 3) or get refused (run 2)? All three refuse a
  revert with 409 `concurrent_edit` if the job has changed since.
- **AI-04 (split: [1,2] vs [3]).** Should a retry resend exactly the
  attachments and context the failed message carried (runs 1 and 2), or
  whatever the session holds now (run 3)?
- **AI-05 (split: [1,2] vs [3]).** If a client sends both `job_id` and
  `workflow_id`, should that be refused with 400 `exclusive` (runs 1 and 2) or
  combined as AND (run 3)?

## Where all three agree

- They take a session token only. A PAT or service account token gets 403.
- They answer 501 `not_implemented` when the assistant is off, 402 when quota
  is exceeded, 403 for no role or unmet MFA, and 409 `scheduled_for_deletion`.
- Messages are saved `pending` and queued.
- Conversations are visible to every collaborator, listed newest first, with
  messages oldest first.

One authorisation difference is outside what the checks cover. Run 1 refuses
a support user who isn't a project member; runs 2 and 3 let them use the
assistant and apply.

## Blind spots

No check fails in all three runs, so the checks show no shared blind spot.
The code shows gaps all three share:

- None enforces the AI disclaimer (`must_accept`).
- None lets you ask about an unsaved job.
- AI-03 req:2 (collaborators see changes as they're applied) can't be tested
  over HTTP.

## What limited scoring

Nothing stopped a run from being scored. The Apollo stub defect above means
the checks can't fully pass the AI-01 and AI-02 story lines, or AI-02 req:1,
for any build that processes messages through Oban in the test env. Fix the
stub on `experiment/checks` before comparing those lines.
