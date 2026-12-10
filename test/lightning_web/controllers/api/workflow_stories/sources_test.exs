defmodule LightningWeb.API.WorkflowStories.SourcesTest do
  @moduledoc """
  WORKFLOW-03, -04, -33, -35, -37: creating a workflow from a template or
  YAML, exporting it, copying it and deleting it.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.WorkflowStoriesHelpers

  alias Lightning.Repo
  alias Lightning.Workflows.Trigger
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.YamlFormat

  @yaml """
  id: imported
  name: imported workflow
  start: webhook
  steps:
    - id: webhook
      name: webhook
      enabled: true
      type: webhook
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
          condition: |
            !state.errors
          label: when clean
    - id: load
      name: load
      adaptor: '@openfn/language-common@latest'
      expression: |
        fn(state => state)
  """

  setup do
    project = insert(:project)
    %{project: project, editor: member(project, :editor)}
  end

  defp create(conn, user, project, body),
    do:
      conn
      |> as(user)
      |> post(~p"/api/projects/#{project.id}/workflows", Jason.encode!(body))

  describe "creating from YAML" do
    test "builds the workflow the YAML describes", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      assert %{"workflow" => workflow} =
               conn
               |> create(editor, project, %{code: @yaml})
               |> json_response(201)

      assert workflow["name"] == "imported workflow"

      assert workflow["jobs"] |> Enum.map(& &1["name"]) |> Enum.sort() == [
               "extract",
               "load"
             ]

      assert [%{"type" => "webhook", "enabled" => true}] = workflow["triggers"]

      js_edge =
        Enum.find(workflow["edges"], &(&1["condition_type"] == "js_expression"))

      assert js_edge["condition_expression"] == "!state.errors"
      assert js_edge["condition_label"] == "when clean"
    end

    test "a name in the body wins over the YAML's", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      assert %{"workflow" => %{"name" => "renamed"}} =
               conn
               |> create(editor, project, %{code: @yaml, name: "renamed"})
               |> json_response(201)
    end

    test "invalid YAML is refused with the reason", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      conn = create(conn, editor, project, %{code: "name: [unclosed\nsteps: x"})

      assert %{
               "code" => "invalid",
               "errors" => [
                 %{
                   "pointer" => "#/code",
                   "code" => "invalid",
                   "detail" => detail
                 }
               ]
             } = json_response(conn, 422)

      assert detail =~ "is not valid YAML"
    end

    test "YAML that isn't a workflow is refused", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      for {code, entry} <- [
            {"- just\n- a list", %{"pointer" => "#/code", "code" => "type"}},
            {"steps: []", %{"pointer" => "#/code/name", "code" => "required"}},
            {"name: x", %{"pointer" => "#/code/steps", "code" => "required"}}
          ] do
        assert %{"errors" => [got]} =
                 conn
                 |> create(editor, project, %{code: code})
                 |> json_response(422)

        assert Map.take(got, ["pointer", "code"]) == entry
      end
    end

    test "code with jobs is refused as two sources", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      conn = create(conn, editor, project, %{code: @yaml, jobs: []})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/code",
          "code" => "exclusive",
          "detail" =>
            "can't be sent with another of template_id, code, or jobs, triggers and edges"
        }
      ])
    end
  end

  describe "creating from a template" do
    test "starts from the template's workflow", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      template = insert(:workflow_template, code: @yaml, name: "a template")

      assert %{"workflow" => %{"name" => "from template", "jobs" => [_, _]}} =
               conn
               |> create(editor, project, %{
                 template_id: template.id,
                 name: "from template"
               })
               |> json_response(201)
    end

    test "an unknown template is refused", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      for id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        conn = create(conn, editor, project, %{template_id: id, name: "x"})

        assert_problem(conn, 422, :invalid, [
          %{
            "pointer" => "#/template_id",
            "code" => "not_found",
            "detail" => "names nothing you can see"
          }
        ])
      end
    end
  end

  describe "exporting as YAML" do
    test "a viewer exports YAML that imports back", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      workflow = workflow_in(project, name: "to export")

      conn =
        conn
        |> as(member(project, :viewer))
        |> get(~p"/api/projects/#{project.id}/workflows/#{workflow.id}/yaml")

      assert response_content_type(conn, :yaml) =~ "text/yaml"
      yaml = response(conn, 200)
      assert {:ok, ^yaml} = YamlFormat.V2.serialize_workflow(workflow)

      assert %{"workflow" => %{"name" => "again", "jobs" => [_]}} =
               build_conn()
               |> create(editor, project, %{code: yaml, name: "again"})
               |> json_response(201)
    end

    test "a stranger is refused", %{conn: conn, project: project} do
      workflow = workflow_in(project)

      conn =
        conn
        |> as(insert(:user))
        |> get(~p"/api/projects/#{project.id}/workflows/#{workflow.id}/yaml")

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "copying" do
    test "an editor copies a workflow with new ids and disabled triggers", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      workflow = workflow_in(project, name: "original")

      copy = fn ->
        conn
        |> as(editor)
        |> post(
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
          "{}"
        )
        |> json_response(201)
      end

      assert %{"workflow" => first} = copy.()
      assert first["name"] == "original (copy)"
      assert first["id"] != workflow.id
      assert [%{"enabled" => false, "id" => trigger_id}] = first["triggers"]
      refute trigger_id == hd(workflow.triggers).id
      assert [%{"id" => job_id, "body" => body}] = first["jobs"]
      refute job_id == hd(workflow.jobs).id
      assert body == hd(workflow.jobs).body

      assert %{"workflow" => %{"name" => "original (copy 2)"}} = copy.()
    end

    test "takes a name", %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)

      assert %{"workflow" => %{"name" => "my copy"}} =
               conn
               |> as(editor)
               |> post(
                 ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
                 Jason.encode!(%{name: "my copy"})
               )
               |> json_response(201)
    end

    test "a viewer is refused", %{conn: conn, project: project} do
      workflow = workflow_in(project)

      conn =
        conn
        |> as(member(project, :viewer))
        |> post(
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
          "{}"
        )

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "deleting" do
    test "marks it deleted, disables its triggers and keeps its history", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      workflow = workflow_in(project)

      work_order =
        insert(:workorder, workflow: workflow, trigger: hd(workflow.triggers))

      conn =
        conn
        |> as(editor)
        |> delete(~p"/api/projects/#{project.id}/workflows/#{workflow.id}")

      assert response(conn, 204) == ""

      assert %Workflow{deleted_at: %DateTime{}} = Repo.get(Workflow, workflow.id)

      assert %Trigger{enabled: false} =
               Repo.get(Trigger, hd(workflow.triggers).id)

      assert Repo.get(Lightning.WorkOrder, work_order.id)

      assert_problem(
        build_conn()
        |> as(editor)
        |> get(~p"/api/projects/#{project.id}/workflows/#{workflow.id}"),
        404,
        :not_found,
        []
      )

      assert %{"code" => "trigger_disabled"} =
               build_conn()
               |> put_req_header("content-type", "application/json")
               |> post("/i/#{hd(workflow.triggers).id}", "{}")
               |> json_response(403)
    end

    test "who may delete", %{conn: conn, project: project} do
      workflow = workflow_in(project)
      viewer = member(project, :viewer)
      stranger = insert(:user)

      for user <- [viewer, stranger],
          id <- [workflow.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> as(user)
        |> delete(~p"/api/projects/#{project.id}/workflows/#{id}")
        |> assert_problem(403, :forbidden, [])
      end

      editor = member(project, :editor)

      conn
      |> as(editor)
      |> delete(
        ~p"/api/projects/#{project.id}/workflows/#{Ecto.UUID.generate()}"
      )
      |> assert_problem(404, :not_found, [])
    end
  end
end
