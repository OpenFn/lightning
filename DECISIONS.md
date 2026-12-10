# Decisions: managing projects (PROJECT-01 to PROJECT-13)

Built against the spec at `OpenFn/lightning-api-spec@cd7628a`
(`spec/projects.md`, `spec/provisioning.md`, `spec/conventions.md`,
`spec/errors.md`). Base commit `4103af7`.

Two choices apply to every story below:

- **Where the routes live.** The spec names every project route under `/api`
  with a flat JSON body, while `.claude/rules/api.md` says new request or
  response _shapes_ go under `/api/v3`. New endpoints are allowed in a released
  version, so I built the new routes under `/api`, exactly as the spec names
  them, with flat bodies read by `Request.check/3`. I did not add `/api/v3`
  twins (those would need resource-document bodies and `V3.*JSON` views).
- **New response fields.** `GET /api/projects/:id` (and every route that answers
  with a project, v2 and v3) now carries `history_retention_period`,
  `dataclip_retention_period`, `allow_support_access`, `concurrency` and
  `parent_id`, from the spec's planned additional scope. Without them a client
  can't read back what PROJECT-04 to PROJECT-07 set. Adding response fields is
  allowed in a released version; the existing tests that compared whole bodies
  were updated to the new body.

Cross-cutting scenarios, handled the same way on every new route through
`LightningWeb.API.Target.project/3` and `Lightning.Policies.Decision`:

