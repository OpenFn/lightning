defmodule LightningWeb.API.Workflows.ReadOnlyTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    owner = insert(:user)
    main = insert(:project, project_users: [%{user: owner, role: :owner}])

    sandbox =
      insert(:project,
        parent: main,
        project_users: [%{user: owner, role: :owner}]
      )

    %{owner: assign_bearer(conn, owner), main: main, sandbox: sandbox}
  end

  describe "editing a live workflow" do
    test "on main a live workflow is read-only, even for an owner",
         %{owner: conn, main: main} do
      workflow =
        insert(:simple_workflow, name: "live", project: main, state: :live)

      conn
      |> patch(
        ~p"/api/projects/#{main.id}/workflows/#{workflow.id}",
        Jason.encode!(%{name: "changed"})
      )
      |> assert_problem(403, :forbidden, [])

      assert Repo.reload!(workflow).name == "live"
    end

    test "in a sandbox the same live workflow is edited and saved at once",
         %{owner: conn, sandbox: sandbox} do
      workflow =
        insert(:simple_workflow, name: "live", project: sandbox, state: :live)

      conn =
        patch(
          conn,
          ~p"/api/projects/#{sandbox.id}/workflows/#{workflow.id}",
          Jason.encode!(%{name: "changed"})
        )

      assert %{"workflow" => %{"name" => "changed"}} = json_response(conn, 200)
      assert Repo.reload!(workflow).name == "changed"
    end

    test "a draft on main stays editable", %{owner: conn, main: main} do
      workflow = insert(:simple_workflow, name: "draft", project: main)

      conn =
        patch(
          conn,
          ~p"/api/projects/#{main.id}/workflows/#{workflow.id}",
          Jason.encode!(%{name: "changed"})
        )

      assert %{"workflow" => %{"name" => "changed"}} = json_response(conn, 200)
    end
  end
end
