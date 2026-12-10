defmodule LightningWeb.API.V3.Workflows.YamlTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp project_with(role) do
    user = insert(:user)
    project = insert(:project, project_users: [%{user: user, role: role}])
    {user, project}
  end

  defp import_yaml(conn, user, project, yaml) do
    conn
    |> with_pat(user)
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{project}/workflows/import",
      Jason.encode!(%{
        "data" => %{"type" => "workflows", "attributes" => %{"yaml" => yaml}}
      })
    )
  end

  describe "exporting" do
    test "a viewer exports a workflow as YAML", %{conn: conn} do
      {viewer, project} = project_with(:viewer)

      workflow =
        insert(:simple_workflow, name: "intake", project: project)
        |> Repo.preload([:jobs, :triggers, :edges])

      {:ok, yaml} =
        Lightning.Workflows.YamlFormat.V2.serialize_workflow(workflow)

      conn =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/v3/projects/#{project}/workflows/#{workflow}/yaml")

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "workflows",
                 "id" => workflow.id,
                 "attributes" => %{"name" => "intake", "yaml" => yaml}
               }
             }
    end

    test "a non-member gets 403 for an existing, unknown or malformed id; a member 404 or 400",
         %{conn: conn} do
      {viewer, project} = project_with(:viewer)
      workflow = insert(:simple_workflow, project: project)
      stranger = insert(:user)

      for id <- [workflow.id, Ecto.UUID.generate(), "nope"] do
        conn =
          conn
          |> with_pat(stranger)
          |> get(~p"/api/v3/projects/#{project}/workflows/#{id}/yaml")

        assert_problem(conn, 403, :forbidden, [])
      end

      conn =
        conn
        |> with_pat(viewer)
        |> get(
          ~p"/api/v3/projects/#{project}/workflows/#{Ecto.UUID.generate()}/yaml"
        )

      assert_problem(conn, 404, :not_found, [])
    end
  end

  describe "importing" do
    test "an editor creates a workflow from exported YAML", %{conn: conn} do
      {editor, project} = project_with(:editor)

      source =
        insert(:simple_workflow, name: "intake", project: insert(:project))
        |> Repo.preload([:jobs, :triggers, :edges])

      {:ok, yaml} = Lightning.Workflows.YamlFormat.V2.serialize_workflow(source)
      yaml = String.replace(yaml, "name: intake", "name: imported")

      conn = import_yaml(conn, editor, project, yaml)

      assert %{
               "data" => %{
                 "type" => "workflows",
                 "id" => id,
                 "attributes" => %{"name" => "imported"}
               },
               "included" => included
             } = json_response(conn, 201)

      workflow =
        Repo.get!(Workflow, id) |> Repo.preload([:jobs, :triggers, :edges])

      assert workflow.project_id == project.id
      assert [%{body: body}] = workflow.jobs
      # A YAML block scalar ends its text with a newline.
      assert body == hd(source.jobs).body <> "\n"
      assert [%{type: :webhook}] = workflow.triggers
      assert [%{condition_type: :always}] = workflow.edges
      assert length(included) == 3
    end

    test "invalid YAML is rejected with a reason", %{conn: conn} do
      {editor, project} = project_with(:editor)

      for {yaml, detail} <- [
            {"name: [unclosed", ~r/^is not valid YAML/},
            {"- just\n- a list", ~r/^is not a workflow/},
            {"name: x", ~r/^has no steps/},
            {"name: x\nsteps:\n  - name: no id", ~r/^step 0 has no `id`/}
          ] do
        conn = import_yaml(conn, editor, project, yaml)

        assert %{
                 "code" => "invalid",
                 "errors" => [
                   %{
                     "code" => "invalid",
                     "pointer" => "#/data/attributes/yaml",
                     "detail" => message
                   }
                 ]
               } = json_response(conn, 422)

        assert message =~ detail
      end

      assert Repo.aggregate(Workflow, :count) == 0
    end

    test "a viewer is refused", %{conn: conn} do
      {viewer, project} = project_with(:viewer)
      conn = import_yaml(conn, viewer, project, "name: x\nsteps: []")
      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "copying" do
    test "an editor copies a workflow, its triggers off", %{conn: conn} do
      {editor, project} = project_with(:editor)

      original =
        insert(:simple_workflow, name: "intake", project: project)
        |> Repo.preload([:jobs, :triggers, :edges])

      conn =
        conn
        |> with_pat(editor)
        |> post(~p"/api/v3/projects/#{project}/workflows/#{original}/copy")

      assert %{"data" => %{"id" => id, "attributes" => %{"name" => name}}} =
               json_response(conn, 201)

      assert name == "intake (copy)"

      copy = Repo.get!(Workflow, id) |> Repo.preload([:jobs, :triggers, :edges])

      assert copy.id != original.id
      assert [%{enabled: false} = trigger] = copy.triggers
      refute trigger.id == hd(original.triggers).id
      assert [%{body: body}] = copy.jobs
      assert body == hd(original.jobs).body
      assert [%{source_trigger_id: source}] = copy.edges
      assert source == trigger.id
    end

    test "takes a name", %{conn: conn} do
      {editor, project} = project_with(:editor)
      original = insert(:simple_workflow, project: project)

      conn =
        conn
        |> with_pat(editor)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/v3/projects/#{project}/workflows/#{original}/copy",
          Jason.encode!(%{
            "data" => %{"type" => "workflows", "attributes" => %{"name" => "b"}}
          })
        )

      assert %{"data" => %{"attributes" => %{"name" => "b"}}} =
               json_response(conn, 201)
    end

    test "a viewer is refused for an existing or unknown workflow", %{conn: conn} do
      {viewer, project} = project_with(:viewer)
      original = insert(:simple_workflow, project: project)

      for id <- [original.id, Ecto.UUID.generate()] do
        conn =
          conn
          |> with_pat(viewer)
          |> post(~p"/api/v3/projects/#{project}/workflows/#{id}/copy")

        assert_problem(conn, 403, :forbidden, [])
      end
    end
  end
end
