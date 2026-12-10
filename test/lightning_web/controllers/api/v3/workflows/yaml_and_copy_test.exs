defmodule LightningWeb.API.V3.Workflows.YamlAndCopyTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers

  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp post_doc(conn, path, attributes) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      path,
      Jason.encode!(%{
        "data" => %{"type" => "workflows", "attributes" => attributes}
      })
    )
  end

  defp project_with(role) do
    user = insert(:user)
    {user, insert(:project, project_users: [%{user: user, role: role}])}
  end

  @yaml """
  name: imported
  steps:
    - id: webhook
      type: webhook
      enabled: true
      next:
        extract:
          condition: always
    - id: extract
      name: extract
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
      next:
        load:
          condition: on_job_success
    - id: load
      name: load
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
  """

  describe "exporting a workflow as YAML" do
    test "a viewer reads it, and importing that YAML gives the same graph",
         %{conn: conn} do
      {viewer, project} = project_with(:viewer)
      workflow = insert(:simple_workflow, project: project, name: "exported")

      conn =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/yaml")

      workflow = Repo.preload(workflow, [:jobs, :triggers, :edges])
      {:ok, yaml} = Workflows.YamlFormat.V2.serialize_workflow(workflow)

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "workflow-yaml",
                 "id" => workflow.id,
                 "attributes" => %{"yaml" => yaml},
                 "relationships" => %{
                   "workflow" => %{
                     "data" => %{"type" => "workflows", "id" => workflow.id}
                   }
                 }
               }
             }
    end

    test "a stranger gets 403 for a real, unknown or malformed workflow; a viewer 404 and 400",
         %{conn: conn} do
      {viewer, project} = project_with(:viewer)
      workflow = insert(:simple_workflow, project: project)
      unknown = Ecto.UUID.generate()
      stranger = insert(:user)

      for id <- [workflow.id, unknown, "nope"] do
        conn =
          conn
          |> with_pat(stranger)
          |> get(~p"/api/v3/projects/#{project.id}/workflows/#{id}/yaml")

        assert_problem(conn, 403, :forbidden, [])
      end

      viewer_conn = with_pat(conn, viewer)

      conn =
        get(
          viewer_conn,
          ~p"/api/v3/projects/#{project.id}/workflows/#{unknown}/yaml"
        )

      assert_problem(conn, 404, :not_found, [])

      conn =
        get(viewer_conn, ~p"/api/v3/projects/#{project.id}/workflows/nope/yaml")

      assert_problem(conn, 400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end
  end

  describe "importing a workflow from YAML" do
    test "an editor creates the workflow with its steps and edges", %{conn: conn} do
      {editor, project} = project_with(:editor)

      conn =
        conn
        |> with_pat(editor)
        |> post_doc(~p"/api/v3/projects/#{project.id}/workflows/import", %{
          "yaml" => @yaml
        })

      body = json_response(conn, 201)
      id = body["data"]["id"]

      workflow =
        Repo.get!(Workflow, id) |> Repo.preload([:jobs, :triggers, :edges])

      assert workflow.name == "imported"
      assert workflow.project_id == project.id
      assert Enum.sort(Enum.map(workflow.jobs, & &1.name)) == ["extract", "load"]
      assert [%{type: :webhook, enabled: true}] = workflow.triggers

      assert Enum.sort(Enum.map(workflow.edges, & &1.condition_type)) ==
               [:always, :on_job_success]

      assert get_resp_header(conn, "location") == [
               "/api/projects/#{project.id}/workflows/#{id}"
             ]

      assert body["data"]["attributes"]["name"] == "imported"
    end

    test "YAML that can't be read is refused with the reason", %{conn: conn} do
      {editor, project} = project_with(:editor)
      path = ~p"/api/v3/projects/#{project.id}/workflows/import"

      for {yaml, detail} <- [
            {"name: [unclosed", "is not valid YAML"},
            {"- just\n- a list\n", "is not a YAML mapping"},
            {"name: no steps\n", "has no steps list"}
          ] do
        conn = conn |> with_pat(editor) |> post_doc(path, %{"yaml" => yaml})

        [entry] = assert_problem(conn, 422, :invalid)["errors"]
        assert entry["pointer"] == "#/data/attributes/yaml"
        assert entry["code"] == "invalid"
        assert String.starts_with?(entry["detail"], detail)
      end

      conn = conn |> with_pat(editor) |> post_doc(path, %{})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/yaml",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert Repo.aggregate(Workflow, :count) == 0
    end

    test "a viewer may not import", %{conn: conn} do
      {viewer, project} = project_with(:viewer)

      conn =
        conn
        |> with_pat(viewer)
        |> post_doc(~p"/api/v3/projects/#{project.id}/workflows/import", %{
          "yaml" => @yaml
        })

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "copying a workflow" do
    test "an editor copies it into the same project, triggers off, under a new name",
         %{conn: conn} do
      {editor, project} = project_with(:editor)
      workflow = insert(:simple_workflow, project: project, name: "original")

      conn =
        conn
        |> with_pat(editor)
        |> post_doc(
          ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/copy",
          %{}
        )

      body = json_response(conn, 201)

      copy =
        Repo.get!(Workflow, body["data"]["id"])
        |> Repo.preload([:jobs, :triggers, :edges])

      original = Repo.preload(workflow, [:jobs, :triggers, :edges])

      assert copy.name == "original (copy)"
      assert copy.id != original.id
      assert Enum.map(copy.jobs, & &1.body) == Enum.map(original.jobs, & &1.body)
      assert Enum.all?(copy.triggers, &(not &1.enabled))
      assert length(copy.edges) == length(original.edges)

      refute Enum.any?(
               copy.jobs,
               &(&1.id in Enum.map(original.jobs, fn j -> j.id end))
             )
    end

    test "a name in the body names the copy, and a taken one is refused",
         %{conn: conn} do
      {editor, project} = project_with(:editor)
      workflow = insert(:simple_workflow, project: project, name: "original")
      path = ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/copy"

      conn1 = conn |> with_pat(editor) |> post_doc(path, %{"name" => "second"})
      assert json_response(conn1, 201)["data"]["attributes"]["name"] == "second"

      conn2 = conn |> with_pat(editor) |> post_doc(path, %{"name" => "original"})
      body = assert_problem(conn2, 422, :invalid)
      assert [%{"code" => "taken"}] = body["errors"]
    end

    test "a viewer may not copy", %{conn: conn} do
      {viewer, project} = project_with(:viewer)
      workflow = insert(:simple_workflow, project: project)

      conn =
        conn
        |> with_pat(viewer)
        |> post_doc(
          ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/copy",
          %{}
        )

      assert_problem(conn, 403, :forbidden, [])
    end
  end
end
