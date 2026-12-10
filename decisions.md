# Every split and scatter, as a decision

From the per-area scorers' reading of each build's DECISIONS.md and diff. Arm B is runs 1 to 3 with the spec; arm A is runs 1 to 5 without it.

## ACCESS

- **ACCESS-01** (split): When first setup is closed, should a tokenless POST /api/users answer 501 not_implemented or 401 unauthenticated? Run 1 says 501; runs 2 and 3 say 401 (the frozen check expects 401). Second, smaller call: must the first superuser accept the terms? Run 1 yes, runs 2 and 3 no.
- **ACCESS-02** (split): When sign-up is off, should a visitor's POST /api/users answer 501 not_implemented or 401 unauthenticated? Run 1 says 501; runs 2 and 3 say 401 (the frozen check expects 401).
- **ACCESS-03** (scatter): Two calls. (a) A resend request with neither a session nor an email: 422 (the body is missing a field) or 401 (no one to send to)? Runs 1 and 3 say 422, run 2 says 401. (b) May a person locked out pending confirmation use their session to confirm an email change or credential transfer, or only their own account? Run 1 says account only; runs 2 and 3 allow all three.
- **ACCESS-05** (split): Should sign_in_providers list every configured identity provider (read from the stored config), or only providers whose handler has already been loaded? Run 3 reads the stored config; runs 1 and 2 read the handler cache, which in practice hides a newly configured provider until someone uses it.
- **ACCESS-06** (split): Should a password-reset request with no email (or unknown keys) be refused with 422, or answered 202 like every other request? Runs 1 and 3 refuse; run 2 answers 202. Related: should accounts that can't sign in still get a reset email? Run 2 says no; runs 1 and 3 send it.

## PROFILE

- **PROFILE-01** (scatter): Should a person's self-edits live on PATCH /me or on PATCH /users/:own_id, and under v3 (JSON:API) or v2 (flat)? Run 1 says /api/v3/me, run 2 /api/v3/users/:id, run 3 /api/users/:id.
- **PROFILE-02** (scatter): Where should an unconfirmed account correct its address, and does the API need its own PUT /confirmations/:token? Run 1 adds /me/email_corrections, run 2 /email_corrections, run 3 folds it into POST /confirmations and skips the PUT.
- **PROFILE-03** (scatter): Is a password change protected by current_password (story), a stepped-up session (spec), or both? Run 1: current_password only. Runs 2 and 3: both. None follows the spec's step-up-only reading.
- **PROFILE-04** (split): Do v3 action-style routes such as PUT /me/mfa take JSON:API resource documents or the spec's flat objects? Runs 1 and 2 say JSON:API, run 3 flat (and v2).
- **PROFILE-05** (split): Same area-wide question as PROFILE-04: v3 JSON:API or v2 flat? Behaviour agrees.
- **PROFILE-06** (scatter): What does regenerating backup codes answer when MFA is off? Runs 1 and 3 say 404 not_found, run 2 403 forbidden.
- **PROFILE-07** (scatter): Is turning off MFA idempotent? Run 1 says no (404 when already off), runs 2 and 3 yes (204).
- **PROFILE-08** (split): Same area-wide prefix question; run 3 also adds a second token list under v2.
- **PROFILE-09** (split): Same area-wide prefix question; behaviour agrees.
- **PROFILE-10** (scatter): Where does the GitHub connect URL come from: a per-user /me/github_connection route (run 1) or the public instance document (runs 2 and 3), and is /instance v3 (run 2) or v2 (run 3)?
- **PROFILE-11** (split): Same area-wide prefix question; behaviour agrees.
- **PROFILE-12** (scatter): Same as PROFILE-01: PATCH /me vs PATCH /users/:own_id, and v3 vs v2. Also: should new account-page fields appear on the existing GET /api/v3/me? Runs 1 and 2 yes, run 3 no.
- **PROFILE-13** (scatter): Is self-deletion DELETE /me or DELETE /users/:own_id, and is a superuser refused with 403 forbidden (run 1) or 422 not_allowed (runs 2 and 3)?

## ADMIN

