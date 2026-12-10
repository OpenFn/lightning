import yaml, json, sys, os
D='/tmp/claude-0/s/355625895202/scratchpad'
m=yaml.safe_load(open(f'{D}/feature-map.yaml'))
areas=json.load(open(f'{D}/areas.json'))
BASE='4103af7fadf64609f262cfd40ed23d3576b35f47'
SPEC='cd7628a24bd63ed418c1f43dadab5197cdb7548f'
ARM_A=['COLLECTION-05','PROJECT-03','CREDENTIAL-07','COLLAB-05','PROJECT-12','SANDBOX-04','WORKFLOW-04','WORKFLOW-33','GITHUB-02','PROJECT-13','WORKFLOW-37','SANDBOX-07']
amap={a['id']:a for a in m['areas']}
smap={s['id']:(a,s) for a in m['areas'] for s in a['stories']}
def stories_yaml(ids):
    out={}
    for i in ids:
        a,s=smap[i]
        out.setdefault(a['id'],{'name':a['name'],'entities':a['entities'],'stories':[]})['stories'].append(s)
    return yaml.safe_dump(out,sort_keys=False,width=100)
COMMON_HEAD=f"""You are one session in an overnight experiment on OpenFn's Lightning. The experiment measures how much uncertainty there is in building Lightning's v3 API by having several sessions build the same thing independently and comparing where they disagree. Nobody is watching: never stop to ask a question. Where something is unclear, choose, write the choice down, and carry on.

SETUP (do this first)
1. In the lightning checkout: `git checkout -B $BRANCH {BASE}` and confirm `git rev-parse HEAD` is {BASE}. Every session starts from exactly this commit.
2. `source /etc/profile.d/elixir.sh` (Erlang 28 + Elixir 1.19 are in /opt). Start Postgres: `service postgresql start && su postgres -c "psql -qc \\"ALTER USER postgres PASSWORD 'postgres';\\""`.
3. The container's setup script normally precompiled Lightning. If `MIX_ENV=test mix compile` is not already clean, run `mix deps.get`, `MIX_ENV=test mix compile` and `MIX_ENV=test mix lightning.install_runtime` (the last creates priv/openfn, which the app needs to boot). A quick check that the setup works: `mix test test/lightning_web/controllers/api/collection_controller_test.exs` passes at the base commit.
4. Run `date -u` and note the time. You have about 90 minutes of work from here.

GIT RULES
- Commit to $BRANCH and push it with `git push -u origin $BRANCH` (retry network errors with backoff). Push at least every time a story is done, so a stop loses little.
- Never open a pull request. Never push to any other branch.
- Never fetch, check out, diff against, or read any other `experiment/*` branch, or any branch except your own. Fetch only your own branch by name if you need to.

TIME BOX
At about 90 minutes from SETUP step 4, stop starting new work: commit and push what you have, and say plainly in your written notes where you got stuck and what is unfinished. An unfinished build is a valid result.

TESTS
Never skip, disable, tag out, or weaken a test to get a pass. A failing test is a result: leave it failing and record it.
"""
SPEC_STEP=f"""
SPEC ACCESS
Attach the API spec read-only with the add_repo tool (owner OpenFn, repo lightning-api-spec, access read), clone it as the tool says (beside the lightning checkout, not inside it), and `git checkout {SPEC}` there. Read spec/README.md, spec/conventions.md, spec/errors.md and notes/register.md, then the spec pages for your stories.
"""
CROSS=yaml.safe_dump({'scenarios':m['scenarios'],'cross_cutting_scenarios':m['cross_cutting_scenarios']},sort_keys=False,width=100)
MAPNOTE="""The stories come from Lightning's feature map. Its rules: project roles, lowest first, are viewer < editor < admin < owner. "Main" is the project itself, as opposed to one of its sandboxes. Cross-cutting scenarios apply to every story in scope without being listed. The map describes Lightning v3.0 with every feature flag off.
"""
def checks_prompt(area):
    ids=areas[area]; br=f'experiment/checks-{area.lower()}'
    return (COMMON_HEAD.replace('$BRANCH',br)+SPEC_STEP+f"""
YOUR JOB: WRITE THE FROZEN CHECKS FOR AREA {area}
You write ExUnit tests that will later be run, unchanged, against several independent builds of this area's API. The builders never see your tests. So the tests must judge only what the spec promises, from outside, over HTTP.

Rules for the checks:
- Put them in test/experiment_checks/{area.lower()}/, one file per story (e.g. {ids[0].lower().replace('-','_')}_test.exs), modules under LightningWeb.ExperimentChecks.{area.title()}. Use LightningWeb.ConnCase and async: true where you can.
- Black box: drive everything through HTTP requests to the spec's routes (Phoenix.ConnTest). Set up data only with factories in test/support/factories.ex and helpers that exist at the base commit, and Repo inserts of schemas that exist at the base commit. Assert on status codes, response bodies and headers as the spec states them, and on database rows only for tables that exist at the base commit. Never call a function or module that does not exist at the base commit: the files must compile against any build.
- One test per line of the story. For each story write: one test for the story's main promise (its "story" sentence), one test per requirement line, one test per scenario line in the story, and one test per cross-cutting scenario that applies to it (role.none, auth.mfa_missing and project.scheduled_for_deletion for every project-scoped story; auth.missing_grant for every story that can be done with a token). Where the spec gives no route that could make a line true, don't write a test for it; list it in CHECKS.md as untestable with the reason.
- Name every test with its story ID and line, and tag it, exactly like this:
    @tag story: "PROJECT-03", story_line: "req:1"
    test "PROJECT-03 req:1 changes stay with the sandbox ..." do
  The story_line values: "story" for the main promise, "req:N" for the Nth requirement, "scen:<scenario key>" for a story scenario, "cross:<scenario key>" for a cross-cutting one.
- Base the expected status codes and error codes on spec/errors.md and the order of checks there, and request and response shapes on the spec pages. Where the spec is ambiguous, pick the reading that is most clearly stated and note it in CHECKS.md.
- Every file must compile. Run the whole folder at the base commit (`mix test test/experiment_checks/{area.lower()}`). Most tests will fail there because the routes aren't built yet; that's expected. Record which pass at base.

Also write test/experiment_checks/{area.lower()}/CHECKS.md: a table of every test (story, line, test name, file, passes at base yes/no), then the untestable lines with reasons, then the ambiguous spec readings you chose.

Also write test/experiment_checks/{area.lower()}/manifest.json: a list of {{"story","line","test"}} objects, one per test.

Stories in your area that are in scope ({len(ids)}):
```yaml
{stories_yaml(ids)}```
Scenario definitions and cross-cutting scenarios:
```yaml
{CROSS}```
{MAPNOTE}
When you finish, reply with one line: the number of tests written, how many pass at base, and the commit SHA you pushed.
""")
def builder_prompt(ids, br, arm, label):
    spec = SPEC_STEP if arm=="B" else """
SPEC ACCESS
You do NOT get the API spec. Do not attach, clone, fetch or read OpenFn/lightning-api-spec, and do not look for copies of it elsewhere. Design your own routes, status codes and request and response shapes from the stories, the existing code in the repo, and its CLAUDE.md and .claude/rules.
"""
    follow = "Follow the spec's routes and conventions (spec/conventions.md, spec/errors.md and the page for each story) and the repo's CLAUDE.md and .claude/rules. Where the spec gives a route for a story, build that route as specified; where it doesn't, design one in the spec's style and say so in DECISIONS.md." if arm=='B' else "Design the HTTP API for these stories yourself. Follow the repo's CLAUDE.md and .claude/rules, and the conventions of the API routes already in the codebase."
    return (COMMON_HEAD.replace('$BRANCH',br)+spec+f"""
YOUR JOB: BUILD {label}
Build the API that makes these stories true: every requirement line and scenario line, and the cross-cutting scenarios that apply. {follow}

- Work story by story. For each, write your own tests (ExUnit, under test/), make them pass, commit and push. Run `mix format` and keep the build free of compile warnings (warnings_as_errors is on).
- Request/response only: build HTTP routes, not LiveView pages.
- Before stopping, run your whole set of new tests and the existing tests near what you changed, and record the result.

Write DECISIONS.md at the repo root. For each story, in this exact shape:

## <STORY-ID> <story sentence>
- Status: done | partial | not started
- Routes: METHOD /path, one per line
- Status codes: for success and for each refusal (and which error code)
- Request fields:
- Response fields:
- Migrations: table and column changes, or none
- Authorisation: how it is enforced (which policy, role, scope or token grant)
- Unsure about: each thing you were unsure of, the options you saw, and which you chose and why

End DECISIONS.md with a section "## Where I stopped" (what is unfinished and why) and "## Test run" (the command and pass/fail counts).

Stories to build ({len(ids)}):
```yaml
{stories_yaml(ids)}```
Scenario definitions and cross-cutting scenarios:
```yaml
{CROSS}```
{MAPNOTE}
When you finish, reply with one line: stories done / partial / not started, and the commit SHA you pushed.
""")
os.makedirs(f'{D}/prompts',exist_ok=True)
for a in areas:
    open(f'{D}/prompts/checks-{a.lower()}.txt','w').write(checks_prompt(a))
    for n in range(1,6):
        open(f'{D}/prompts/b-run{n}-{a.lower()}.txt','w').write(builder_prompt(areas[a],f'experiment/b-run{n}-{a.lower()}','B',f'AREA {a}'))
