# v3 API divergence experiment: inputs

The exact instructions every session in the experiment was given, and the inputs they were built from.

- Starting commit (openfn/lightning, tip of origin/v3): 4103af7fadf64609f262cfd40ed23d3576b35f47
- API spec (OpenFn/lightning-api-spec, main): cd7628a24bd63ed418c1f43dadab5197cdb7548f
- feature-map.yaml: the terminus (161 stories, 16 areas)
- stories.csv: every story, its counts of requirements, scenarios and area entities, and why it was left out, if it was
- areas.json: the 145 in-scope stories by area
- prompts/: one file per session (checks-<area>, b-run<N>-<area>, a-run<N>); gen/gen.py generated them
- gen/setup.sh: the container setup script (prebuilt Erlang 28.5.0.8 and Elixir 1.19.7, libsodium, Lightning precompiled)

Left out: the WORKER area (worker websocket protocol), and WORKFLOW-06, 09, 24, 25 (live/client-side editing),
WORKFLOW-26, 27 (retired in v3), RUN-04, RUN-05 (system-initiated), MONITOR-04, 05 (system emails), ADMIN-15 (UI page only).
