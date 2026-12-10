defmodule LightningWeb.API.Workflows.YamlAndTemplatesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Repo

  @yaml """
  name: imported
  steps:
    - id: webhook
      name: webhook
      type: webhook
      enabled: true
      next:
        extract:
          condition: always
    - id: extract
      name: extract
      expression: |
        fn(state => state)
      next:
        load:
          condition: |
            state.data
          label: has data
          disabled: true
    - id: load
      name: load
      expression: |
        fn(state => state)
  """

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  describe "creating from YAML" do
    test "builds the workflow the YAML describes", %{
      conn: conn,
      project: project
    } do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: @yaml})
        )

      assert %{"workflow" => workflow} = json_response(conn, 201)
      assert workflow["name"] == "imported"
      jobs = Map.new(workflow["jobs"], &{&1["name"], &1})
      assert Map.keys(jobs) |> Enum.sort() == ["extract", "load"]

      assert [%{"type" => "webhook", "enabled" => true} = trigger] =
               workflow["triggers"]

      edges =
        Map.new(workflow["edges"], &{&1["target_job_id"], &1})

      assert edges[jobs["extract"]["id"]]["source_trigger_id"] == trigger["id"]

      assert %{
               "condition_type" => "js_expression",
               "condition_expression" => "state.data",
               "condition_label" => "has data",
               "enabled" => false
             } = edges[jobs["load"]["id"]]
    end

    test "invalid YAML is refused with the reason", %{
      conn: conn,
      project: project
    } do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: "name: [unclosed"})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/yaml",
          "code" => "format",
          "detail" => "is not valid YAML (line 1, column 16)"
        }
      ])
    end

    test "YAML without steps is refused", %{conn: conn, project: project} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: "name: nothing"})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/yaml",
          "code" => "required",
          "detail" => "steps must be a non-empty list of steps"
        }
      ])
    end

    test "can't be sent with jobs", %{conn: conn, project: project} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: @yaml, jobs: []})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/yaml",
          "code" => "exclusive",
          "detail" =>
            "can't be sent with jobs, triggers, edges, yaml or template_id"
        }
      ])
    end
  end

  describe "exporting as YAML" do
    test "round-trips through create", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project, name: "exported")

      conn =
        get(conn, ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/yaml")

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "text/yaml"
      yaml = response(conn, 200)
      assert yaml =~ "name: exported"

      Repo.update!(Ecto.Changeset.change(workflow, name: "renamed"))

      conn =
        post(
          recycle_conn(conn),
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{yaml: yaml})
        )

      assert %{"workflow" => %{"name" => "exported", "jobs" => [_job]}} =
               json_response(conn, 201)
    end

    @tag role: :viewer
    test "a viewer may export", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)

      conn =
        get(conn, ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/yaml")

      assert response(conn, 200) =~ "steps:"
    end
  end

  describe "templates" do
    test "creating from a template copies its workflow", %{
      conn: conn,
      project: project
    } do
      template = insert(:workflow_template, name: "Starter", code: @yaml)

      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{template_id: template.id})
        )

      assert %{"workflow" => %{"name" => "Starter", "jobs" => jobs}} =
               json_response(conn, 201)

      assert length(jobs) == 2
    end

    test "an unknown template is refused", %{conn: conn, project: project} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{template_id: Ecto.UUID.generate()})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/template_id",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end

    test "lists templates, filtered by q and tags", %{conn: conn} do
      insert(:workflow_template, name: "DHIS2 to FHIR", tags: ["dhis2", "fhir"])
      insert(:workflow_template, name: "CommCare sync", tags: ["commcare"])

      conn = get(conn, ~p"/api/workflow_templates?q=fhir&tags=dhis2")

      assert %{"data" => [%{"name" => "DHIS2 to FHIR"}], "links" => _} =
               json_response(conn, 200)
    end

    test "a support user publishes, then republishes", %{
      conn: conn,
      project: project
    } do
      workflow = insert(:simple_workflow, project: project)

      support = insert(:user, support_user: true)
      insert(:project_user, project: project, user: support, role: :viewer)
      token = Lightning.Accounts.generate_api_token(support)

      conn = put_req_header(conn, "authorization", "Bearer #{token}")

      conn1 =
        put(
          conn,
          ~p"/api/workflows/#{workflow.id}/template",
          Jason.encode!(%{name: "Mine", tags: ["a"]})
        )

      assert %{"template" => %{"name" => "Mine", "code" => code}} =
               json_response(conn1, 201)

      assert code =~ "steps:"

      conn2 =
        put(
          conn,
          ~p"/api/workflows/#{workflow.id}/template",
          Jason.encode!(%{name: "Mine v2"})
        )

      assert %{"template" => %{"name" => "Mine v2"}} = json_response(conn2, 200)
    end

    @tag role: :owner
    test "a project owner may not publish", %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)

      conn =
        put(
          conn,
          ~p"/api/workflows/#{workflow.id}/template",
          Jason.encode!(%{name: "Mine"})
        )

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "snapshots" do
    @tag role: :viewer
    test "a viewer lists a workflow's past versions and opens one", %{
      conn: conn,
      project: project
    } do
      workflow =
        insert(:simple_workflow, project: project, name: "v1") |> with_snapshot()

      [snapshot] = Lightning.Workflows.Snapshot.get_all_for(workflow)

      conn = get(conn, ~p"/api/workflows/#{workflow.id}/snapshots")

      assert %{
               "data" => [
                 %{
                   "id" => snapshot_id,
                   "lock_version" => _,
                   "latest" => true
                 }
               ]
             } = json_response(conn, 200)

      assert snapshot_id == snapshot.id

      conn =
        get(
          recycle_conn(conn),
          ~p"/api/workflows/#{workflow.id}/snapshots/#{snapshot.id}"
        )

      assert %{
               "snapshot" => %{
                 "id" => id,
                 "snapshot_id" => ^snapshot_id,
                 "name" => "v1",
                 "jobs" => [_],
                 "triggers" => [_],
                 "edges" => [_]
               }
             } = json_response(conn, 200)

      assert id == workflow.id
    end

    test "a snapshot of another workflow is not found", %{
      conn: conn,
      project: project
    } do
      workflow = insert(:simple_workflow, project: project) |> with_snapshot()
      other = insert(:simple_workflow, project: project) |> with_snapshot()
      [snapshot] = Lightning.Workflows.Snapshot.get_all_for(other)

      conn =
        get(conn, ~p"/api/workflows/#{workflow.id}/snapshots/#{snapshot.id}")

      assert_problem(conn, 404, :not_found, [])
    end
  end

  defp recycle_conn(conn) do
    auth = get_req_header(conn, "authorization")

    Phoenix.ConnTest.recycle(conn)
    |> put_req_header("authorization", hd(auth))
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end
end
