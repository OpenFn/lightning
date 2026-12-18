defmodule LightningWeb.API.Workflows.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers
  import Lightning.Factories

  import LightningWeb.ApiWorkflowsHelpers,
    only: [
      put_enabled: 4,
      write_callers: 1,
      write_refusals: 1,
      assert_workflows_unchanged: 1
    ]

  alias Lightning.Auditing.Audit
  alias Lightning.Workflows.Presence

  @moduletag api_version: "2026-12-01"

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "deleting" do
    test "marks the workflow deleted as the workflow list does, answers 204 with no body, and records who did it",
         %{conn: conn, project: project, user: user} do
      workflow = insert(:simple_workflow, name: "doomed", project: project)

      conn = delete(conn, ~p"/api/projects/#{project}/workflows/#{workflow}")
      assert_spec_response(conn, 204)

      assert response(conn, 204) == ""

      stored = Repo.preload(Repo.reload!(workflow), :triggers)
      assert stored.deleted_at
      assert stored.name == "doomed_del"
      assert [%{enabled: false}] = stored.triggers

      assert [%{actor_id: actor_id}] =
               Repo.all(
                 from a in Audit,
                   where:
                     a.item_id == ^workflow.id and
                       a.event == "marked_for_deletion"
               )

      assert actor_id == user.id
    end

    test "a deleted workflow leaves the list and is 404 on every workflow route, a second delete included",
         %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)
      path = ~p"/api/projects/#{project}/workflows/#{workflow}"

      conn |> delete(path) |> response(204)

      assert %{"data" => []} =
               conn
               |> get(~p"/api/projects/#{project}/workflows")
               |> json_response(200)

      for response <- [
            get(conn, path),
            delete(conn, path),
            put_enabled(conn, project.id, workflow.id, true),
            conn
            |> put_req_header("content-type", "application/json")
            |> patch(path, Jason.encode!(%{name: "back"}))
          ] do
        assert_problem(response, 404, :not_found, [])
        assert_spec_response(response, 404)
      end
    end

    test "goes ahead while the workflow is open in the editor, as the workflow list does",
         %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)
      Presence.track_user_presence(insert(:user), workflow, self())

      conn
      |> delete(~p"/api/projects/#{project}/workflows/#{workflow}")
      |> response(204)

      assert Repo.reload!(workflow).deleted_at
    end
  end

  describe "who may reach it" do
    setup :write_callers

    test "a refused caller gets 403 for every id, a permitted one 404 for a workflow the project hasn't got and 400 for a malformed id, and nothing is deleted",
         context do
      for {caller, pid, id, {status, code, entries}} <- write_refusals(context) do
        caller
        |> delete(~p"/api/projects/#{pid}/workflows/#{id}")
        |> assert_problem(status, code, entries)
      end

      assert_workflows_unchanged(context)
    end

    test "admins, editors, owners, support staff with no membership and the service account may",
         %{project: project, permitted: permitted} do
      for {who, caller} <- permitted do
        workflow = insert(:simple_workflow, project: project)

        assert caller
               |> delete(
                 ~p"/api/projects/#{project.id}/workflows/#{workflow.id}"
               )
               |> response(204),
               "#{who} couldn't delete"

        assert Repo.reload!(workflow).deleted_at, "#{who} didn't delete"
      end
    end
  end

  describe "stale writes" do
    test "deleting a workflow another request changed mid-delete is 409 concurrent_edit, and leaves it as the other request left it",
         %{conn: conn, project: project} do
      workflow = insert(:simple_workflow, name: "kept", project: project)
      Lightning.RaceHelpers.bump_workflow_lock_mid_save(workflow.id)

      conn
      |> delete(~p"/api/projects/#{project}/workflows/#{workflow}")
      |> assert_problem(409, :concurrent_edit, [])

      stored = Repo.preload(Repo.reload!(workflow), :triggers)
      assert %{name: "kept", deleted_at: nil, lock_version: 1} = stored
      assert [%{enabled: true}] = stored.triggers

      refute Repo.exists?(
               from a in Audit,
                 where:
                   a.item_id == ^workflow.id and
                     a.event == "marked_for_deletion"
             )
    end
  end
end
