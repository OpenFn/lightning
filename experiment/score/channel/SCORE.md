# Score: area CHANNEL (proxying through channels)

Base `4103af7`. Frozen checks from `experiment/checks` at `560c3df`
(`test/experiment_checks/channel/`, 33 tests), copied unchanged into each build
and run with its own database. All three builds compiled.

| Run  | Branch                      | SHA       | Files | +/-       | Checks passed |
| ---- | --------------------------- | --------- | ----- | --------- | ------------- |
| base | (base commit)               | `4103af7` | -     | -         | 3/33          |
| 1    | experiment/b-run1-channel   | `a9a600b` | 13    | +1968/-22 | 31/33         |
| 2    | experiment/b-run2-channel   | `0c3e300` | 13    | +2045/-15 | 31/33         |
| 3    | experiment/b-run3-channel   | `332f0db` | 16    | +2227/-8  | 3/33          |

## Checks passed by story

| Story                       | Base | Run 1 | Run 2 | Run 3 | Run 3 at /api/v3 (diagnostic) | Class   |
| --------------------------- | ---- | ----- | ----- | ----- | ----------------------------- | ------- |
| CHANNEL-01 create           | 0/6  | 6/6   | 6/6   | 0/6   | 3/6                           | split   |
| CHANNEL-02 send through     | 3/4  | 3/4   | 3/4   | 3/4   | 3/4                           | agree   |
| CHANNEL-03 request log      | 0/6  | 6/6   | 6/6   | 0/6   | 5/6                           | scatter |
| CHANNEL-04 edit             | 0/5  | 5/5   | 5/5   | 0/5   | 3/5                           | split   |
| CHANNEL-05 off and on       | 0/6  | 6/6   | 6/6   | 0/6   | 3/6                           | split   |
| CHANNEL-06 delete           | 0/6  | 5/6   | 5/6   | 0/6   | 4/6                           | split   |

Run 3's real score is 3/33, the same three proxy checks that pass at base. It
built every management route under `/api/v3` only, and the checks call `/api`,
so every management call hit the catch-all 404. The diagnostic column is **not
the score**. It re-runs the same checks in a throwaway copy with only the path
prefix rewritten, to show how much of the gap is the prefix (18 checks) and how
much is behaviour (12 more checks still fail: 422 because run 3 wants a
JSON:API `{data: {attributes}}` body, and 200/204 where the checks expect the
service account to be refused). Details are in `score.json` under
`runs[2].diagnostic_only_prefix_v3`.

## The decisions a person needs to make

Almost all the divergence comes from one fork that runs 1 and 2 took one way and
run 3 the other. It shows up in every management story:

1. **v2 or v3?** Should the channel management routes be new v2 endpoints at
   `/api/...` with a flat body (runs 1 and 2, the spec's paths, and the checks),
   or v3 at `/api/v3/...` with a JSON:API `data.attributes` body (run 3)? Run 3
   followed the base repo's own rule, in `API.md` and the router comment: "New
   shapes go under `/api/v3`". The spec writes `/api/projects/...` but shows
   resource-object responses. Runs 1 and 2 saw the same tension and went with
   the spec's paths. **The spec and the repo rule disagree, and that
   disagreement is the main result for this area.**
2. **May the service account manage channels?** Runs 1 and 2 say no (403
   `forbidden`, because the spec says "personal access token" for every route).
   Run 3 says yes, because the existing `ProjectUsers` policy and its tests
   already let the `:operator` role do it, and it widened the audit trail to
   accept a non-user actor. Runs 1 and 2 also differ on *where* they refuse:
   run 1 uses a new `Lightning.Policies.Channels` module, run 2 checks in the
   controllers. That's the same behaviour, so I didn't count it as a camp.
3. **CHANNEL-03 only: page meta on the request-log list?** Run 1 says no (the
   spec only gives page meta to runs, work orders and log lines). Runs 2 and 3
   say yes. With the v2/v3 split on top, that gives three camps (scatter).

Where all three agree: reuse `projects:write` rather than a new
`channels:write` grant (all three flagged this as a call someone should make);
no migrations; client auth (`client_auth_method_ids`) and destination auth
(`destination_credential_id`, as a credential id mapped to the project link)
are separate fields; PUT is a full replace, so toggling means resending
everything (all three flagged this too); a no-op PUT writes nothing; delete
reuses the existing batched `delete_channel/2` with RESTRICT mapped to 409.

## Shared blind spots (all three agree, all three fail)

- **CHANNEL-02, project scheduled for deletion.** All three left the proxy
  untouched ("already built"), and the proxy still forwards requests for a
  channel whose project is being deleted. It answers 500 where the check expects
  404 without calling the destination. Base fails this too. Nobody checked the
  cross-cutting project-deletion case against the proxy.
- **CHANNEL-06, reading a deleted channel's log entry.** After deleting a
  channel, the editor's `GET /api/channel_requests/:id` returns 403 in all three
  builds, where the check expects 404. This one is deliberate: all three applied
  the repo's rule that top-level records hide unknown ids from everyone but the
  service account. So it's a conflict between the repo rule and the
  spec/checks, not an oversight, and someone needs to decide which wins.

## What stopped me scoring

Nothing. All three runs compiled with the checks, and every check ran. Run 3's
low score is a real result: the routes are at a different prefix, not broken.
