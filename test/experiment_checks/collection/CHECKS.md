# Frozen checks: COLLECTION

Black-box ExUnit checks for the six COLLECTION stories, written against
OpenFn/lightning-api-spec at `cd7628a`, run from Lightning base commit
`4103af7`. Each test drives the spec's routes over HTTP and asserts on status,
response body, headers and rows in `collections` / `collection_items`.

Run: `mix test test/experiment_checks/collection`. At base: 36 tests, 30 pass, 6
fail. The 6 failures are every COLLECTION-06 test:
`DELETE /api/projects/:project_id/collections/:id` is Private in the spec and
has no route at base, so it answers 404 `not_found` (the unknown-route answer).

## Tests

| Story         | Line                                   | Test                                                                                                        | File                     | Passes at base |
| ------------- | -------------------------------------- | ----------------------------------------------------------------------------------------------------------- | ------------------------ | -------------- |
| COLLECTION-01 | `story`                                | COLLECTION-01 story an admin creates a collection in a project under the path id                            | `collection_01_test.exs` | yes            |
| COLLECTION-01 | `req:1`                                | COLLECTION-01 req:1 names are unique within the project, but may repeat across projects                     | `collection_01_test.exs` | yes            |
| COLLECTION-01 | `cross:role.none`                      | COLLECTION-01 cross:role.none a caller who is not a collaborator is refused 403 and nothing is created      | `collection_01_test.exs` | yes            |
| COLLECTION-01 | `cross:auth.mfa_missing`               | COLLECTION-01 cross:auth.mfa_missing an admin without MFA on a project requiring it is refused 403          | `collection_01_test.exs` | yes            |
| COLLECTION-01 | `cross:project.scheduled_for_deletion` | COLLECTION-01 cross:project.scheduled_for_deletion creating in a project scheduled for deletion answers 409 | `collection_01_test.exs` | yes            |
| COLLECTION-01 | `cross:auth.missing_grant`             | COLLECTION-01 cross:auth.missing_grant a token without collections:write is refused 403 insufficient_scope  | `collection_01_test.exs` | yes            |
| COLLECTION-02 | `story`                                | COLLECTION-02 story an editor writes an item to a collection                                                | `collection_02_test.exs` | yes            |
| COLLECTION-02 | `req:1`                                | COLLECTION-02 req:1 an editor writes a single item or a batch of items                                      | `collection_02_test.exs` | yes            |
| COLLECTION-02 | `req:2`                                | COLLECTION-02 req:2 a run reads and writes its own project's collections, and not another project's         | `collection_02_test.exs` | yes            |
| COLLECTION-02 | `cross:role.none`                      | COLLECTION-02 cross:role.none a caller who is not a collaborator hears 404 and nothing is written           | `collection_02_test.exs` | yes            |
| COLLECTION-02 | `cross:auth.mfa_missing`               | COLLECTION-02 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused 403         | `collection_02_test.exs` | yes            |
| COLLECTION-02 | `cross:project.scheduled_for_deletion` | COLLECTION-02 cross:project.scheduled_for_deletion writing in a project scheduled for deletion answers 409  | `collection_02_test.exs` | yes            |
| COLLECTION-02 | `cross:auth.missing_grant`             | COLLECTION-02 cross:auth.missing_grant a service account token is refused 401 invalid_token                 | `collection_02_test.exs` | yes            |
| COLLECTION-03 | `story`                                | COLLECTION-03 story a viewer reads one item and streams the collection's items                              | `collection_03_test.exs` | yes            |
| COLLECTION-03 | `cross:role.none`                      | COLLECTION-03 cross:role.none a caller who is not a collaborator hears 404                                  | `collection_03_test.exs` | yes            |
| COLLECTION-03 | `cross:auth.mfa_missing`               | COLLECTION-03 cross:auth.mfa_missing a viewer without MFA on a project requiring it is refused 403          | `collection_03_test.exs` | yes            |
| COLLECTION-03 | `cross:project.scheduled_for_deletion` | COLLECTION-03 cross:project.scheduled_for_deletion reading in a project scheduled for deletion answers 409  | `collection_03_test.exs` | yes            |
| COLLECTION-03 | `cross:auth.missing_grant`             | COLLECTION-03 cross:auth.missing_grant a service account token is refused 401 invalid_token                 | `collection_03_test.exs` | yes            |
| COLLECTION-04 | `story`                                | COLLECTION-04 story an editor deletes an item from a collection                                             | `collection_04_test.exs` | yes            |
| COLLECTION-04 | `req:1`                                | COLLECTION-04 req:1 deleting all items needs admin: an editor is refused 403, an admin deletes them         | `collection_04_test.exs` | yes            |
| COLLECTION-04 | `req:2`                                | COLLECTION-04 req:2 deleting a missing item is not an error                                                 | `collection_04_test.exs` | yes            |
| COLLECTION-04 | `cross:role.none`                      | COLLECTION-04 cross:role.none a caller who is not a collaborator hears 404 and nothing is deleted           | `collection_04_test.exs` | yes            |
| COLLECTION-04 | `cross:auth.mfa_missing`               | COLLECTION-04 cross:auth.mfa_missing an editor without MFA on a project requiring it is refused 403         | `collection_04_test.exs` | yes            |
| COLLECTION-04 | `cross:project.scheduled_for_deletion` | COLLECTION-04 cross:project.scheduled_for_deletion deleting in a project scheduled for deletion answers 409 | `collection_04_test.exs` | yes            |
| COLLECTION-04 | `cross:auth.missing_grant`             | COLLECTION-04 cross:auth.missing_grant a service account token is refused 401 invalid_token                 | `collection_04_test.exs` | yes            |
| COLLECTION-05 | `story`                                | COLLECTION-05 story an admin renames a collection, keeping its items                                        | `collection_05_test.exs` | yes            |
| COLLECTION-05 | `cross:role.none`                      | COLLECTION-05 cross:role.none a caller who is not a collaborator is refused 403 and the name is unchanged   | `collection_05_test.exs` | yes            |
| COLLECTION-05 | `cross:auth.mfa_missing`               | COLLECTION-05 cross:auth.mfa_missing an admin without MFA on a project requiring it is refused 403          | `collection_05_test.exs` | yes            |
| COLLECTION-05 | `cross:project.scheduled_for_deletion` | COLLECTION-05 cross:project.scheduled_for_deletion renaming in a project scheduled for deletion answers 409 | `collection_05_test.exs` | yes            |
| COLLECTION-05 | `cross:auth.missing_grant`             | COLLECTION-05 cross:auth.missing_grant a token without collections:write is refused 403 insufficient_scope  | `collection_05_test.exs` | yes            |
| COLLECTION-06 | `story`                                | COLLECTION-06 story an admin deletes a collection and it is gone                                            | `collection_06_test.exs` | no             |
| COLLECTION-06 | `req:1`                                | COLLECTION-06 req:1 deleting a collection removes all its items                                             | `collection_06_test.exs` | no             |
| COLLECTION-06 | `cross:role.none`                      | COLLECTION-06 cross:role.none a caller who is not a collaborator is refused 403 and nothing is deleted      | `collection_06_test.exs` | no             |
| COLLECTION-06 | `cross:auth.mfa_missing`               | COLLECTION-06 cross:auth.mfa_missing an admin without MFA on a project requiring it is refused 403          | `collection_06_test.exs` | no             |
| COLLECTION-06 | `cross:project.scheduled_for_deletion` | COLLECTION-06 cross:project.scheduled_for_deletion deleting in a project scheduled for deletion answers 409 | `collection_06_test.exs` | no             |
| COLLECTION-06 | `cross:auth.missing_grant`             | COLLECTION-06 cross:auth.missing_grant a token without collections:write is refused 403 insufficient_scope  | `collection_06_test.exs` | no             |