for n in range(1,6):
    open(f'{D}/prompts/a-run{n}.txt','w').write(builder_prompt(ARM_A,f'experiment/a-run{n}','A','THESE 12 STORIES'))
print(len(os.listdir(f'{D}/prompts')))

# ---- scorers ----
SCORE_HEAD = COMMON_HEAD.split("TIME BOX")[0].replace("$BRANCH","$SBRANCH").split("GIT RULES")[0] + f"""GIT RULES
- You read other branches: that is your job. You push only to $SBRANCH. Never push to any other branch, never open a pull request, never change a build branch or experiment/checks.
- Push with `git push -u origin $SBRANCH`, retrying network errors with backoff.

"""
def scorer_prompt(area):
    ids=areas[area]; a=area.lower(); sb=f'experiment/score-{a}'
    return SCORE_HEAD.replace('$SBRANCH',sb).replace('git checkout -B experiment/score','git checkout -B experiment/score') + f"""YOUR JOB: SCORE AREA {area}
Three independent builds of area {area} were made from the same commit ({BASE}), each following the API spec: experiment/b-run1-{a}, experiment/b-run2-{a}, experiment/b-run3-{a}. A separate session wrote frozen checks (ExUnit tests over HTTP) that the builders never saw: they are in test/experiment_checks/{a}/ on experiment/checks, frozen at commit 560c3dfe8b7cf70ceb581509ec76967994f4849e (use exactly that commit). You score the builds two ways. Never edit a check or a build to change a result: a failing check is a result.

1. CHECKS. Fetch experiment/checks and the three build branches by name. For each run N:
   - Make a worktree of experiment/b-runN-{a} (`git worktree add ../runN origin/experiment/b-runN-{a}` after fetching), copy test/experiment_checks/{a}/ from experiment/checks into it unchanged, and run them with their own database: `cd ../runN && MIX_TEST_PARTITION=N mix test test/experiment_checks/{a}` (deps: symlink or copy deps/ and run mix deps.get; the test alias creates and migrates the database). Record each test's result by its story and story_line tags (pass, fail, or error). The JUnit report in test/reports/ has every test's name and outcome.
   - If the build plus checks do not compile, record every check for that run as "error" with the compiler's first error, and move on.
   - Also record `git diff --shortstat {BASE} origin/experiment/b-runN-{a}` and `git diff --name-only` count, and the build's final commit SHA.
   - Also run the checks once at the base commit (copy into a worktree at {BASE}) so the report can tell what the builds added.
2. DIVERGENCE. For each story below, read the three builds' DECISIONS.md entries and the code each changed for it. Class the three builds:
   - agree: all three made the same choices (routes, status codes, request and response fields, migrations, authorisation approach);
   - split: two camps;
   - scatter: three camps (all differ).
   Ignore differences that are only naming or code style. A build that didn't attempt a story is its own camp, and say so. Say in one or two sentences what the disagreement is about, and for a split or scatter, state it as the decision a person needs to make ("Should renaming a collection keep its old name as an alias? Run 1 and 3 say no, run 2 yes").
   Also note where all three builds agree and all three fail the same checks: these are shared blind spots, so say what they all missed.

Write, on a branch {sb} made from {BASE}, a folder experiment/score/{a}/ with:
- score.json: {{"area":"{area}", "base":[{{"story","story_line","test","result"}}], "runs":[{{"run":N, "branch", "sha", "compiled":bool, "compile_error", "files_changed", "insertions", "deletions", "checks":[{{"story","story_line","test","result"}}]}}], "stories":[{{"story","class","camps":[[run numbers]],"about","decision","blind_spot"}}]}}
- SCORE.md: a short readable summary: a table of story × run with checks passed/total, the class of each story, the decisions, the blind spots, and anything that stopped you scoring a run.

Stories in this area:
```yaml
{stories_yaml(ids)}```
Time box: about 90 minutes. If you run short, finish the checks for all three runs first, then divergence. When you finish, reply with one line: runs scored, and the SHA you pushed.
"""
def arm_a_scorer_prompt():
    sb='experiment/score-arm-a'
    return SCORE_HEAD.replace('$SBRANCH',sb) + f"""YOUR JOB: SCORE ARM A
Five independent builds were made from the same commit ({BASE}) of the same 12 stories, given only the feature map and not the API spec, so each designed its own routes: experiment/a-run1 to experiment/a-run5. Each has DECISIONS.md at its root.

For each of the 12 stories, read the five builds' DECISIONS.md entries and the code each changed for it, and class them:
- agree: all five made the same choices (routes, status codes, request and response fields, migrations, authorisation approach);
- split: two camps;
- scatter: three or more camps.
Ignore differences that are only naming or code style. A build that didn't attempt a story is its own camp. Say in one or two sentences what the disagreement is about, and state a split or scatter as the decision a person needs to make.
Also give the class using only runs 1 to 3, because arm B (built with the spec) has three runs per story, and the report compares the two arms.
Also record for each run: final SHA, `git diff --shortstat {BASE} <branch>`, files changed, and each story's status from its DECISIONS.md.

Write, on a branch {sb} made from {BASE}, a folder experiment/score/arm-a/ with:
- score.json: {{"runs":[{{"run":N,"branch","sha","files_changed","insertions","deletions","story_status":{{"STORY-ID":"done|partial|not started"}}}}], "stories":[{{"story","class_5","camps_5":[[runs]],"class_3","camps_3":[[runs]],"about","decision"}}]}}
- SCORE.md: a short readable summary of the same.

The stories:
```yaml
{stories_yaml(ARM_A)}```
Time box: about 90 minutes. When you finish, reply with one line: runs read, and the SHA you pushed.
"""
for a in areas:
    open(f'{D}/prompts/score-{a.lower()}.txt','w').write(scorer_prompt(a))
open(f'{D}/prompts/score-arm-a.txt','w').write(arm_a_scorer_prompt())
