# Decisions: collections (run 3)

Base commit `4103af7`. Spec `OpenFn/lightning-api-spec` at `cd7628a`.

Most of this area was already built at the base commit: the collection routes
`GET` and `PUT /api/projects/:project_id/collections/:id`, and the item routes
under `/collections/:name`, with their policy (`Lightning.Policies.Collections`)
and a lot of tests. For stories 01 to 05 I checked the existing routes against
the spec and the story requirements, and wrote story tests that walk each one
through the router (`test/lightning_web/collections/stories_test.exs`). Story 06
had no API route, so I built `DELETE /api/projects/:project_id/collections/:id`.

Cross-cutting scenarios, as built for every story here:

- `role.none`: on `/api/projects/:project_id/collections/:id` a non-member gets
  403 `forbidden` for every id; on `/collections/:name` they get 404 `not_found`
  because the name is only looked up among projects they can see. The feature
  map says "the project is not found". I followed the spec, which says 403 on
  `/api` and 404 on `/collections`.
- `auth.mfa_missing`: a member short of the project's MFA requirement gets 403
  `forbidden`. An API can't "send the actor to set up MFA", so the 403 is the
  API's version of that.
- `project.scheduled_for_deletion`: a member gets 409 `scheduled_for_deletion`;
  a non-member gets 403 (or 404 on `/collections`). The feature map says "the
  project is not found". The spec says 409 to members, so I followed the spec.
- `auth.missing_grant`: a service account token without `collections:write` gets
  403 `insufficient_scope` on the `/api/.../collections/:id` routes. Personal
  access tokens hold every grant. The `/collections` item routes don't take
  service account tokens at all (401 `invalid_token`), so the grant never comes
  up there.

## COLLECTION-01 Admin can create a collection in a project

