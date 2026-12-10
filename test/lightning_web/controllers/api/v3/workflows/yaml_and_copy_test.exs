defmodule LightningWeb.API.V3.Workflows.YamlAndCopyTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  # One webhook into a small graph: a JS condition with a label, a disabled
  # edge, and the named conditions.
  @yaml """
  id: intake
  name: intake
  start: webhook
  steps:
    - id: webhook
      name: webhook
      enabled: true
      type: webhook
      next:
        ingest:
          condition: always
    - id: ingest
      name: ingest
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
      next:
        maybe-skip:
          condition: |
            !state.errors && state.data
          label: Skip when no errors
          disabled: true
        report-failure:
          condition: on_job_failure
        load:
          condition: on_job_success
    - id: report-failure
      name: report failure
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
    - id: maybe-skip
      name: maybe skip
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
    - id: load
      name: load
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
  """

  setup do
    editor = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    %{editor: editor, viewer: viewer, project: project}
  end

  defp json_conn(conn, user),
    do:
      conn
      |> assign_bearer(user)
      |> put_req_header("content-type", "application/json")

  defp import_yaml(conn, user, project, yaml) do
    conn
    |> json_conn(user)
    |> post(
      ~p"/api/v3/projects/#{project.id}/workflows/import",
      Jason.encode!(%{data: %{type: "workflow-yaml", attributes: %{yaml: yaml}}})
    )
  end

  defp load(id),
    do: Workflow |> Repo.get!(id) |> Repo.preload([:jobs, :triggers, :edges])

  describe "WORKFLOW-04 importing YAML" do
    test "an editor creates a workflow from YAML", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      conn = import_yaml(conn, editor, project, @yaml)

      %{
        "data" => %{
          "type" => "workflows",
          "id" => id,
          "attributes" => attributes
        }
      } =
        json_response(conn, 201)

      assert attributes["name"] == "intake"

      workflow = load(id)
      assert workflow.project_id == project.id
      assert length(workflow.jobs) == 4
      assert [%{type: :webhook, enabled: true}] = workflow.triggers
      assert length(workflow.edges) == 4

      js_edge = Enum.find(workflow.edges, &(&1.condition_type == :js_expression))
      assert js_edge.condition_label == "Skip when no errors"
      refute js_edge.enabled
    end

    test "invalid YAML is rejected with a clear reason", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      body =
        conn
        |> import_yaml(editor, project, "name: [unclosed")
        |> assert_problem(422, :invalid)

      assert [
               %{
                 "pointer" => "#/data/attributes/yaml",
                 "code" => "invalid",
                 "detail" => detail
               }
             ] =
               body["errors"]

      assert detail =~ "is not valid YAML"
    end

    test "YAML that isn't a workflow says what is missing", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      body =
        build_conn()
        |> import_yaml(editor, project, "name: x\nsteps:\n  - name: no id\n")
        |> assert_problem(422, :invalid)

      assert [%{"detail" => detail}] = body["errors"]
      assert detail =~ "without an `id`"

      body =
        conn
        |> import_yaml(
          editor,
          project,
          "name: x\nsteps:\n  - id: a\n    next:\n      b:\n        condition: always\n"
        )
        |> assert_problem(422, :invalid)

      assert [%{"detail" => detail}] = body["errors"]
      assert detail =~ "names `b`, which is not a step"
    end

    test "a missing yaml attribute is required", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      conn
      |> json_conn(editor)
      |> post(
        ~p"/api/v3/projects/#{project.id}/workflows/import",
        Jason.encode!(%{data: %{type: "workflow-yaml", attributes: %{}}})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/yaml",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "a viewer is refused", %{conn: conn, viewer: viewer, project: project} do
      conn
      |> import_yaml(viewer, project, @yaml)
      |> assert_problem(403, :forbidden)
    end

    test "a non-collaborator is refused", %{conn: conn, project: project} do
      conn
      |> import_yaml(insert(:user), project, @yaml)
      |> assert_problem(403, :forbidden)
    end

    test "a token without projects:write is refused", %{
      conn: conn,
      project: project
    } do
      {conn, _} = with_service_account(conn, ["credentials:write"])

      conn
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/v3/projects/#{project.id}/workflows/import", "{}")
      |> assert_problem(403, :insufficient_scope)
    end

    test "what one exports, another imports", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      workflow = insert(:complex_workflow, project: project)

      %{"data" => %{"attributes" => %{"yaml" => yaml}}} =
        conn
        |> assign_bearer(editor)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/yaml")
        |> json_response(200)

      other = insert(:project, project_users: [%{user: editor, role: :editor}])

      %{"data" => %{"id" => id}} =
        build_conn() |> import_yaml(editor, other, yaml) |> json_response(201)

      imported = load(id)
      workflow = load(workflow.id)
      assert length(imported.jobs) == length(workflow.jobs)
      assert length(imported.edges) == length(workflow.edges)
      assert length(imported.triggers) == length(workflow.triggers)
    end
  end

  describe "WORKFLOW-33 exporting YAML" do
    test "a viewer exports a workflow as YAML", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      workflow = insert(:simple_workflow, project: project)

      body =
        conn
        |> assign_bearer(viewer)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/yaml")
        |> json_response(200)

      {:ok, expected} =
        workflow
        |> Repo.preload([:jobs, :triggers, :edges])
        |> Lightning.Workflows.YamlFormat.V2.serialize_workflow()

      assert body == %{
               "data" => %{
                 "type" => "workflow-yaml",
                 "id" => workflow.id,
                 "attributes" => %{"yaml" => expected}
               }
             }
    end

    test "a workflow in another project is not found", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      workflow = insert(:simple_workflow)

      conn
      |> assign_bearer(viewer)
      |> get(~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/yaml")
      |> assert_problem(404, :not_found)
    end

    test "a non-collaborator is refused", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)

      conn
      |> assign_bearer(insert(:user))
      |> get(~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/yaml")
      |> assert_problem(403, :forbidden)
    end
  end

  describe "WORKFLOW-37 copying" do
    defp copy(conn, user, project, workflow, body \\ nil) do
      conn = json_conn(conn, user)
      path = ~p"/api/v3/projects/#{project.id}/workflows/#{workflow.id}/copy"
      if body, do: post(conn, path, Jason.encode!(body)), else: post(conn, path)
    end

    test "an editor copies a workflow, with its triggers off", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      workflow = insert(:complex_workflow, project: project)

      %{"data" => %{"id" => id, "attributes" => %{"name" => name}}} =
        conn |> copy(editor, project, workflow) |> json_response(201)

      assert name == workflow.name <> " (copy)"
      copy = load(id)
      workflow = load(workflow.id)

      assert copy.project_id == project.id

      assert Enum.map(copy.jobs, & &1.name) |> Enum.sort() ==
               Enum.map(workflow.jobs, & &1.name) |> Enum.sort()

      assert length(copy.edges) == length(workflow.edges)
      assert Enum.all?(copy.triggers, &(not &1.enabled))

      assert MapSet.disjoint?(
               MapSet.new(copy.jobs, & &1.id),
               MapSet.new(workflow.jobs, & &1.id)
             )

      assert MapSet.disjoint?(
               MapSet.new(copy.triggers, & &1.id),
               MapSet.new(workflow.triggers, & &1.id)
             )
    end

    test "the copy takes the name given", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      workflow = insert(:simple_workflow, project: project)

      assert %{"data" => %{"attributes" => %{"name" => "my copy"}}} =
               conn
               |> copy(editor, project, workflow, %{
                 data: %{type: "workflows", attributes: %{name: "my copy"}}
               })
               |> json_response(201)
    end

    test "a viewer is refused", %{conn: conn, viewer: viewer, project: project} do
      workflow = insert(:simple_workflow, project: project)
      conn |> copy(viewer, project, workflow) |> assert_problem(403, :forbidden)
    end

    test "a missing workflow is not found to an editor", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      conn
      |> copy(editor, project, %{id: Ecto.UUID.generate()})
      |> assert_problem(404, :not_found)
    end
  end
end