## Untestable lines

None. Every story line has a route in the spec. The six stories list no
story-specific scenarios, so the only `scen:` lines are none; the four
cross-cutting scenarios are tested for every story.

## Deviation from the requested tag format

The brief asked for `@tag story: "...", line: "..."`. ExUnit reserves the
`:line` tag ("cannot set tag :line because it is reserved by ExUnit"), so a file
tagged that way does not compile. The tests use
`@tag story: "...", story_line: "..."` instead. The test names still carry
`<STORY-ID> <line key>` and `manifest.json` uses `"line"` as asked. Filter with
e.g. `mix test test/experiment_checks/collection --only story_line:req:1`.

## Ambiguous readings chosen

1. **Paths.** The spec gives `/api/projects/:project_id/collections/:id` and
   `/collections/...`, with no `/api/v3` prefix. The checks call those paths as
   written. A build that only adds the routes under `/api/v3` fails them.
2. **Which route proves each story.** COLLECTION-01 and -05:
   `PUT /api/projects/:project_id/collections/:id` (create on a free id, rename
   on an existing one). COLLECTION-02: `PUT /collections/:name/:key` and
   `POST /collections/:name`. COLLECTION-03: `GET /collections/:name/:key` and
   `GET /collections/:name`. COLLECTION-04: `DELETE /collections/:name/:key` and
   `DELETE /collections/:name`. COLLECTION-06:
   `DELETE /api/projects/:project_id/collections/:id`.