- Status: done (route already existed at the base commit; story tests added)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes:
  - 201 created (200 when the id already names this project's collection)
  - 400 `malformed` for a body that isn't a JSON object
  - 400 `invalid_parameter` for an id that isn't a UUID (permitted callers only)
  - 401 no or bad token
  - 402 `exceeds_limit` when the plan's collection limit is reached
  - 403 `insufficient_scope` for a service account without `collections:write`
  - 403 `forbidden` for an editor, a viewer, a non-member, a member short of
    MFA, or a superuser who isn't a member
  - 404 `not_found` for an unknown project, to a superuser or the service
    account
  - 409 `scheduled_for_deletion` for a project being deleted, to its members
  - 409 `id_taken` when the id belongs to another project's collection
  - 422 `invalid` with a `taken` entry at `#/name` when the name is already used
    in the project; other entries for a bad name or unknown keys
- Request fields: `name` (required, unique in the project, lowercase letters and
  digits separated by `-`, `_` or `.`), `id` (optional, must match the path)
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: `AuthorizeAction` with `{:collections, :manage_collection}`
  checks the `collections:write` grant, then `Target.project/3` asks the policy,
  which needs owner or admin on the project (or the service account) and met MFA
- Unsure about:
  - Create by `PUT` with a client id versus `POST`. The spec says `PUT`, and the
    code already did that, so I kept it.
  - "Admin" in the story. Owners rank above admins, so owners may too, as the
    spec says.
  - Name uniqueness across projects. The requirement says "within the project".
    The story test shows another project can reuse a name.

## COLLECTION-02 Editor can write items to a collection

- Status: done (routes already existed; story tests added)
- Routes:
  - PUT /collections/:name/:key
  - POST /collections/:name
- Status codes:
  - 200 with `{"upserted": n, "error": null}`
  - 400 `malformed` for a body that isn't a JSON object
  - 401 no or bad token, or a service account token
  - 402 `exceeds_limit` over the plan's storage limit
  - 403 `forbidden` for a viewer or a member short of MFA
  - 404 `not_found` for a name no visible project has (including a run token
    asking for another project's collection)
  - 409 `ambiguous_name` when two visible projects share the name;
    `scheduled_for_deletion` for a project being deleted
  - 422 `invalid` for a missing, non-string or too-long value, a key over 255
    characters, a missing `items`, or a duplicate key in a batch
    (`#/items/N/key`, `duplicate`)
- Request fields: single: `value` (string). Batch: `items`, a list of
  `{key, value}`. Optional `?project_id=` to pick between collections with the
  same name
- Response fields: `upserted`, `error`
- Migrations: none
- Authorisation: `{:collections, :put_collection_item}`, editor or above. A run
  token skips the policy: `Collections.resolve_collection/3` only finds its own
  project's collections, so it can read and write those and no others
- Unsure about:
  - Nothing new built here. The "run can read and write its own project's
    collections" requirement is held by the run token's lookup scope, not by the
    policy.

## COLLECTION-03 Viewer can read items from a collection

- Status: done (routes already existed; story tests added)
- Routes:
  - GET /collections/:name/:key
  - GET /collections/:name
- Status codes:
  - 200 with the item, or the stream `{"items": [...], "cursor": ...}`
  - 204 for a key that doesn't exist
  - 400 `invalid_parameter` for bad or unknown query parameters
  - 401 no or bad token, or a service account token
  - 403 `forbidden` for a member short of MFA
  - 404 `not_found` for a name no visible project has
  - 409 `ambiguous_name`, `scheduled_for_deletion`
- Request fields: query `key` (pattern with `*`), `limit`, `cursor`,
  `created_after`, `created_before`, `updated_after`, `updated_before`,
  `project_id`
- Response fields: item `key`, `value`, `created`, `updated`; stream `items`,
  `cursor`
- Migrations: none
- Authorisation: `{:collections, :access_collection}`, any standing on the
  project (a role, or support access)
- Unsure about:
  - A missing key answers 204, not 404. The spec and the code agree, because
    adaptors treat 404 as a missing collection.

## COLLECTION-04 Editor can delete items from a collection

- Status: done (routes already existed; story tests added)
- Routes:
  - DELETE /collections/:name/:key
  - DELETE /collections/:name
  - DELETE /collections/:name?key=pattern
- Status codes:
  - 200 `{"key": ..., "deleted": n}`, including `deleted: 0` for a missing key
  - 401, 404, 409 as for writing
  - 403 `forbidden` for a viewer on a single delete, and for an editor or viewer
    deleting all (or many) items
- Request fields: path `key`, or query `key` pattern for many
- Response fields: `key` (the key, the pattern or null), `deleted`
- Migrations: none
- Authorisation: single key `{:collections, :delete_collection_item}`, editor or
  above; all or many `{:collections, :delete_all_collection_items}`, owner or
  admin
- Unsure about:
  - Whether a pattern delete (`?key=patient-*`) counts as "deleting all items".
    The code treats both as the same action, needing admin. I kept that, since a
    broad pattern can wipe the collection.

## COLLECTION-05 Admin can rename a collection

- Status: done (route already existed; story tests added)
- Routes:
  - PUT /api/projects/:project_id/collections/:id
- Status codes: as for COLLECTION-01, with 200 on rename, and 409
  `concurrent_edit` when another request deletes the collection mid-rename
- Request fields: `name`, optional `id`
- Response fields: `data.id`, `data.project_id`, `data.name`
- Migrations: none
- Authorisation: as for COLLECTION-01 (`:manage_collection`, owner or admin)
- Unsure about:
  - Rename shares the create route. The spec does it that way, so I kept it.
    Items stay with the collection, which the story test checks by reading an
    item under the new name.
  - Moving a collection to another project is not possible (409 `id_taken`), as
    the spec says.

## COLLECTION-06 Admin can delete a collection

- Status: done (built in this run)
- Routes:
  - DELETE /api/projects/:project_id/collections/:id
- Status codes:
  - 204 no body
  - 400 `invalid_parameter` for an id that isn't a UUID, to a permitted caller;
    for a `project_id` that isn't a UUID, only to a superuser or the service
    account
  - 401 no or bad token
  - 403 `insufficient_scope` for a service account without `collections:write`
  - 403 `forbidden` for an editor, a viewer, a non-member, or a member short of
    MFA, whatever the ids
  - 404 `not_found` for an id with no collection in the project (including
    another project's collection, and a second delete), to a permitted caller;
    for an unknown project, only to a superuser or the service account
  - 409 `scheduled_for_deletion` for a project being deleted, to its owners and
    admins
  - 409 `concurrent_edit` when another request deletes the collection mid-delete
- Request fields: none
- Response fields: none
- Migrations: none. Items already cascade on delete
  (`collection_items.collection_id` foreign key is `ON DELETE CASCADE`)
- Authorisation: new policy action `{:collections, :delete_collection}`: owner
  or admin of the project, an instance superuser, or the service account, all
  needing `collections:write` and met MFA. `AuthorizeAction` checks the grant,
  then `Target.in_project/5` asks the policy and looks the collection up in the
  path's project
- Unsure about:
  - Superusers. The spec allows a superuser's personal access token here but not
    on `GET`/`PUT`. I added a separate `:delete_collection` action rather than
    widening `:manage_collection`, so `GET` and `PUT` stay as they were.
  - A second delete answers 404, not 204. The spec doesn't say. The conventions
    say a permitted caller hears 404 for a missing record, so I went with that.
  - Audit. The spec's note says the context function records no audit event and
    the route must. I added `Collections.delete_collection/2`, which deletes,
    gives the plan its storage back (`CollectionHook.handle_delete/2`) and
    writes a `deleted` audit event with the old name and project, in one
    transaction. I added `deleted` to `Lightning.Collections.Audit`'s events.
  - The two LiveView pages still call the old `delete_collection/1`, which
    doesn't audit. I left them alone to keep this change to the API; moving them
    over to `/2` is a small follow-up.
  - The "removes all its items" requirement is met by the existing cascade. The
    test checks the items are gone and another collection's items stay.
  - I didn't build the list routes (`GET /api/projects/:project_id/collections`,
    `GET /api/collections`) because no story here asks for them.

## Where I stopped

All six stories are done. Stories 01 to 05 were already built at the base
commit; I checked them against the spec and added story tests. Story 06 is the
new route. Not done, because no story asked for them: the two list routes, and
switching the LiveView delete buttons to the audited `delete_collection/2`. The
new route isn't added to `project_mfa_enforcement_test.exs`'s sweep, because the
existing `GET`/`PUT` collection routes aren't in it either; the unmet-MFA rows
are in the route's own table test instead.

## Test run

```
mix test test/lightning_web/controllers/api/collection_deleting_test.exs \
  test/lightning_web/collections/ \
  test/lightning/policies/collections_test.exs \
  test/lightning_web/controllers/api/collection_controller_test.exs \
  test/lightning/collections_test.exs \
  test/lightning_web/api/ \
  test/lightning_web/auth_test.exs \
  test/lightning_web/controllers/project_mfa_enforcement_test.exs
```

351 tests, 0 failures.

Also run:
`mix test test/lightning_web/live/project_live/ test/lightning_web/live/collection_live/`,
104 tests, 0 failures.
