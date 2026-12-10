defmodule LightningWeb.API.V3.Workflows.YamlAndCopiesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Ecto.Query

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  # The canonical workflow, less its cron trigger, since a workflow saved
  # through the API has one trigger edge enabled. The test catalogue knows
  # language-common, not language-http.
  @canonical "test/fixtures/portability/v2/canonical_workflow.yaml"
             |> File.read!()
             |> String.replace(~r/  - id: cron\n.*(?=  - id: webhook)/s, "")
             |> String.replace("start: cron", "start: webhook")
             |> String.replace("language-http", "language-common")

  setup %{conn: conn} do
    editor = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user_id: editor.id, role: :editor},
          %{user_id: viewer.id, role: :viewer}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     editor: editor,
     viewer: viewer,
     project: project}
  end

  defp post_doc(conn, path, type, attributes) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      path,
      Jason.encode!(%{"data" => %{"type" => type, "attributes" => attributes}})
    )
  end

  defp import_yaml(conn, project_id, attributes),
    do:
      post_doc(
        conn,
        ~p"/api/v3/projects/#{project_id}/workflows/yaml",
        "workflow-yaml",
        attributes
      )

  defp copy(conn, project_id, id, attributes),
    do:
      post_doc(
        conn,
        ~p"/api/v3/projects/#{project_id}/workflows/#{id}/copies",
        "workflows",
        attributes
      )

  defp graph(workflow_id) do
    workflow =
      Workflow
      |> Repo.get!(workflow_id)
      |> Repo.preload([
        :jobs,
        :triggers,
        edges: [:source_job, :source_trigger, :target_job]
      ])

    %{
      jobs:
        workflow.jobs |> Enum.map(&{&1.name, &1.adaptor, &1.body}) |> Enum.sort(),
      triggers:
        workflow.triggers
        |> Enum.map(&{&1.type, &1.cron_expression})
        |> Enum.sort(),
      edges:
        workflow.edges
        |> Enum.map(fn edge ->
          source =
            (edge.source_job && edge.source_job.name) || edge.source_trigger.type

          {source, edge.target_job.name, edge.condition_type, edge.enabled}
        end)
        |> Enum.sort()
    }
  end

  describe "exporting as YAML" do
    test "a viewer reads the workflow in the v2 portability format", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      workflow = insert(:simple_workflow, project: project, name: "intake")

      conn =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/yaml")

      assert %{
               "data" => %{
                 "type" => "workflow-yaml",
                 "id" => id,
                 "attributes" => %{"yaml" => yaml},
                 "relationships" => %{
                   "workflow" => %{
                     "data" => %{"type" => "workflows", "id" => id}
                   }
                 }
               }
             } = json_response(conn, 200)

      assert id == workflow.id

      {:ok, expected} =
        workflow
        |> Repo.preload([:jobs, :triggers, :edges])
        |> Lightning.Workflows.YamlFormat.V2.serialize_workflow()

      assert yaml == expected
    end
  end

  describe "creating from YAML" do
    test "an editor creates the workflow the YAML describes, without its credentials",
         %{conn: conn, editor: editor, project: project} do
      conn =
        conn
        |> with_pat(editor)
        |> import_yaml(project.id, %{"yaml" => @canonical})

      assert %{
               "data" => %{
                 "type" => "workflows",
                 "id" => id,
                 "attributes" => attributes
               }
             } =
               response = json_response(conn, 201)

      assert attributes["name"] == "canonical workflow"

      assert get_resp_header(conn, "location") == [
               "/api/projects/#{project.id}/workflows/#{id}"
             ]

      assert length(response["included"]) == 1 + 5 + 6

      graph = graph(id)
      assert length(graph.jobs) == 5
      assert graph.triggers == [{:webhook, nil}]

      assert {"ingest", "maybe skip", :js_expression, false} in graph.edges
      assert {"ingest", "report failure", :on_job_failure, true} in graph.edges

      assert Repo.all(
               from j in Lightning.Workflows.Job,
                 where:
                   j.workflow_id == ^id and not is_nil(j.project_credential_id)
             ) == []
    end

    test "a name beside the YAML names the workflow", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      conn =
        conn
        |> with_pat(editor)
        |> import_yaml(project.id, %{"yaml" => @canonical, "name" => "renamed"})

      assert %{"data" => %{"attributes" => %{"name" => "renamed"}}} =
               json_response(conn, 201)
    end

    test "YAML that can't be read, or isn't a workflow, is refused with a clear reason",
         %{conn: conn, editor: editor, project: project} do
      for {yaml, detail} <- [
            {"name: [unclosed", "is not valid YAML"},
            {"- just\n- a list\n", "is not a workflow: expected a mapping"},
            {"name: x\n", "has no `steps` list"},
            {"name: x\nsteps:\n  - id: a\n    next:\n      b:\n        condition: always\n",
             "has a step `a` whose `next` names `b`, which is not a job step"}
          ] do
        conn =
          conn |> with_pat(editor) |> import_yaml(project.id, %{"yaml" => yaml})

        assert %{
                 "errors" => [
                   %{
                     "pointer" => "#/data/attributes/yaml",
                     "code" => "invalid",
                     "detail" => got
                   }
                 ]
               } =
                 json_response(conn, 422)

        assert String.starts_with?(got, detail)
      end

      assert Repo.aggregate(Workflow, :count) == 0
    end

    test "a body without yaml is 422", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      conn = conn |> with_pat(editor) |> import_yaml(project.id, %{})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/yaml",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "what was exported comes back as the same workflow", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      original = insert(:complex_workflow, project: project, name: "original")

      %{"data" => %{"attributes" => %{"yaml" => yaml}}} =
        conn
        |> with_pat(editor)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{original.id}/yaml")
        |> json_response(200)

      %{"data" => %{"id" => id}} =
        conn
        |> with_pat(editor)
        |> import_yaml(project.id, %{"yaml" => yaml, "name" => "imported"})
        |> json_response(201)

      original_graph = graph(original.id)
      imported_graph = graph(id)

      assert imported_graph.jobs == original_graph.jobs
      assert imported_graph.edges == original_graph.edges
      assert imported_graph.triggers == original_graph.triggers
    end
  end

  describe "copying" do
    test "an editor copies a workflow under a new name, its triggers off", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      original = insert(:simple_workflow, project: project, name: "intake")

      conn = conn |> with_pat(editor) |> copy(project.id, original.id, %{})

      assert %{
               "data" => %{
                 "id" => id,
                 "attributes" => %{"name" => "intake copy"}
               }
             } =
               json_response(conn, 201)

      refute id == original.id

      copied = graph(id)
      source = graph(original.id)
      assert copied.jobs == source.jobs
      assert copied.edges == source.edges

      triggers = Repo.preload(Repo.get!(Workflow, id), :triggers).triggers
      assert Enum.all?(triggers, &(not &1.enabled))
    end

    test "a name already taken in the project is 422", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      original = insert(:simple_workflow, project: project, name: "intake")

      conn =
        conn
        |> with_pat(editor)
        |> copy(project.id, original.id, %{"name" => "intake"})

      assert %{
               "errors" => [
                 %{"pointer" => "#/data/attributes/name", "code" => "taken"}
               ]
             } =
               json_response(conn, 422)
    end
  end

  describe "who may reach it" do
    test "a viewer may not import or copy; a non-member may do nothing",
         %{conn: conn, viewer: viewer, project: project} do
      workflow = insert(:simple_workflow, project: project)
      outsider = insert(:user)

      for caller <- [viewer, outsider],
          id <- [workflow.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> copy(project.id, id, %{})
        |> assert_problem(403, :forbidden, [])
      end

      conn
      |> with_pat(viewer)
      |> import_yaml(project.id, %{"yaml" => @canonical})
      |> assert_problem(403, :forbidden, [])

      for id <- [workflow.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(outsider)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{id}/yaml")
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a member gets 404 for an unknown workflow and 400 for a malformed id",
         %{conn: conn, viewer: viewer, project: project} do
      conn
      |> with_pat(viewer)
      |> get(
        ~p"/api/v3/projects/#{project.id}/workflows/#{Ecto.UUID.generate()}/yaml"
      )
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(viewer)
      |> get(~p"/api/v3/projects/#{project.id}/workflows/not-a-uuid/yaml")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])
    end
  end
end
