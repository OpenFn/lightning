# Decisions: area COLLECTION

Base commit `4103af7`. Spec `OpenFn/lightning-api-spec` at `cd7628a`
(`spec/collections.md`, `spec/conventions.md`, `spec/errors.md`).

Most of this area was already built at the base commit: the spec marks the
collection `GET`/`PUT` and every `/collections/:name...` item route **Public**,
and Lightning had them with their tests. The one story with no route was
COLLECTION-06 (the spec's **Private**
`DELETE /api/projects/:project_id/collections/:id`), so that is the only new
route. For COLLECTION-01 to 05 I read the existing code against the spec, found
it matched, and wrote my own story tests
(`test/lightning_web/collections/stories_test.exs`) that hold each requirement
line and the cross-cutting scenarios.

## COLLECTION-01 Admin can create a collection in a project

- Status: done (route existed; new story tests)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes: 201 created (200 when the id already names this project's
  collection, i.e. a rename/no-op); 401 `unauthenticated`/`invalid_token`; 403
  `insufficient_scope` (token without `collections:write`); 403 `forbidden`
  (editor, viewer, non-collaborator, unmet MFA); 409 `scheduled_for_deletion`
  (project being deleted); 400 `invalid_parameter` (non-UUID id, to a permitted
  caller); 409 `id_taken` (id held by another project's collection); 400
  `malformed` (body not a JSON object); 422 `invalid` with `taken` at `#/name`
  (name used in the project), `required`, `format`, `type`, `unknown_key`,
  `mismatch` entries; 402 `exceeds_limit`.
- Request fields: `name` (required, URL-safe, unique in project), `id`
  (optional, must equal path id).
- Response fields: `data.id`, `data.project_id`, `data.name`.
- Migrations: none.
- Authorisation: `Lightning.Policies.Collections` `:manage_collection`
  (owner/admin, or the service account) via `AuthorizeAction` +
  `Target.project/3`; `collections:write` grant on tokens; MFA and
  scheduled-deletion through `Decision.project/4`.
- Unsure about:
  - Create by `PUT` on a client id vs `POST` on the list. The spec specifies
    `PUT` (idempotent create-or-replace), so I kept it.
  - "Names are unique within the project": the same name in another project is
    allowed; the story test shows both sides.

## COLLECTION-02 Editor can write items to a collection

- Status: done (routes existed; new story tests)
- Routes:
  - PUT /collections/:name/:key
  - POST /collections/:name
- Status codes: 200 `{"upserted": n, "error": null}`; 403 `forbidden` (viewer,
  unmet MFA); 404 `not_found` (name no visible project holds, incl. a
  non-collaborator, or a run reaching another project); 409 `ambiguous_name`;
  409 `scheduled_for_deletion`; 400 `malformed`; 422 `invalid` (entries at
  `#/value`, `key` path, `#/items/n/...`, `duplicate`); 402 `exceeds_limit`; 401
  `invalid_token` for a service account token.
- Request fields: single `{"value": string}`; batch
  `{"items": [{"key", "value"}]}`.
- Response fields: `upserted`, `error`.
- Migrations: none.
- Authorisation: `:put_collection_item` (editor and above). A run token is never
  asked the policy; `Collections.resolve_collection/3` only finds its own
  project's collections, so "a run can read and write its own project's
  collections" holds and others are 404.
- Unsure about:
  - Whether these items routes should move under
    `/api/projects/:id/collections/:id/items` (the decoupling register's shape).
    The spec maps them to the existing `/collections/:name` routes, so I built
    nothing new there.

## COLLECTION-03 Viewer can read items from a collection

- Status: done (routes existed; new story tests)
- Routes:
  - GET /collections/:name/:key
  - GET /collections/:name
- Status codes: 200 item / 200 `{"items", "cursor"}`; 204 for a missing key; 404
  for an unseen collection; 403 unmet MFA; 409 ambiguous name / scheduled for
  deletion; 400 `invalid_parameter` for bad or unknown query parameters.
- Request fields: query `key`, `limit`, `cursor`, `created_after`,
  `created_before`, `updated_after`, `updated_before`, `project_id`.
- Response fields: item `key`, `value`, `created`, `updated`; stream `items`,
  `cursor`.
- Migrations: none.
- Authorisation: `:access_collection` (any standing in the project, support
  users included); run token as above.
- Unsure about: nothing new; the spec matched the code.

## COLLECTION-04 Editor can delete items from a collection

- Status: done (routes existed; new story tests)
- Routes:
  - DELETE /collections/:name/:key
  - DELETE /collections/:name (optionally `?key=pattern`)
- Status codes: 200 `{"key", "deleted": 1}`, or `"deleted": 0` for a missing key
  (not an error); 200 `{"key": pattern|null, "deleted": n}` for many; 403
  `forbidden` to a viewer (single) and to an editor (all / pattern); 404 / 409
  as for the other item routes.
- Request fields: path `key`, or query `key` pattern.
- Response fields: `key`, `deleted`.
- Migrations: none.
- Authorisation: `:delete_collection_item` (editor+) for one key;
  `:delete_all_collection_items` (owner/admin) for all or a pattern.
- Unsure about:
  - Does "deleting all items needs admin" also cover a pattern delete? The spec
    says "deleting many items at once needs owner or admin", and the code gates
    both, so a pattern delete needs admin too. Kept.

## COLLECTION-05 Admin can rename a collection

- Status: done (route existed; new story tests)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes: 200 on rename; 403 `forbidden` to editor/viewer; 422 `taken` for
  a name in use; 409 `concurrent_edit` if deleted mid-rename; others as
  COLLECTION-01.
- Request fields: `name`, optional `id`.
- Response fields: `data.id`, `data.project_id`, `data.name`.
- Migrations: none.
- Authorisation: `:manage_collection` as COLLECTION-01. Records an `updated`
  audit event; a no-op rename records nothing.
- Unsure about:
  - Rename shares the create route (`PUT`) rather than a `PATCH`. The spec says
    so; kept.

## COLLECTION-06 Admin can delete a collection

- Status: done (new route)
- Routes:
  - DELETE /api/projects/:project_id/collections/:id
- Status codes: 204 no body; 401 (sentinel sweep); 403 `insufficient_scope`
  without `collections:write`; 403 `forbidden` to editor, viewer,
  non-collaborator and an admin with unmet MFA, for an existing, unknown or
  malformed id alike; 409 `scheduled_for_deletion` for a project being deleted;
  400 `invalid_parameter` (path `id`) and 404 `not_found` to a permitted caller;
  a collection in another project is 404; 409 `concurrent_edit` when another
  request deletes it mid-delete.
- Request fields: none.
- Response fields: none (204).
- Migrations: none. Items already go with the collection through
  `collection_items.collection_id ... ON DELETE CASCADE`.
- Authorisation: new policy action `:delete_collection` in
  `Lightning.Policies.Collections`: owner/admin, the service account (via
  `Scope.holds_role?/2`), or an instance superuser; needs `collections:write`.
  Enforced by `AuthorizeAction` then `Target.in_project/5`. New
  `Collections.delete_collection/2` takes the actor and records a `deleted`
  audit event (`Lightning.Collections.Audit` gained `"deleted"`), tells the
  collection hook the freed bytes, and checks the collection belongs to the
  path's project (via `Target.in_project/5`'s lookup).
- Unsure about:
  - Superuser: the story says "Admin", the spec's token list adds "or of a
    superuser" for delete only. I followed the spec and added a separate
    `:delete_collection` action rather than widen `:manage_collection`, so
    `GET`/`PUT` stay owner/admin as the spec says.
  - A delete that races another delete: 409 `concurrent_edit` (the repo rule for
    every write route) vs 204/404. Chose 409 `concurrent_edit`.
  - The old `Collections.delete_collection/1` (used by the LiveViews) is left as
    it was; it records no audit event. Moving the LiveViews to `/2` was out of
    scope (request/response only).

## Cross-cutting scenarios

- role.none: on `/api/projects/:project_id/collections/:id` a non-collaborator
  gets 403 `forbidden` (the spec's "you may not, or it might not exist", which
  is how the API says "project not found" without leaking it). On
  `/collections/:name...` they get 404 `not_found`, as the spec requires.
- auth.mfa_missing: 403 `forbidden` on every route (the API can't redirect to
  MFA setup; the spec says the 403 also covers unmet MFA).
- project.scheduled_for_deletion: 409 `scheduled_for_deletion` to members. The
  cross-cutting line says "the project is not found"; the spec's order of checks
  says 409, and the spec wins as source of truth. Recorded as a disagreement
  between the feature map and the spec.
- auth.missing_grant: a service account token without `collections:write` is 403
  `insufficient_scope` with `scope: "collections:write"` on the three `/api`
  routes. The `/collections` item routes refuse a service account token outright
  (401 `invalid_token`), so there is no grant to miss there; personal access
  tokens carry no grants today.

## Where I stopped

All six stories are done; I finished well inside the time box. Nothing is left
failing. What I did not do, on purpose:

- The spec's other Private collection routes
  (`GET /api/projects/:project_id/collections` and `GET /api/collections`)
  belong to no story here, so I left them unbuilt.
- The two LiveViews that delete collections still call
  `Collections.delete_collection/1`, which records no audit event. Moving them
  to `delete_collection/2` is a UI change and out of scope (request/response
  only).
- No `/api/v3` version of the collection routes: the spec gives the v2 paths and
  v3 has no collection routes yet.
- A service account on the `/collections` item routes is still 401
  `invalid_token`; the spec lists support for it as planned.

Disagreements between the feature map and the spec, for whoever compares runs:

- project.scheduled_for_deletion: the map says "the project is not found"; the
  spec and code say 409 `scheduled_for_deletion` to members. I followed the
  spec.
- role.none on `/api/projects/...` routes: 403 `forbidden`, not 404, because the
  spec's order of checks refuses permission before looking up the project.
- COLLECTION-06 says "Admin"; the spec also admits a superuser. I followed the
  spec.

## Test run

New tests (`collection_deleting_test.exs`, `collections/stories_test.exs`, and
the policy test I extended):

```
mix test test/lightning_web/controllers/api/collection_deleting_test.exs \
  test/lightning_web/collections/stories_test.exs \
  test/lightning/policies/collections_test.exs
42 tests, 0 failures
```

Existing tests near the change (collection controller, `/collections` item
tests, collections context, every `test/lightning_web/api` test including the
route-doc, sentinel-sweep and route-grant tests, MFA enforcement, auth):

```
mix test test/lightning_web/controllers/api/collection_controller_test.exs \
  test/lightning_web/collections test/lightning/policies/collections_test.exs \
  test/lightning/collections_test.exs test/lightning_web/api \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs \
  test/lightning_web/auth_test.exs
354 tests, 0 failures
```

Every test file that touches `delete_collection` or the collection LiveViews:
202 tests, 0 failures. `MIX_ENV=test mix compile --warnings-as-errors` is clean
and `mix credo --strict` finds nothing in the changed files.
