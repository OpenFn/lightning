# Decisions: area COLLECTION

Base commit `4103af7`. Spec `OpenFn/lightning-api-spec@cd7628a`.

Most of this area was already built at the base commit: the spec marks the
collection `GET` and `PUT` routes and all six `/collections/...` item routes as
Public, and the code and tests for them were there. So the only new route is
`DELETE /api/projects/:project_id/collections/:id` (COLLECTION-06). For the
other stories I read the existing code against each requirement and scenario
line, and added tests where a promise had no test yet.

New or changed files:

- `lib/lightning/policies/collections.ex`: new action `:delete_collection`
- `lib/lightning/collections.ex`: new `delete_collection/2` (collection, actor)
- `lib/lightning/collections/audit.ex`: new audit event `"deleted"`
- `lib/lightning_web/controllers/api/collection_controller.ex`: `delete/2`
- `lib/lightning_web/router.ex`, `API.md`: the new route and its row
- `test/lightning_web/controllers/api/collections/deleting_test.exs` (new)
- `test/lightning_web/collections/run_tokens_test.exs` (new)
- `test/lightning_web/api/route_grants_test.exs`: the new route needs
  `collections:write`
- `test/lightning_web/controllers/api/collection_controller_test.exs`: a name
  another project uses is free

## COLLECTION-01 Admin can create a collection in a project

- Status: done (existing route; one test added)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes: 201 created (200 if the id already names this project's
  collection, which is a rename); 403 `forbidden` to a caller with no standing,
  an editor or viewer, a superuser, or a caller short of the project's MFA
  requirement; 403 `insufficient_scope` to a token without `collections:write`;
  409 `scheduled_for_deletion` for a project being deleted; 400
  `invalid_parameter` for a malformed id (to a permitted caller); 404
  `not_found` for an unknown project (superuser and service account only); 409
  `id_taken` for an id held by another project's collection; 400 `malformed` for
  a non-object body; 422 `invalid` with a `taken` entry at `#/name` for a name
  already used in the project (plus `required`, `format`, `unknown_key`,
  `mismatch` entries); 402 `exceeds_limit` over the plan limit.
- Request fields: `name` (required, lowercase letters and digits separated by
  `-`, `_` or `.`), `id` (optional, must match the path)
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `Lightning.Policies.Collections` `:manage_collection`, owner or
  admin of the project (service account counts as every role), with the
  `collections:write` grant; `AuthorizeAction` checks the grant first, then
  `Target.project/3` checks standing, role, MFA and project deletion.
- Unsure about:
  - Whether "unique within the project" also means a name may repeat across
    projects. The spec says "unique within the project" and the item routes have
    an `ambiguous_name` code for exactly that case, so yes. I added a test that
    a name another project uses is accepted (201).
  - A superuser's personal access token is refused (403) on create. The spec
    lists that as planned additional scope, so I left it.

## COLLECTION-02 Editor can write items to a collection

- Status: done (existing routes; tests added for run tokens)
- Routes:
  - PUT /collections/:name/:key
  - POST /collections/:name
- Status codes: 200 `{"upserted": n, "error": null}`; 404 `not_found` for a name
  no visible project holds, or a `project_id` outside the caller's projects or
  not a UUID; 409 `ambiguous_name` when two visible projects share the name; 403
  `forbidden` to a viewer, or a member short of MFA; 409
  `scheduled_for_deletion` to a member of a project being deleted; 400
  `malformed` for a non-object body; 422 `invalid` with entries at `#/value`
  (`required`, `type`, `too_long`), `#/items` (`required`), `#/items/N/key`
  (`duplicate`, ...), or path `key` (`too_long`); 402 `exceeds_limit` over the
  storage limit; 401 `invalid_token` for a service account or GitHub sync token.
- Request fields: single: `value` (string). Batch: `items`, a list of
  `{key, value}`. Query: `project_id` (optional, to pick between same-named
  collections).
- Response fields: `upserted`, `error`
- Migrations: none
- Authorisation: `:put_collection_item`, editor or above, through
  `Collections.resolve_collection/3`, which looks only in projects the caller
  can see. A run token can see only its own run's project.
- Unsure about:
  - "A run can read and write its own project's collections". The existing
    `naming_test.exs` showed a run reading, and writing only with
    `?project_id=`. I added `run_tokens_test.exs`: a run writes one item and a
    batch, reads and deletes, and hears 404 on every route for a collection only
    another project has, which changes nothing.
  - Whether a run should hear 403 or 404 for another project's collection. The
    spec says the item routes answer 404 for what you can't see, so 404.

## COLLECTION-03 Viewer can read items from a collection

- Status: done (existing routes and tests)
- Routes:
  - GET /collections/:name/:key
  - GET /collections/:name
- Status codes: 200 with the item, or 204 with no body for a missing key; stream
  answers 200 `{"items": [...], "cursor": ...}`; 404 `not_found` and 409
  `ambiguous_name` as for writes; 400 `invalid_parameter` naming each bad query
  parameter (`unknown_key` for an unknown one); 403 `forbidden` to a member
  short of MFA; 409 `scheduled_for_deletion` to a member of a project being
  deleted.
- Request fields: query `key` (pattern with `*`), `limit`, `cursor`,
  `created_after`, `created_before`, `updated_after`, `updated_before`,
  `project_id`
- Response fields: item: `key`, `value`, `created`, `updated`; stream: `items`,
  `cursor`