- `role.none`: 403 `forbidden` for an existing project, an unknown id and a
  malformed id alike (the spec says "not found"; the API's convention for a
  caller without standing is 403, so "the project is not found" reads as "the
  caller can't tell it exists").
- `auth.mfa_missing`: 403 `forbidden` (the API can't redirect to MFA setup).
- `project.scheduled_for_deletion`: 409 `scheduled_for_deletion` to a caller who
  could otherwise act.
- `auth.missing_grant`: 403 `insufficient_scope` naming `projects:write`, from
  `AuthorizeAction` before any lookup. Covered by the router-wide
  `sentinel_sweep_test.exs` rather than per route.

## PROJECT-01 User can create a project

- Status: done (no new code; existing routes)
- Routes: POST /api/v3/projects PUT /api/projects/:id
- Status codes: 201 created; 403 `forbidden` to the service account on
  `POST /api/v3/projects`, and to a non-superuser person creating through
  `PUT /api/projects/:id`; 422 `invalid` for a bad name or members; 402
  `exceeds_limit` for no seat.
- Request fields: v3 POST: `data.attributes.name`,
  `data.attributes.description`. PUT: `name`, `description`, `members`
  (`{email, role}`), `notify`, `id`.
- Response fields: the project (`id`, `type`, `attributes` incl. `members`,
  `links`).
- Migrations: none
- Authorisation: `Lightning.Policies.Provisioning` `:create_own_project` (any
  person, refuses the service account) for v3 POST; `:create_project` (superuser
  or service account) for PUT.
- Unsure about: the spec lists "any user can create a project with a personal
  access token, and becomes its owner" as _planned_ scope on
  `PUT /api/projects/:id`. Options: implement it on the v2 PUT, or rely on the
  existing `POST /api/v3/projects`, which already makes any person the owner. I
  chose the second: changing the v2 PUT would move an existing 403 to a 201 for
  non-superusers, which the repo rules treat as a breaking change, and the story
  is already true through v3. Tests:
  `test/lightning_web/controllers/api/v3/projects/creating_test.exs`.

## PROJECT-02 Viewer can list the projects they belong to

- Status: done (no new code; existing route)
- Routes: GET /api/projects GET /api/v3/projects
- Status codes: 200
- Request fields: `page`, `page_size` (v3 also `include`)
- Response fields: paged `data` of projects (now with the settings fields
  above), `links`, `meta`.
- Migrations: none
- Authorisation: `:access_project` grant check; the context lists only the
  caller's memberships (the service account lists all), leaving out sandboxes
  and projects scheduled for deletion.
- Unsure about: nothing new. Tests: `projects/reading_test.exs`; the deletion
  test also checks a scheduled project drops out of the list.

## PROJECT-03 Admin can edit a project's name and description

- Status: done (existing route; new test for the sandbox scenario)
- Routes: PUT /api/projects/:id PUT /api/v3/projects/:id
- Status codes: 200 replaced; 403 `forbidden` below admin; 409
  `scheduled_for_deletion`; 409 `concurrent_edit`; 422 `invalid`.
- Request fields: `name`, `description` (plus `concurrency`, see PROJECT-06)
- Response fields: the project
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (owner, admin).
- Unsure about: the sandbox scenario ("changes stay with the sandbox; a merge
  does not carry them"). Nothing needed building: a sandbox is its own project
  row and `Sandboxes.merge/4` copies workflows only. I added
  `project_settings/editing_a_sandbox_test.exs`, which renames a sandbox through
  the API, merges it, and checks the parent's name and description are
  untouched.

## PROJECT-04 Admin can require multi-factor authentication for a project

- Status: done
- Routes: PUT /api/projects/:id/mfa_requirement
- Status codes: 200; 403 `forbidden` below admin, no standing, or unmet MFA; 409
  `scheduled_for_deletion`; 422 `invalid` with `required` or `type` at
  `#/requires_mfa`, `unknown_key` for any other key, and `not_allowed` at
  `#/requires_mfa` on a sandbox; 402 `exceeds_limit` when the plan refuses
  `:require_mfa`; 409 `concurrent_edit` when the project is deleted mid-write.
- Request fields: `requires_mfa` (boolean, required)
- Response fields: the project
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (owner, admin) via `Target`; the
  plan through `UsageLimiter.limit_action(%Action{type: :require_mfa})`. Members
  without MFA are then kept out by `Lightning.Scope`'s `mfa_satisfied?` fact,
  which every project route already checks.
- Unsure about:
  - Whether the plan check also applies when turning MFA _off_. I ask the plan
    only when turning it on, so a downgraded plan can still turn it off.
  - The sandbox rule ("cannot be changed in a sandbox"): refused as 422
    `not_allowed` at `#/requires_mfa`, as the spec says, before the plan is
    asked.
  - Audit: `update_project/3` already records `requires_mfa_updated` with the
    caller as actor.

## PROJECT-05 Admin can allow or deny support-user access to a project

- Status: done
- Routes: PUT /api/projects/:id/support_access
- Status codes: 200; 403 `forbidden`; 409 `scheduled_for_deletion`; 422
  `invalid` (`required`, `type`, `unknown_key`); 409 `concurrent_edit`.
- Request fields: `allow_support_access` (boolean, required)
- Response fields: the project (now carrying `allow_support_access`)
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_project` (owner, admin).
- Unsure about: the sandbox scenario ("set separately for each sandbox") needed
  no code, since each sandbox is its own project row. The test sets it on the
  parent, checks the sandbox is unchanged, then sets it on the sandbox.

## PROJECT-06 Admin can set a project's run concurrency

- Status: done
- Routes: PUT /api/projects/:id (new optional `concurrency` key)
- Status codes: 200; 403 `forbidden` below admin; 422 `invalid` with
  `out_of_range` at `#/concurrency` for a value below 1.
- Request fields: `concurrency` (positive integer, or `null` for no limit),
  alongside `name` and `description`.
- Response fields: the project, now carrying `concurrency`.
- Migrations: none (the column exists).
- Authorisation: `ProjectUsers` `:edit_project` (owner, admin), the rule the
  route already used. The policy also has `:edit_run_settings`, which grants the
  same roles.
- Unsure about:
  - Route: the spec lists `concurrency` as planned scope on
    `PUT /api/projects/:id`, not its own route. I followed that rather than
    inventing `PUT /api/projects/:id/concurrency`.
  - Replace semantics: a `PUT` normally replaces everything, but a v2 client
    written before this key would then wipe the limit on every rename. I change
    `concurrency` only when the body names it; `null` clears it.
  - Validation: added `validate_number(:concurrency, greater_than: 0)` to
    `Project.validate/1`, which also tightens the LiveView form (it already
    offered only positive values).
  - Also accepted on create and on v3 PUT, as a side effect of sharing the
    action.

## PROJECT-07 Admin can set a project's data retention

- Status: done
- Routes: PUT /api/projects/:id/data_retention
- Status codes: 200; 403 `forbidden` below admin; 409 `scheduled_for_deletion`;
  422 `invalid` with `required` at `#/retention_policy`, `not_allowed` for a
  period outside the plan's list or an unknown policy, `out_of_range` at
  `#/dataclip_retention_period` when it is longer than the history period,
  `unknown_key`; 409 `concurrent_edit`.
- Request fields: `retention_policy` (`retain_all`, `retain_with_errors`,
  `erase_all`, required), `history_retention_period` (days or `null`),
  `dataclip_retention_period` (days or `null`).
- Response fields: the project with all three.
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_data_retention` (owner, admin).
- Unsure about:
  - Replace semantics: the body replaces all three; a period left out becomes
    `null` (keep forever). Chosen because the route is a `PUT` of the whole
    retention setting.
  - Plan periods: checked against `ProjectLimiter.get_data_retention_periods/1`
    _and_ the fixed list in `Project.data_retention_options/0`; when both refuse
    a value the entry is reported once.
  - "Needs a history period": the existing changeset silently clears the data
    period when there is no history period or the policy is `erase_all`, rather
    than refusing it. I kept that.
  - "Keeping no data" is `retention_policy: erase_all`.
  - "Data older than the period is erased": unchanged existing behaviour, the
    `data_retention` Oban job in `Lightning.Projects.perform/1`, covered by
    `test/lightning/projects_test.exs`. No new code.
  - Email to owners and admins: sent by `update_project/3` when a period changes
    (not when only the policy changes, as the spec's implementation note says).
    Not changed.

## PROJECT-08 Viewer can turn failure alerts on or off for themselves in a project

- Status: done (shares a route with PROJECT-09)
- Routes: PUT /api/projects/:project_id/members/:user_id/notifications
- Status codes: 200; 403 `forbidden` to anyone but the member themself
  (including the owner and the service account) and to a non-member; 404
  `not_found` to a member naming a user who isn't a member; 400
  `invalid_parameter` to a member for a `user_id` that isn't a UUID; 409
  `scheduled_for_deletion`; 422 `invalid` (`required` for either field missing,
  `type`, `not_allowed` for an unknown digest, `unknown_key`).
- Request fields: `failure_alert` (boolean, required), `digest` (required)
- Response fields: one member: `type: "project_members"`, `id` (user id),
  `attributes` `email`, `first_name`, `last_name`, `role`, `failure_alert`,
  `digest`.
- Migrations: none
- Authorisation: `:access_project` to reach the project, then `ProjectUsers`
  `:edit_failure_alerts` and `:edit_digest_alerts` on the membership row, which
  pass only for the caller's own row.
- Unsure about:
  - Both fields required, per the spec, even though the story is about one of
    them. The context's fields have defaults, so `validate_required/2` wouldn't
    catch an absent key; I check presence explicitly.
  - Who hears 404: I let any member learn whether a user is a member (they can
    see the member list in the app), and decide the self rule after the lookup.
  - The self link points at `/api/projects/:project_id/members/:user_id`, which
    has no `GET` route yet (the spec has only the member list). I didn't build
    the member list: it isn't in these stories.
  - No audit event: membership preferences aren't audited today.

## PROJECT-09 Viewer can choose how often they get a project's digest email

- Status: done (same route as PROJECT-08)
- Routes: PUT /api/projects/:project_id/members/:user_id/notifications
- Status codes: as PROJECT-08
- Request fields: `digest`: `never`, `daily`, `weekly`, `monthly`
- Response fields: as PROJECT-08
- Migrations: none
- Authorisation: `ProjectUsers` `:edit_digest_alerts`, own row only.
- Unsure about: one route for both stories, as the spec has it, setting both
  fields in one write (`Projects.set_notification_prefs/2`) rather than the
  app's one field per call.

## PROJECT-10 Viewer can download a project as YAML

- Status: done (no new code; existing route)
- Routes: GET /api/provision/yaml?id=:id
- Status codes: 200 `text/yaml`; 403 `forbidden`; 404/400 to superusers and the
  service account only; 409 `scheduled_for_deletion`.
- Request fields: `id`, `snapshots[]`
- Response fields: the YAML document
- Migrations: none
- Authorisation: `Lightning.Policies.Provisioning` (any role on the project).
- Unsure about: nothing. Tests: `provisioning/refusals_test.exs` ("every role
  reads the project and a non-member is refused").

## PROJECT-11 Admin can create or update a project from a provisioning document

- Status: done (existing route; one behaviour added)
- Routes: POST /api/provision
- Status codes: 201 with `Location`; 403 `forbidden` below admin, to a
  non-superuser creating, and to the service account; 422 `invalid`; 402
  `exceeds_limit`; 409 `scheduled_for_deletion` / `concurrent_edit`; 503
  `not_ready`.
- Request fields: the project document
- Response fields: `{"data": <project document>}`
- Migrations: none
- Authorisation: `Provisioning` `:provision_project` (owner, admin) and
  `:provision_new_project` (superuser).
- Unsure about:
  - "Workflows open in the editor are reset to what was deployed": the API
    deploy did not do this; only the sandbox merge did. I now pass
    `reconcile_collaboration: true` to `Provisioner.import_document/4` from
    `ProvisioningController.create/2`, which broadcasts a reconcile request for
    every workflow the document names. Test:
    `provisioning/deploying_to_open_editors_test.exs`, which also covers the
    service account's refusal. A test stub of `import_document/3` in
    `before_the_router_test.exs` moved to arity 4.
  - "Records removed only when marked for deletion": existing behaviour, but
    note the spec says jobs, triggers and edges left out of a workflow _are_
    deleted. I read the requirement as applying to workflows, channels and
    collections and left it.

## PROJECT-12 Owner can delete a project

- Status: done
- Routes: DELETE /api/projects/:id
- Status codes: 204 no body; 403 `forbidden` to an admin, editor, viewer or
  stranger, for an existing, unknown or malformed id alike; to a superuser who
  isn't a member, 403 for an existing project but 404 `not_found` / 400
  `invalid_parameter` for an id that names none; 403 to the service account on a
  sandbox; 409 `scheduled_for_deletion` when already scheduled; 409
  `concurrent_edit` when another request deletes the project mid-write.
- Request fields: none
- Response fields: none
- Migrations: none
- Authorisation: root project: `ProjectUsers` `:delete_project` (owner; the
  service account passes as operator). Sandbox: the same rule, or, for a person,
  `Lightning.Policies.Sandboxes` `:delete_sandbox` (the sandbox's owners and
  admins and its root project's owners and admins).
- Unsure about:
  - Sandbox scenario: "deleting from the sandbox's settings is immediate and
    takes its own sandboxes". The spec's route text says it _schedules_ deletion
    for a sandbox too. I followed the story: a sandbox is deleted at once with
    `Sandboxes.delete_sandbox/2`, children included. A root project is scheduled
    with `Projects.schedule_project_deletion/2`.
  - A sandbox can't be deleted by the service account
    (`Sandboxes.delete_sandbox/2` takes only a `User`), so the route answers it
    403 for a sandbox; it can schedule a root project's deletion.
  - Audit: `schedule_project_deletion/1` recorded nothing. I added an optional
    actor (`schedule_project_deletion/2`) and a `deletion_scheduled` event in
    `Lightning.Projects.Audit`; the API passes the caller. The app's modal still
    calls the one-argument form and records nothing.
  - Lost race: scheduling a project that was deleted meanwhile used to raise
    `Ecto.StaleEntryError`; it now returns `{:error, :concurrent_edit}` (409).
    The core test asserting the raise was updated.
  - "Collaborators lose access, triggers stop at once, every collaborator is
    emailed": existing behaviour of the scheduling multi, asserted in
    `project_settings/deleting_test.exs`. "Purging removes its sandboxes,
    workflows and history": existing `purge_deleted` Oban job, covered by
    `projects_test.exs`; no new code.
  - Cancelling a deletion (`DELETE /api/projects/:id/scheduled_deletion`) is in
    the spec but not in these stories, so not built.

## PROJECT-13 Owner can copy a project

- Status: done (route designed here; the spec has none)
- Routes: POST /api/projects/:id/copies
- Status codes: 201 with `Location: /api/projects/:new_id`; 403 `forbidden` to
  anyone but the owner, and to the service account; 409
  `scheduled_for_deletion`; 422 `invalid` (`required`/`format` at `#/name`,
  `too_long` at `#/description`, `type` at `#/id`, `unknown_key`; a taken id
  comes back from the provisioner as 422).
- Request fields: `name` (required, lowercase slug), `description` (optional,
  defaults to the source's), `id` (optional UUID for the new project).
- Response fields: the new project, in the `GET /api/projects/:id` shape.
- Migrations: none
- Authorisation: new `ProjectUsers` action `:copy_project`: owner only, and only
  a person (the copy is created as the caller's own project, so the service
  account is refused even though it holds every role).
- Unsure about:
  - Route: the spec has none. `notes/api-gaps.md` suggests
    `POST /api/projects/:id/copies`, so I used it. A client-chosen id goes in
    the body rather than a `PUT` path, since the copy lives at another URL.
  - What is copied: workflows, jobs, triggers and edges, each under a fresh id,
    through `Provisioner.import_document/3` (`Projects.copy_project/3`).
    Triggers are created disabled so the copy runs nothing. Not copied:
    credentials (jobs lose their credential), collections (names are unique
    instance-wide), channels, members other than the caller, history, and
    settings other than the description. Webhook custom paths and node positions
    are dropped.
  - Sandboxes of the source are not copied, and a copy of a sandbox is a new
    root project.
  - No stale-write test: the write creates a new project, so there is no record
    in the URL for another request to change mid-write.

## Where I stopped

All 13 stories are done. What I left out:

- `/api/v3` versions of the new routes. The spec names `/api`, so I built those.
- Routes the spec has beside these stories but the stories don't need: listing
  members, cancelling a scheduled deletion, adding or removing members,
  invitations, sandboxes.
- A stale-write test for the notifications route. The race helper fires after a
  query completes, and the only query naming the membership row's id is the
  update itself, so I found no point to land a delete mid-write. The context
  still maps a stale update to 409 `concurrent_edit`.
- `API.md` got its route rows; its table is not re-aligned by prettier (the
  formatting hook passed).
- I did not run the full suite, only the API, policy, projects, provisioner,
  auditing and project LiveView suites (below).

## Test run

New tests:

```
mix test test/lightning_web/controllers/api/project_settings \
  test/lightning_web/controllers/api/provisioning/deploying_to_open_editors_test.exs
```

35 tests, 0 failures.

New tests together with the existing tests near the change:

```
mix test test/lightning_web/controllers/api test/lightning_web/api \
  test/lightning/policies test/lightning/projects_test.exs \
  test/lightning/projects/provisioner_test.exs \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning_web/live/project_live test/lightning/auditing
```

1266 tests, 0 failures.
