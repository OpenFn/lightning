defmodule LightningWeb.API.Workflows.YamlTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.AdaptorTestHelpers

  alias Lightning.Workflows

  @yaml """
  name: imported
  steps:
    - id: webhook
      name: webhook
      enabled: true
      type: webhook
      webhook_reply: after_completion
      next:
        extract:
          condition: always
    - id: extract
      name: Extract
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
      next:
        load:
          condition: |
            !state.errors
          label: No errors
        fail:
          condition: on_job_failure
          disabled: true
    - id: load
      name: Load
      adaptor: '@openfn/language-http@latest'
      expression: fn(s => s)
    - id: fail
      name: Report
      adaptor: '@openfn/language-common@latest'
      expression: fn(s => s)
  """

  setup :isolated_adaptors

  setup %{conn: conn} do
    ensure_adaptor("@openfn/language-common@latest")
    ensure_adaptor("@openfn/language-http@latest")

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    [editor, viewer] = insert_list(2, :user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    %{
      project: project,
      editor: assign_bearer(conn, editor),
      viewer: assign_bearer(conn, viewer)
    }
  end

  describe "creating from YAML" do
    test "an editor creates a workflow from YAML, with new ids and every path condition",
         %{editor: conn, project: project} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: @yaml})
        )

      assert %{"workflow" => workflow} = json_response(conn, 201)
      assert workflow["name"] == "imported"

      jobs = Map.new(workflow["jobs"], &{&1["name"], &1})
      assert Map.keys(jobs) |> Enum.sort() == ["Extract", "Load", "Report"]
      assert jobs["Load"]["adaptor"] == "@openfn/language-http@latest"
      assert jobs["Extract"]["body"] == "fn(state => state)\n"

      assert [trigger] = workflow["triggers"]
      assert {:ok, _} = Ecto.UUID.cast(trigger["id"])

      assert %{"type" => "webhook", "enabled" => true} = trigger
      assert trigger["webhook_reply"] == "after_completion"

      edges =
        Map.new(workflow["edges"], fn edge ->
          {edge["target_job_id"], Map.drop(edge, ["id", "target_job_id"])}
        end)

      assert edges[jobs["Extract"]["id"]]["source_trigger_id"] == trigger["id"]
      assert edges[jobs["Extract"]["id"]]["condition_type"] == "always"

      assert %{
               "source_job_id" => source,
               "condition_type" => "js_expression",
               "condition_expression" => "!state.errors\n",
               "condition_label" => "No errors",
               "enabled" => true
             } = edges[jobs["Load"]["id"]]

      assert source == jobs["Extract"]["id"]

      assert %{"condition_type" => "on_job_failure", "enabled" => false} =
               edges[jobs["Report"]["id"]]
    end

    test "a name in the body wins over the YAML's",
         %{editor: conn, project: project} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: @yaml, name: "renamed"})
        )

      assert %{"workflow" => %{"name" => "renamed"}} = json_response(conn, 201)
    end

    test "invalid YAML, or YAML that isn't a workflow, is refused with the reason",
         %{editor: conn, project: project} do
      for {yaml, entry} <- [
            {"name: [unclosed",
             %{
               "pointer" => "#/yaml",
               "code" => "format",
               "detail" => "is not valid YAML (line 1, column 16)"
             }},
            {"- just\n- a list\n",
             %{
               "pointer" => "#/yaml",
               "code" => "invalid",
               "detail" => "is not a workflow: expected a mapping"
             }},
            {"name: x\nsteps: nope\n",
             %{
               "pointer" => "#/yaml",
               "code" => "invalid",
               "detail" => "is not a workflow: steps must be a list"
             }}
          ] do
        conn
        |> post(
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: yaml})
        )
        |> assert_problem(422, :invalid, [entry])
      end

      assert Workflows.list_project_workflows(project.id) == []
    end

    test "yaml can't be sent with jobs, triggers or edges",
         %{editor: conn, project: project} do
      conn
      |> post(
        ~p"/api/projects/#{project.id}/workflows",
        Jason.encode!(%{yaml: @yaml, jobs: []})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/jobs",
          "code" => "exclusive",
          "detail" => "can't be sent with yaml"
        }
      ])
    end

    test "a viewer may not create from YAML",
         %{viewer: conn, project: project} do
      conn
      |> post(
        ~p"/api/projects/#{project.id}/workflows",
        Jason.encode!(%{yaml: @yaml})
      )
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "exporting as YAML" do
    test "a viewer exports a workflow, and the YAML creates the same graph",
         %{viewer: viewer, editor: editor, project: project} do
      workflow = insert(:complex_workflow, name: "complex", project: project)

      conn =
        get(
          viewer,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/yaml"
        )

      assert %{"yaml" => yaml} = json_response(conn, 200)
      assert yaml =~ "name: complex"

      conn =
        post(
          editor,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: yaml, name: "round trip"})
        )

      assert %{"workflow" => copy} = json_response(conn, 201)

      workflow = Repo.preload(workflow, [:jobs, :edges, :triggers])
      assert length(copy["jobs"]) == length(workflow.jobs)
      assert length(copy["edges"]) == length(workflow.edges)
      assert length(copy["triggers"]) == length(workflow.triggers)
    end

    test "who may reach it: a stranger's project is 403; a missing workflow is 404",
         %{viewer: viewer, project: project} do
      other = insert(:simple_workflow)

      viewer
      |> get(~p"/api/projects/#{other.project_id}/workflows/#{other.id}/yaml")
      |> assert_problem(403, :forbidden, [])

      viewer
      |> get(
        ~p"/api/projects/#{project.id}/workflows/#{Ecto.UUID.generate()}/yaml"
      )
      |> assert_problem(404, :not_found, [])
    end
  end
end