- **ADMIN-01** (split): Should a superuser's personal access token reach /api/users (list, search), and should the list take a free-text `q`? Runs 1 and 3 say yes to both, run 2 no to both.
- **ADMIN-02** (split): Should a superuser's personal access token be able to create users over the API? Runs 1 and 3 say yes, run 2 no (service account only).
- **ADMIN-03** (scatter): Who may edit users (superuser token or service account only: runs 1, 3 vs 2), and should PATCH /api/users/:id accept `disabled`? Run 1 says yes, runs 2 and 3 no.
- **ADMIN-04** (split): Can a superuser's personal token schedule and cancel user deletion? Runs 1 and 3 say yes, run 2 no.
- **ADMIN-07** (split): Should superuser access to any project be a change to the shared project-role rule (app and API move together, runs 1 and 2) or a separate API-side admin action that also allows reading the project (run 3)?
- **ADMIN-08** (split): Should the API offer 'carry out the deletion now'? Run 1 says yes, as a separate POST /projects/:id/purges that only acts on an already-scheduled project; runs 2 and 3 say no, following the spec's misfits page.
- **ADMIN-09** (split): Same question as ADMIN-07 for collections: widen the shared collection rule (runs 1, 2) or add an admin-only action (run 3)? Secondary: should deleting a collection be audited (runs 2, 3 yes; run 1 no)?
- **ADMIN-10** (split): The spec has no route for testing a provider before saving: which URL and response should it be? Runs 1 and 3: /auth_provider/tests returning the settings as they'd be saved; run 2: /auth_provider/connection_tests returning the discovered endpoints.
- **ADMIN-12** (scatter): The spec has no route for this. Which URL (adaptor_refreshes, adaptors/refreshes or adaptor_catalogue/refreshes) and should the 202 carry a body?
- **ADMIN-13** (scatter): Which URL should adaptor maintenance live under? Each run picked a different one; a shared maintenance namespace would settle ADMIN-12, 13 and 16 together.
- **ADMIN-14** (scatter): Are inserted_after / inserted_before inclusive or exclusive, and does each entry carry empty relationships/links and the list a meta block? All three answered differently.
- **ADMIN-16** (scatter): Where should usage-metrics status live, and should it reveal the instance's tracking ids? Runs 1 and 2 expose them, run 3 doesn't; all three URLs differ.

## PROJECT

