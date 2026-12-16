# API

Lightning's API lets a program manage an instance's users, projects, credentials
and collections, and read its workflows, runs and logs.

> #### Still being built {: .warning}
>
> The API is undergoing extensive improvements. Expect fixes and new endpoints.

This page covers what every route shares: tokens, versions, errors and paging.
The routes themselves are described in the OpenAPI spec, served at
`GET /api/openapi.yaml` without a token: what each takes and answers, and which
tokens it accepts. It describes version `2026-12-01`. In development, Lightning
renders it at `/dev/api-docs`.

## Authenticate

Send a token in the `Authorization` header on every request:

```
Authorization: Bearer <token>
```

Three kinds of bearer token work:

- A personal access token, which you create in Lightning under your profile at
  **Personal Access Tokens**. It acts with your own permissions on your projects
  and lasts until you revoke it.
- The service account's access token, for automation that sets up an instance.
  [Service accounts](SERVICE_ACCOUNTS.md) explains how to get one. It carries
  only the token grants it asked for, and each route in the spec names the grant
  it needs.
- A repo connection's token, which Lightning saves as a secret in the GitHub
  repository when you connect a project to it. It can only read and provision
  that one project.

Not every route takes every kind. Each route in the spec lists the ones it
accepts, and refuses the rest with 401 or 403.

Lightning's own web app sends no `Authorization` header. It is authenticated by
the session cookie that signing in sets, and only when the request comes from
Lightning's own pages. A write also needs the session's CSRF token in the
`x-csrf-token` header. The session acts as the person, with their project roles.

## Versions

A version is a release date. Send the one your client is written for in the
`Lightning-API-Version` header, as `YYYY-MM-DD`. The released versions are
`2022-03-01` and `2026-12-01`. A request without the header is for `2022-03-01`.
Any other value is a 400 `invalid_header` whose entry lists the released
versions; a date between two is never rounded to either. Every response names
the version it answered in `Lightning-API-Version`, and lists
`Lightning-API-Version` in `Vary`.

A version keeps every route of the one before it, with the same tokens and
grants, and changes only how some routes read a request and shape a response. A
route a version adds answers 404 to an earlier version. From `2026-12-01`, a
route that writes a record takes a JSON:API resource document,
`{"data": {"type", "attributes"}}`, and its errors point into that document, as
in `#/data/attributes/name`.

## Conventions

- Send request bodies as JSON with `Content-Type: application/json`. Responses
  are JSON, except `GET /api/provision/yaml` and `GET /api/openapi.yaml`, which
  answer YAML.
- Ids are UUIDs.
- A `PUT` that can create a record takes an id you choose. It answers 201 when
  it creates the record and 200 when it replaces one. The spec says which `PUT`
  routes can create.
- Send only the keys a route accepts. A route can refuse any other key with a
  422 whose entry has the code `unknown_key`.
- Lists that page take `page`, from 1, and `page_size`, which defaults to 10 and
  is at most 100. Their `links` give the `next` and `prev` pages.
- A list that takes `include`, a comma-separated list of related records, puts
  them once each in the response's `included`, with each record's
  `relationships` naming them. A relationship you didn't ask for is left out;
  one you asked for with nothing in it is `[]`.

## Errors

Every error from `/api` is an RFC 9457 problem document, except those from the
token endpoint, which
[Service accounts](SERVICE_ACCOUNTS.md#when-the-exchange-is-refused) covers. Its
content type is `application/problem+json` when your `Accept` header names that
type, and `application/json` otherwise.

```json
{
  "type": "about:blank",
  "status": 400,
  "title": "Bad Request",
  "code": "invalid_parameter",
  "detail": "A path or query parameter is not valid. See errors.",
  "errors": [{ "path": "id", "code": "type", "detail": "is not a UUID" }]
}
```

Branch on `code`. It is stable, and each one always comes with the same status.
`title` and `detail` are for people and can change.

`errors` appears when the problem is in specific parts of the request. Each
entry has a `code`, a `detail`, and one member that says where the problem is:

- `pointer`: a JSON Pointer into the request body, such as `#/members/0/email`.
- `parameter`: a query parameter's name.
- `header`: a request header's name, in lower case.
- `path`: a path segment, named as in the spec's paths, such as `id` or
  `project_id`.

These are the codes most callers handle. The full list, entry codes included, is
in `LightningWeb.API.Codes`.

| Status | `code`                   | Meaning                                                                                                                                                                                                 |
| ------ | ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 400    | `invalid_request`        | The `Authorization: Bearer` header is malformed.                                                                                                                                                        |
| 400    | `invalid_parameter`      | A path or query parameter isn't valid. See `errors`.                                                                                                                                                    |
| 400    | `malformed`              | The body isn't a JSON object.                                                                                                                                                                           |
| 400    | `invalid_header`         | A header isn't valid. See `errors`. A write on a session token without the session's `x-csrf-token` gets this.                                                                                          |
| 401    | `unauthenticated`        | The request has no bearer token, or no session token from Lightning's own pages.                                                                                                                        |
| 401    | `invalid_token`          | The token is unknown, revoked or expired, or the route doesn't take that kind of token. An expired service account token says so in `WWW-Authenticate`: `error_description="The access token expired"`. |
| 403    | `insufficient_scope`     | The token lacks the token grant the route needs. `scope` in the body and in `WWW-Authenticate` names it.                                                                                                |
| 403    | `forbidden`              | You may not do this, or the record might not exist.                                                                                                                                                     |
| 404    | `not_found`              | The record doesn't exist, or the route doesn't.                                                                                                                                                         |
| 409    | `id_taken`               | The id belongs to a record elsewhere.                                                                                                                                                                   |
| 409    | `scheduled_for_deletion` | The record is scheduled for deletion.                                                                                                                                                                   |
| 409    | `concurrent_edit`        | Another request changed the record first. Fetch it again and retry.                                                                                                                                     |
| 422    | `invalid`                | The body isn't valid. See `errors`.                                                                                                                                                                     |

### What you hear for a record you name

Lightning checks a request in this order, and the first check that fails
answers:

1. The token: 401, or 400 for a header it can't read.
2. The token grant: 403 `insufficient_scope`.
3. Your permission on the project or record: 403 `forbidden`.
4. The id: 400 `invalid_parameter` if it isn't a UUID, 404 `not_found` if no
   such record exists.
5. The body: 400 or 422.

A caller without permission hears 403 whether the record exists or not, and
whether the id is a UUID or not. Only a caller who may learn which records exist
hears 404 or 400 for the id:

| The id names                                        | 404 and 400 go to                     |
| --------------------------------------------------- | ------------------------------------- |
| A record under `/api/projects/:project_id/`         | Anyone with permission on the project |
| A project                                           | Superusers and the service account    |
| A workflow, job, run or work order at the top level | The service account                   |
| A credential, to read it                            | The service account                   |
| A user                                              | The service account                   |

A record in another project counts as missing. A project scheduled for deletion
answers 409 `scheduled_for_deletion`, but only to a caller who would otherwise
be allowed.