- Migrations: none
- Authorisation: `:access_collection`, any standing in the project (any role, or
  support access).
- Unsure about: nothing new. `refusals_test.exs` already has "viewers may read
  but not write".

## COLLECTION-04 Editor can delete items from a collection

- Status: done (existing routes and tests; run-token delete-all test added)
- Routes:
  - DELETE /collections/:name/:key
  - DELETE /collections/:name
  - DELETE /collections/:name?key=<pattern>
- Status codes: 200 `{"key": ..., "deleted": n}`, `deleted: 0` for a missing key
  (never 404); 403 `forbidden` to a viewer for any delete, and to an editor for
  deleting many; other refusals as for writes.
- Request fields: path `key`, or query `key` pattern; `project_id`
- Response fields: `key` (the key, the pattern, or `null`), `deleted`
- Migrations: none
- Authorisation: `:delete_collection_item` editor or above for one key;
  `:delete_all_collection_items` owner or admin for many.
- Unsure about:
  - Whether "Deleting all items needs admin" applies to a run token. Today a run
    counts as every role in its project, so a run may delete every item.
    Options: refuse runs (breaking for deployed jobs that call
    `collections.remove` with a pattern) or keep it. I kept it, since a run acts
    for the project, not for a person, and recorded the behaviour in
    `run_tokens_test.exs` so a change would be visible.
  - "Deleting a missing item is not an error": already answers 200 with
    `deleted: 0`, tested in `items_test.exs`.

## COLLECTION-05 Admin can rename a collection

- Status: done (existing route and tests)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes: 200 renamed (the same body twice writes nothing and no audit
  event); 409 `concurrent_edit` when another request deletes it mid-rename; 422
  `invalid` with `taken` at `#/name` for a name used in the project; the
  permission refusals are those of COLLECTION-01.
- Request fields: `name`, optional `id`
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `:manage_collection`, owner or admin, `collections:write`.
- Unsure about: renaming and creating share one route (`PUT` that may create).
  That is the spec's choice, so I didn't add a separate `PATCH`.

## COLLECTION-06 Admin can delete a collection

- Status: done (new route)
- Routes:
  - DELETE /api/projects/:project_id/collections/:id
- Status codes: 204 with no body; 403 `insufficient_scope` to a token without
  `collections:write`; 403 `forbidden` to a caller with no standing, an editor
  or viewer, or a caller short of the project's MFA requirement, for every id;
  409 `scheduled_for_deletion` for a project being deleted; 400
  `invalid_parameter` (path `id` or `project_id`) for a malformed id, to a
  permitted caller; 404 `not_found` for an unknown id or another project's
  collection, to a permitted caller, and for an unknown project to a superuser
  or the service account; 409 `concurrent_edit` when another request deleted it
  while this one ran.
- Request fields: none
- Response fields: none
- Migrations: none (items already go by `ON DELETE CASCADE`)
- Authorisation: new policy action `:delete_collection` in
  `Lightning.Policies.Collections`: owner or admin of the project, or an
  instance superuser, or the service account; grant `collections:write`.
  `AuthorizeAction` checks the grant; `Target.in_project/5` checks the rest and
  looks up the collection only in the path's project.
- Unsure about:
  - Superuser. The spec's token line for delete names "a superuser" while for
    get and put it doesn't. I followed it, so a superuser may delete but still
    can't read or rename by this API. That asymmetry looks odd but is what the
    spec says.
  - Superuser and MFA. I didn't test a superuser on a project that requires MFA;
    whatever `Scope`'s `mfa_satisfied?` says for a non-member superuser applies
    unchanged.
  - Audit. `Collections.delete_collection/1` recorded nothing. I added
    `delete_collection/2`, which records a `"deleted"` event with the name and
    project before the delete, in the same transaction. The LiveViews still call
    `/1`, so deleting in the web app still records nothing. I didn't change them
    because this experiment is request/response only.
  - A delete that finds the row gone at write time: 409 `concurrent_edit`,
    following the rule that every `/api` write route has a stale-write answer.
    The other option was 404, but the lookup had already found it.
  - The plan's storage hook (`CollectionHook.handle_delete/2`) runs inside the
    transaction, as `/1` does.

## Where I stopped

All six stories are done. Not done, and why:

- The list routes (`GET /api/projects/:project_id/collections`,
  `GET /api/collections`) are in the spec but no story in this area asks for
  them, so I didn't build them.
- `project_mfa_enforcement_test.exs` sweeps only `GET` routes, and the
  collection `GET` isn't in it either; I didn't add `DELETE` there. The
  unmet-MFA rows in the delete table test cover the 403.
- Run tokens deleting every item: kept as it is (see COLLECTION-04). A product
  owner should confirm.
- No v3 routes: the spec gives these under `/api` and `/collections`, and a new
  endpoint is allowed in v2.

## Test run

`mix test test/lightning_web/collections test/lightning_web/controllers/api test/lightning_web/api test/lightning/collections_test.exs test/lightning/policies test/lightning_web/controllers/project_mfa_enforcement_test.exs test/lightning_web/auth_test.exs test/lightning_web/live/collection_live_test.exs test/lightning_web/live/project_live`

1079 tests, 0 failures. New tests: 4 in `deleting_test.exs`, 3 in
`run_tokens_test.exs`, 1 in `collection_controller_test.exs`, and the delete
rows added to `route_grants_test.exs`. `mix credo --strict` on the changed lib
files found no issues; the build compiles with no warnings.