3. **cross:role.none.** The cross-cutting scenario says "the project is not
   found". The spec answers differently per route family, and the checks follow
   the spec: the management routes (01, 05, 06) answer 403 `forbidden` to a
   caller who isn't an owner or admin "whatever the ids" (errors.md: 403 means
   "you may not do this, or it might not exist"); the item routes (02, 03, 04)
   answer 404 `not_found`, as collections.md says they do "rather than 403 for
   what you can't see".
4. **cross:project.scheduled_for_deletion.** The scenario says "the project is
   not found"; the spec says 409 `scheduled_for_deletion` to a caller the
   project would otherwise allow (management routes) or to its members (item
   routes). Tested with a member holding the story's role, expecting 409.
5. **cross:auth.mfa_missing.** "Sent to set up MFA" has no HTTP meaning; the
   spec answers 403 `forbidden` to a caller who hasn't met the project's MFA
   requirement on both route families. Tested with a user whose `mfa_enabled` is
   false on a project with `requires_mfa: true`, with the story's role (reads
   included: the item API says the same 403 for reads).
6. **cross:auth.missing_grant on the item API.** Personal access tokens and run
   tokens carry no grants; the spec says a service account token "answers 401
   `invalid_token`" on `/collections`. The checks send a service account token
   holding only `projects:write` and expect 401 `invalid_token` with a
   `WWW-Authenticate` header. On the management routes the same token expects
   403 `insufficient_scope`, the body's `scope` naming `collections:write`
   (accepted as a space-separated string or a list), and a `WWW-Authenticate`
   value containing `error="insufficient_scope"` and `collections:write`.
7. **COLLECTION-01 req:1.** "Unique within the project" is tested both ways: a
   second `patients` in the same project is 422 `invalid` with an entry at
   `#/name` coded `taken` (errors.md: never a 409), and the same name in another
   project is created (201).
8. **COLLECTION-02 req:2.** "A run can read and write its own project's
   collections" is tested with a run token writing then reading in its own
   project, plus the converse: the same token on another project's collection
   hears 404 `not_found` and writes nothing.
9. **COLLECTION-04 req:1.** "Deleting all items needs admin" is tested as
   `DELETE /collections/:name` without `key`: an editor gets 403 `forbidden` and
   the items stay; an admin gets `{"key": null, "deleted": 2}`.
10. **COLLECTION-04 req:2.** A missing key answers 200
    `{"key": "<key>", "deleted": 0}`, per the spec, never 404.
11. **COLLECTION-02 req:1 batch count.** A batch of three items, one of which
    overwrites an existing key, expects `"upserted": 3`: the spec says `<count>`
    of items sent, and doesn't separate inserts from updates.
12. **Error bodies.** Checks assert the status, `code` and `status` members, and
    for 422 the entry's `pointer` and `code`. They don't assert `detail`
    wording, `title` or content type, which the spec says may change or depends
    on `Accept`. Requests send `Accept: application/json`.
13. **Request bodies** are sent as JSON with `Content-Type: application/json`,
    per conventions.md, not as form params.
14. **COLLECTION-06 story.** After the delete (204, empty body), a `GET` of the
    same id by the same admin expects 404 `not_found`. req:1 also expects
    `GET /collections/<old name>/k1` to answer 404, and a sibling collection's
    items to be untouched.
15. **COLLECTION-05 story.** After the rename, the item is read back through
    `GET /collections/<new name>/k1`, so the rename must reach the item API.

## Setup the checks rely on (all present at base)

Factories in `test/support/factories.ex` (`:user`, `:project`, `:collection`,
`:collection_item`, `:simple_workflow`, `:workorder`, `:dataclip`, `:run`),
`Lightning.Accounts.generate_api_token/1`,
`Lightning.Workers.generate_run_token/1`,
`Lightning.ServiceAccountHelpers.with_service_account/2`, and schemaless queries
on the `collections` and `collection_items` tables.
