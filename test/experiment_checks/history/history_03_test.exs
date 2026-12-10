defmodule LightningWeb.ExperimentChecks.History.History03Test do
  @moduledoc """
  HISTORY-03: Viewer can view a dataclip.

  Frozen black-box checks, written from the API spec only.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  @secret "s3cr3t-pa55w0rd-value"

  defp api(conn) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp member(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    {assign_bearer(api(conn), user), user}
  end

  defp plain_dataclip(project) do
    insert(:dataclip,
      project: project,
      type: :step_result,
      body: %{"data" => %{"greeting" => "hello"}}
    )
  end

  setup %{conn: conn} do
    project = insert(:project)
    {viewer, _} = member(conn, project, :viewer)
    %{conn: conn, project: project, viewer: viewer}
  end

  @tag story: "HISTORY-03", story_line: "story"
  test "HISTORY-03 story a viewer can view a dataclip",
       %{viewer: viewer, project: project} do
    dataclip = plain_dataclip(project)

    body = viewer |> get("/api/dataclips/#{dataclip.id}") |> json_response(200)

    assert body["data"]["type"] == "dataclips"
    assert body["data"]["id"] == dataclip.id

    attrs = body["data"]["attributes"]
    assert attrs["type"] == "step_result"
    assert attrs["project_id"] == project.id
    assert attrs["wiped_at"] == nil
    assert attrs["body"] == %{"data" => %{"greeting" => "hello"}}
  end

  @tag story: "HISTORY-03", story_line: "req:1"
  test "HISTORY-03 req:1 values from the step's credentials are masked",
       %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])

    credential =
      insert(:credential, name: "secret-holder", user: owner)
      |> with_body(%{body: %{"password" => @secret}})

    project_credential =
      insert(:project_credential, credential: credential, project: project)

    workflow = insert(:workflow, project: project)
    trigger = insert(:trigger, workflow: workflow)

    job =
      insert(:job, project_credential: project_credential, workflow: workflow)

    input = insert(:dataclip, project: project)

    output =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"data" => %{"echoed" => @secret, "note" => "visible text"}}
      )

    step =
      insert(:step,
        job: job,
        input_dataclip: input,
        output_dataclip: output,
        exit_reason: "success",
        started_at: DateTime.utc_now()
      )

    run =
      insert(:run,
        work_order:
          build(:workorder,
            workflow: workflow,
            dataclip: input,
            trigger: trigger,
            state: :success
          ),
        starting_trigger: trigger,
        state: :success,
        dataclip: input
      )

    insert(:run_step, run: run, step: step)

    {viewer, _} = member(conn, project, :viewer)
    conn = get(viewer, "/api/dataclips/#{output.id}")

    body = json_response(conn, 200)
    refute conn.resp_body =~ @secret
    assert body["data"]["attributes"]["body"]["data"]["note"] == "visible text"
    assert body["data"]["attributes"]["body"]["data"]["echoed"] =~ "***"
  end

  @tag story: "HISTORY-03", story_line: "scen:project.zero_persistence"
  test "HISTORY-03 scen:project.zero_persistence nothing to show",
       %{conn: conn} do
    project = insert(:project, retention_policy: :erase_all)
    {viewer, _} = member(conn, project, :viewer)

    wiped =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: nil,
        wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    body = viewer |> get("/api/dataclips/#{wiped.id}") |> json_response(200)
    attrs = body["data"]["attributes"]

    assert attrs["wiped_at"] != nil

    # "The body's contents are null".
    case attrs["body"] do
      nil -> :ok
      %{} = contents -> assert Enum.all?(Map.values(contents), &is_nil/1)
    end
  end

  @tag story: "HISTORY-03", story_line: "cross:role.none"
  test "HISTORY-03 cross:role.none a non-collaborator is refused",
       %{conn: conn, project: project} do
    dataclip = plain_dataclip(project)
    stranger = assign_bearer(api(conn), insert(:user))

    stranger
    |> get("/api/dataclips/#{dataclip.id}")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "HISTORY-03", story_line: "cross:auth.mfa_missing"
  test "HISTORY-03 cross:auth.mfa_missing a viewer without MFA on an MFA project is refused",
       %{conn: conn} do
    guarded = insert(:project, requires_mfa: true)
    dataclip = plain_dataclip(guarded)
    {viewer, _} = member(conn, guarded, :viewer)

    viewer
    |> get("/api/dataclips/#{dataclip.id}")
    |> assert_problem(403, :forbidden)
  end

  @tag story: "HISTORY-03", story_line: "cross:project.scheduled_for_deletion"
  test "HISTORY-03 cross:project.scheduled_for_deletion a dataclip of a project being deleted is not shown",
       %{conn: conn} do
    doomed =
      insert(:project,
        scheduled_deletion:
          DateTime.utc_now()
          |> DateTime.add(7, :day)
          |> DateTime.truncate(:second)
      )

    dataclip = plain_dataclip(doomed)
    {viewer, _} = member(conn, doomed, :viewer)

    conn = get(viewer, "/api/dataclips/#{dataclip.id}")

    # No project in the path, so the spec's 409 isn't certain here.
    case conn.status do
      403 -> assert_problem(conn, 403, :forbidden)
      404 -> assert_problem(conn, 404, :not_found)
      409 -> assert_problem(conn, 409, :scheduled_for_deletion)
      other -> flunk("expected the dataclip to be refused, got #{other}")
    end
  end

  @tag story: "HISTORY-03", story_line: "cross:auth.missing_grant"
  test "HISTORY-03 cross:auth.missing_grant a token without the needed grant is refused",
       %{conn: conn, project: project} do
    dataclip = plain_dataclip(project)

    {token_conn, _account} =
      with_service_account(api(conn), ["credentials:write"])

    conn = get(token_conn, "/api/dataclips/#{dataclip.id}")
    assert conn.status == 403

    assert Jason.decode!(conn.resp_body)["code"] in [
             "insufficient_scope",
             "forbidden"
           ]
  end
end