- **PROJECT-05** (scatter): Should the project resource carry the new settings (allow_support_access, concurrency, retention periods, parent_id)? Run 3 says yes on every project response, run 1 only on responses from the settings routes, run 2 not yet.
- **PROJECT-06** (split): Is run concurrency set through PUT /api/projects/:id or its own /concurrency route? Runs 2 and 3 say the project PUT (as the spec's planned scope), run 1 a separate route, to avoid deciding what an absent key means on a replace.
- **PROJECT-07** (split): Do the allowed retention periods come from the customer's plan? Runs 1 and 3 say yes (run 3 also keeps the fixed list), run 2 uses only the fixed list.
- **PROJECT-08** (scatter): When a member names a user_id that isn't their own, does the route reveal anything? Run 1 answers 403 to everything, run 2 separates only malformed ids (400), run 3 also tells them whether the user is a member (404 vs 403).
- **PROJECT-09** (scatter): Same as PROJECT-08.
- **PROJECT-11** (split): Should an API deploy reset workflows open in the collaborative editor? The story says yes; runs 1 and 3 built it, run 2 believed it already happened (it only did on sandbox merge). This is closer to a miss than a design choice.
- **PROJECT-12** (scatter): Is deleting a sandbox immediate or scheduled, and who besides its owner may do it? Run 1: scheduled, owner only. Run 2: scheduled, sandbox and root admins. Run 3: immediate (as the story says), sandbox and root admins.
- **PROJECT-13** (split): Must the client name the copy and may it choose the new id? Runs 2 and 3 say yes and yes, run 1 defaults the name and assigns the id. All three also made the same unprompted call on what a copy carries, which a person should confirm.

## COLLAB

- **COLLAB-01** (split): Should the members list return paging meta (total_entries, total_pages, page_number, page_size) alongside links? Runs 1 and 3 say no (conventions reserve meta for runs, work orders and log lines); run 2 says yes (to match the existing projects list).
- **COLLAB-04** (scatter): Should an admin who re-sends an existing member's current role get 200 (a no-op, friendly to retries) or 403 (only superusers may PUT an existing member)? Run 1 says 200; runs 2 and 3 say 403. Separately, should a role change that loses a race with a removal answer 409 concurrent_edit? Runs 1 and 3 do; run 2 left it unhandled (could surface as a 500).

## CREDENTIAL

- **CREDENTIAL-02** (split): When an OAuth client is replaced, is project_ids the whole list (links left out are removed), or are new links only added? Runs 1 and 2 replace it (and page the lists); run 3 only adds (and does not page).
- **CREDENTIAL-08** (split): Should the service account get 404/400 for an unknown or malformed credential id on the environment routes, as on GET /api/credentials/:id? Run 2 says yes; runs 1 and 3 answer 403 to everyone.
- **CREDENTIAL-09** (split): May a project owner or admin unlink someone else's credential from their project? Runs 1 and 2 say yes (new context function and policy action); run 3 keeps it to the credential owner and service account.
- **CREDENTIAL-10** (scatter): Can the service account replace and delete keychains it can't create, and is the list paged? Run 1: service account may replace and delete, list paged. Run 2: service account refused all writes, list paged. Run 3: service account refused all writes, list not paged.
- **CREDENTIAL-11** (split): When a transfer is already pending, does starting it again resend the email? Runs 1 and 3 answer 200 unchanged with no new email; run 2 resends with a new token.

## WORKFLOW

- **WORKFLOW-03** (split): When no name is sent and the template's name is taken, should create from a template fail with 422 `taken` (runs 1 and 2) or pick a unique name automatically (run 3)?
- **WORKFLOW-04** (split): Should the YAML import field on create be called `code`, with invalid YAML coded `invalid` (run 1), or `yaml` with the code `format` (runs 2 and 3)?
- **WORKFLOW-05** (split): Should the v2 workflow PATCH/PUT refuse edits on main (run 2: 403 for live workflows, using the existing editable_state? rule) or leave main editable (runs 1 and 3)? Neither camp makes all of main read-only.
- **WORKFLOW-08** (split): Should the API serve adaptor docs at all, and if so as links on a job sub-route (run 1) or not at all or as a future proxied docs route (runs 2 and 3, not started)?
- **WORKFLOW-17** (split): Should the API show the webhook URL, and where: a new `webhook_url` on v3 triggers (run 3), or not at all, leaving clients to build it (runs 1 and 2)?
- **WORKFLOW-19** (scatter): How are auth methods attached to a trigger: via triggers[].webhook_auth_method_ids on the workflow PATCH (runs 1 and 2) or a dedicated PUT /triggers/:id/webhook_auth_methods (run 3)? And is the method a JSON:API-style resource with attributes and triggers[{id, workflow_id}] (runs 1 and 3) or a flat object with trigger_ids (run 2)?
- **WORKFLOW-20** (scatter): On replace, can the password change (runs 1 and 3 yes, run 2 refuses with 422 not_allowed)? And are auth_type and username changes ignored (run 1) or refused with 422 not_allowed (runs 2 and 3)?
- **WORKFLOW-32** (split): Should the hash-history route GET /api/workflows/:id/versions be built alongside snapshots (runs 1 and 2) or left out (run 3)?
- **WORKFLOW-33** (split): Should the per-workflow YAML export return a raw text/yaml body (runs 1 and 3) or a JSON wrapper {yaml: ...} (run 2)?
- **WORKFLOW-34** (split): Should the template PUT response envelope be `data` (runs 1 and 2) or `template` (run 3)?
- **WORKFLOW-36** (split): Should the API enforce 'main is read-only for every role': run 2 enforces it for live workflows only (403), runs 1 and 3 not at all? Making every main workflow read-only, as the story literally says, would block the other editor stories on main.
- **WORKFLOW-37** (split): Minor: should a copy's default name be '<name> (copy)' (runs 1 and 3) or the original name made unique, e.g. '<name> 1' (run 2)?

## RUN

- **RUN-01** (split): Do new run routes live under /api (spec paths, flat bodies, v2 shapes) or /api/v3 (JSON:API documents), given the spec writes /api and the repo's rules say new shapes go under /api/v3? Runs 1 and 3 say /api, run 2 says /api/v3.
- **RUN-02** (split): Same version decision as RUN-01 (/api vs /api/v3). Runs 1 and 3 say /api, run 2 says /api/v3.
- **RUN-06** (split): Two decisions: (1) /api vs /api/v3, as RUN-01; (2) may the service account read steps and dataclips, as it already reads runs and log lines? Runs 1 and 3 say no (spec lists personal access tokens only), run 2 says yes.
- **RUN-07** (split): Same version decision as RUN-01. Runs 1 and 3 say /api, run 2 says /api/v3.
- **RUN-08** (scatter): Should a retry in a project that keeps no input/output data (erase_all) be refused on the project's policy even if the step's input hasn't been wiped yet? Runs 2 and 3 say yes, run 1 relies only on wiped_at. Plus the /api vs /api/v3 decision (run 2 alone on v3).
- **RUN-09** (split): Same version decision as RUN-01. Runs 1 and 3 say /api, run 2 says /api/v3.

## HISTORY

- **HISTORY-01** (split): Should the service account be able to list a project's channel requests? Run 1 says no (the spec lists only personal access tokens); runs 2 and 3 say yes.
- **HISTORY-02** (split): Should the service account be able to read a run's steps? Runs 1 and 3 say no (personal tokens only, and HISTORY-07 names only runs, work orders and log lines); run 2 says yes, as it reads runs.
- **HISTORY-03** (scatter): Three calls: (a) may the service account read dataclips? Runs 1 and 3 no, run 2 yes. (b) Should masking walk the decoded body so a secret stored as a number still yields valid JSON? Run 2 yes; runs 1 and 3 reuse the text scrubber. (c) Is a wiped http_request body null or {data: null, request: null}? Run 3 null; runs 1 and 2 the object.
- **HISTORY-05** (split): Should cancelling a large set happen in the background, giving up the exact run count? Runs 1 and 2 say no, always synchronous with an exact count; run 3 says yes above 100 work orders.
- **HISTORY-06** (scatter): Three calls: (a) may the service account read and download exports? Run 2 yes; runs 1 and 3 no. (b) Is a not-yet-ready download 503 not_ready or 404? Runs 1 and 2 say 503; run 3 404. (c) Is filter required to export? Run 3 yes; runs 1 and 2 no (no filter means all history).

## MONITOR

- **MONITOR-01** (scatter): Where does the project summary on the workflow list live, and in what shape? Run 1: its own route, GET /api/projects/:id/health/workflows. Runs 2 and 3: include=stats on the v3 workflow list, with run 2 putting each workflow's stats in resource meta and run 3 in attributes (both put the project totals in document meta.stats). A second, cross-cutting decision: should workflow health be reachable by token on /api/v3 (runs 1 and 3 yes, run 2 no)?
- **MONITOR-02** (scatter): Should project-level health be served to API tokens on /api/v3, to the web app's session on /api, or both (run 1 both, run 2 session, run 3 token)? And does 'errors over time' need a project failures (error signatures) slice alongside the run buckets (runs 1 and 2 yes, run 3 no)?
- **MONITOR-03** (scatter): Should the canvas step statistics be reachable by API token on /api/v3, by the web session on /api, or both? (Run 1 both, run 2 session, run 3 token.) Secondary: should jobs with no steps in the window appear zero-filled (run 1) or be left out (runs 2 and 3)?

## AI

- **AI-01** (split): Should the first message sit inside a `message` object, the same shape as sending a message (runs 2 and 3), or flat in the start body (run 1)?
- **AI-02** (scatter): When attaching a run's data, is a run_id enough (runs 1 and 2) or must the client name the step (run 3)? And should attach.code: false really withhold the code (run 2) or be accepted and ignored (runs 1 and 3)?
- **AI-03** (scatter): Is an applied suggestion its own revertible record with a table, covering workflow YAML as well as job code (run 3), or a one-per-message marker in message meta for job code only (runs 1 and 2)? And when collaborators have the workflow open, does applying go through live (runs 1 and 3) or get refused with 409 being_edited (run 2)?
- **AI-04** (split): Should a retry resend exactly what the failed message carried (runs 1 and 2) or whatever the session holds now (run 3)?
- **AI-05** (split): If a client sends both job_id and workflow_id, refuse with 400 exclusive (runs 1 and 2) or combine them with AND (run 3)?

## SANDBOX

- **SANDBOX-01** (scatter): Should a new sandbox get the parent's channels, and if so switched on or off? Run 1 doesn't copy them, run 2 copies them as they are, run 3 copies them switched off so a sandbox never proxies live traffic.
- **SANDBOX-02** (split): Does 'collaborates on' include support access? Run 1 says membership rows only, runs 2 and 3 include support-access sandboxes for support users.
- **SANDBOX-03** (split): Is a sandbox edited through the general project route or its own sandbox route? Runs 1 and 3 extend PUT /api/projects/:id, run 2 adds PATCH /api/projects/:project_id/sandboxes/:id.
- **SANDBOX-04** (scatter): What does a merge response look like? Should the preview be top-level or under data, should the merge itself repeat the divergence warning, and should 'was the sandbox scheduled for deletion' be a meta field (runs 1, 3) or a header (run 2)?
- **SANDBOX-06** (split): Does restoring a sandbox require the project's MFA like every other route? Run 2 says yes, runs 1 and 3 skip it.
- **SANDBOX-07** (scatter): Is a promotion request a stored record someone reviews and then merges (run 1), or an immediate merge into the parent (runs 2, 3)? If immediate, does the sandbox survive it (run 2) or get scheduled for deletion like a merge (run 3), and can a plain editor do it?
- **SANDBOX-08** (split): Can a sandbox's environment change after creation? Runs 1 and 2 say yes, through a new PUT /api/projects/:id/environment; run 3 says no, it is chosen only at creation, as the spec says.

## GITHUB

- **GITHUB-01** (scatter): What does connecting answer when the admin hasn't linked a GitHub account: 422 no_access on github_installation_id (run 1) or 403 forbidden (runs 2, 3)? Should the API check that the caller can reach the installation (run 1 yes, runs 2 and 3 no)? Is an export name clash 409 export_conflict (runs 1, 2) or 422 (run 3)?
- **GITHUB-03** (split): Is the sync body a v3 resource document (run 1) or a flat {"commit_message"} as the spec shows (runs 2, 3)? Can the service account start a sync (run 1 yes, runs 2 and 3 no)?
- **GITHUB-05** (scatter): Should problems list every missing piece (runs 1, 3) or only the first (run 2)? Can the service account read the connection (run 1 yes, runs 2 and 3 no)? The spec has no last-sync fields, so their names need choosing (run 1 against runs 2 and 3).
- **GITHUB-06** (split): Must a reconnect PUT restate repo, branch and github_installation_id (run 2), or may it leave them out and keep the stored ones (runs 1, 3)?

## CHANNEL

- **CHANNEL-01** (split): Where do new channel routes live and what body do they take: v2 at /api with a flat body (runs 1 and 2, and the checks) or v3 at /api/v3 with a JSON:API body (run 3, following the repo rule that new shapes go under /api/v3)? And may the service account manage channels? Runs 1 and 2 say no (the spec says personal access token only), run 3 says yes (the existing policy already allows it).
- **CHANNEL-03** (scatter): Besides the v2/v3 and service-account questions (see CHANNEL-01): should the request-log list carry page meta like runs and work orders? Run 1 says no (the spec only gives paged meta to runs, work orders and log lines), runs 2 and 3 yes.
- **CHANNEL-04** (split): Same as CHANNEL-01: v2 flat body at /api (runs 1, 2) or v3 JSON:API body at /api/v3 (run 3); service account refused (1, 2) or allowed (3).
- **CHANNEL-05** (split): Same as CHANNEL-01. All three separately flagged that toggling by full PUT forces clients to resend the whole configuration; nobody added a PATCH or /enabled route, so that is an open product question but not a divergence.
- **CHANNEL-06** (split): Same as CHANNEL-01.

## Arm A (no spec)

- **COLLECTION-05** (5 runs: split; runs 1 to 3: split): Does a v2.x story already served by a v2 route get a v3 route, or is the v2 route the answer?
- **PROJECT-03** (5 runs: agree; runs 1 to 3: agree): All five used the existing PUT /api/v3/projects/:id (admin or owner) and only added a test that a merge does not carry the sandbox's name or description.
- **PROJECT-12** (5 runs: scatter; runs 1 to 3: split): What does a scheduled deletion answer with: no body, the project, or the project with its purge date (and if so, as a resource attribute or in meta)?
- **PROJECT-13** (5 runs: scatter; runs 1 to 3: scatter): What does a project copy include: which credential links (none, the copier's own, all) and whether collections come across empty?
- **CREDENTIAL-07** (5 runs: split; runs 1 to 3: split): Same as COLLECTION-05: does an already-served v2.x story get a v3 route (and should v3 credential edits be PATCH of name/body only)?
- **COLLAB-05** (5 runs: scatter; runs 1 to 3: scatter): Is removing a protected member a 403 (not allowed) or a 409 (state of the record), and may the service account remove collaborators?
- **SANDBOX-04** (5 runs: scatter; runs 1 to 3: split): Should the merge API offer a preview of changes and return the change list, or just return the target project; and is a non-sandbox source a 409 not_a_sandbox?
- **SANDBOX-07** (5 runs: scatter; runs 1 to 3: scatter): Is a promotion request a stored record someone reviews and merges later (needs a migration), or an immediate promotion with a preview?
- **WORKFLOW-04** (5 runs: agree; runs 1 to 3: agree): All POST a JSON body carrying v2-format YAML as a string, need editor, drop credentials, answer 201 with the v3 workflow and 422 with the reason at #/data/attributes/yaml.
- **WORKFLOW-33** (5 runs: agree; runs 1 to 3: agree): All GET /api/v3/projects/:project_id/workflows/:id/yaml, any member, YAML wrapped in a JSON resource so it round-trips with import.
- **WORKFLOW-37** (5 runs: split; runs 1 to 3: split): Does a copied workflow keep its jobs' credential links?
- **GITHUB-02** (5 runs: scatter; runs 1 to 3: split): One save-and-push request or a push-only route after a save; and is a failed push after a good save an error status (502) or a success with a flag?
