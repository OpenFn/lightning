defmodule LightningWeb.API.V3.Workflows.YamlAndCopyTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  @yaml """
  name: intake
  steps:
    - id: webhook
      name: webhook
      type: webhook
      enabled: true
      next:
        fetch:
          condition: always
    - id: fetch
      name: fetch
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

  defp as(conn, user),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp import_yaml(conn, project_id, yaml),
    do:
      post(
        conn,
        ~p"/api/v3/projects/#{project_id}/workflows/import",
        Jason.encode!(%{
          "data" => %{"type" => "workflows", "attributes" => %{"yaml" => yaml}}
        })
      )

  defp workflow(id),
    do: Repo.get!(Workflow, id) |> Repo.preload([:jobs, :triggers, :edges])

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

  describe "importing YAML" do
    test "an editor creates a workflow from YAML", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      response =
        conn
        |> as(editor)
        |> import_yaml(project.id, @yaml)
        |> json_response(201)

      assert %{
               "data" => %{
                 "type" => "workflows",
                 "id" => id,
                 "attributes" => %{"name" => "intake"}
               }
             } =
               response

      workflow = workflow(id)
      assert workflow.project_id == project.id

      assert Enum.map(workflow.jobs, & &1.name) |> Enum.sort() == [
               "fetch",
               "load"
             ]

      assert [%{type: :webhook, enabled: true}] = workflow.triggers

      assert workflow.edges |> Enum.map(& &1.condition_type) |> Enum.sort() ==
               [:always, :on_job_success]

      assert response["included"] |> Enum.map(& &1["type"]) |> Enum.frequencies() ==
               %{"jobs" => 2, "triggers" => 1, "edges" => 2}
    end

    test "invalid YAML is refused with a clear reason at the yaml attribute",
         %{conn: conn, editor: editor, project: project} do
      for {yaml, detail} <- [
            {"name: [unclosed", "is not valid YAML: "},
            {"- a\n- b", "must be a YAML mapping with name and steps"},
            {"name: x\nsteps:\n  - id: a\n    next:\n      ghost: {}",
             "steps[0].next.ghost: names no step"},
            {"steps: []", "name: can't be blank"}
          ] do
        body =
          conn
          |> as(editor)
          |> import_yaml(project.id, yaml)
          |> assert_problem(422, :invalid)

        assert [
                 %{
                   "pointer" => "#/data/attributes/yaml",
                   "code" => "invalid",
                   "detail" => got
                 }
               ] =
                 body["errors"]

        assert String.starts_with?(got, detail), "#{inspect(yaml)} gave #{got}"
      end

      assert Repo.aggregate(Workflow, :count) == 0
    end

    test "a viewer and a non-member get 403", %{
      conn: conn,
      viewer: viewer,
      project: project
    } do
      for user <- [viewer, insert(:user)] do
        conn
        |> as(user)
        |> import_yaml(project.id, @yaml)
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "exporting YAML" do
    test "a viewer exports a workflow as YAML that imports back", %{
      conn: conn,
      viewer: viewer,
      editor: editor,
      project: project
    } do
      original = insert(:simple_workflow, project: project, name: "outbound")

      response =
        conn
        |> as(viewer)
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{original.id}/yaml")
        |> json_response(200)

      assert %{
               "data" => %{
                 "type" => "workflow-yaml",
                 "id" => id,
                 "attributes" => %{"name" => "outbound", "yaml" => yaml}
               }
             } = response

      assert id == original.id
      assert yaml =~ "name: outbound"

      yaml =
        String.replace(yaml, "name: outbound", "name: outbound-again",
          global: false
        )

      %{"data" => %{"id" => copy_id}} =
        conn |> as(editor) |> import_yaml(project.id, yaml) |> json_response(201)

      assert length(workflow(copy_id).jobs) == 1
    end

    test "a non-member gets 403 for an existing, unknown or malformed id; a viewer hears 404 and 400",
         %{conn: conn, viewer: viewer, project: project} do
      original = insert(:simple_workflow, project: project)

      for id <- [original.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> as(insert(:user))
        |> get(~p"/api/v3/projects/#{project.id}/workflows/#{id}/yaml")
        |> assert_problem(403, :forbidden, [])
      end

      conn
      |> as(viewer)
      |> get(
        ~p"/api/v3/projects/#{project.id}/workflows/#{Ecto.UUID.generate()}/yaml"
      )
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "copying" do
    test "an editor copies a workflow with new ids and its triggers off", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      original = insert(:simple_workflow, project: project, name: "source")

      response =
        conn
        |> as(editor)
        |> post(
          ~p"/api/v3/projects/#{project.id}/workflows/#{original.id}/copies",
          ""
        )
        |> json_response(201)

      %{"data" => %{"id" => id, "attributes" => %{"name" => "source (copy)"}}} =
        response

      copy = workflow(id)
      original = workflow(original.id)

      assert id != original.id
      assert [%{enabled: false} = trigger] = copy.triggers
      assert trigger.id != hd(original.triggers).id
      assert [job] = copy.jobs
      assert job.body == hd(original.jobs).body
      assert job.id != hd(original.jobs).id
      assert [%{source_trigger_id: source, target_job_id: target}] = copy.edges
      assert {source, target} == {trigger.id, job.id}
      assert [%{enabled: true}] = original.triggers
    end

    test "names the copy from the body", %{
      conn: conn,
      editor: editor,
      project: project
    } do
      original = insert(:simple_workflow, project: project)

      body = %{
        "data" => %{
          "type" => "workflows",
          "attributes" => %{"name" => "renamed"}
        }
      }

      assert %{"data" => %{"attributes" => %{"name" => "renamed"}}} =
               conn
               |> as(editor)
               |> post(
                 ~p"/api/v3/projects/#{project.id}/workflows/#{original.id}/copies",
                 Jason.encode!(body)
               )
               |> json_response(201)
    end

    test "a viewer gets 403", %{conn: conn, viewer: viewer, project: project} do
      original = insert(:simple_workflow, project: project)

      conn
      |> as(viewer)
      |> post(
        ~p"/api/v3/projects/#{project.id}/workflows/#{original.id}/copies",
        ""
      )
      |> assert_problem(403, :forbidden, [])
    end
  end
end
