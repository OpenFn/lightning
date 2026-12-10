defmodule LightningWeb.API.WebhookAuthMethodsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Repo
  alias Lightning.Workflows.WebhookAuthMethod

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  describe "creating and replacing" do
    @tag role: :admin
    test "an admin creates an API key method and sees the key once", %{
      conn: conn,
      project: project
    } do
      id = Ecto.UUID.generate()

      conn =
        put(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{id}",
          Jason.encode!(%{name: "partner", auth_type: "api"})
        )

      assert %{
               "data" => %{
                 "id" => ^id,
                 "type" => "webhook_auth_methods",
                 "attributes" => %{
                   "name" => "partner",
                   "auth_type" => "api",
                   "username" => nil,
                   "api_key" => key,
                   "api_key_last_characters" => last,
                   "triggers" => []
                 }
               }
             } = json_response(conn, 201)

      assert String.ends_with?(key, last)
      assert Repo.get!(WebhookAuthMethod, id).project_id == project.id
    end

    @tag role: :admin
    test "replacing renames and changes a basic method's password", %{
      conn: conn,
      project: project
    } do
      method =
        insert(:webhook_auth_method,
          project: project,
          username: "u1",
          password: "password1"
        )

      conn =
        put(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}",
          Jason.encode!(%{name: "renamed", password: "newpassword"})
        )

      assert %{"data" => %{"attributes" => attrs}} = json_response(conn, 200)
      refute Map.has_key?(attrs, "api_key")
      assert attrs["name"] == "renamed"
      assert attrs["username"] == "u1"
      assert Repo.get!(WebhookAuthMethod, method.id).password == "newpassword"
    end

    @tag role: :admin
    test "auth_type can't change", %{conn: conn, project: project} do
      method = insert(:webhook_auth_method, project: project)

      conn =
        put(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}",
          Jason.encode!(%{name: "x", auth_type: "api"})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/auth_type",
          "code" => "not_allowed",
          "detail" => "can't be changed"
        }
      ])
    end

    @tag role: :editor
    test "an editor is refused", %{conn: conn, project: project} do
      conn =
        put(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{Ecto.UUID.generate()}",
          Jason.encode!(%{name: "partner", auth_type: "api"})
        )

      assert_problem(conn, 403, :forbidden, [])
    end

    test "is refused in a sandbox, even to its owner", %{
      conn: conn,
      project: parent,
      user: user
    } do
      sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user: user, role: :owner}]
        )

      conn =
        put(
          conn,
          ~p"/api/projects/#{sandbox.id}/webhook_auth_methods/#{Ecto.UUID.generate()}",
          Jason.encode!(%{name: "partner", auth_type: "api"})
        )

      assert_problem(conn, 403, :forbidden, [])
    end
  end

  describe "listing" do
    @tag role: :viewer
    test "a member lists the project's methods, without secrets", %{
      conn: conn,
      project: project
    } do
      method = insert(:webhook_auth_method, project: project, name: "a")

      conn = get(conn, ~p"/api/projects/#{project.id}/webhook_auth_methods")

      assert %{"data" => [%{"id" => id, "attributes" => attrs}], "links" => _} =
               json_response(conn, 200)

      assert id == method.id
      refute Map.has_key?(attrs, "password")
    end

    @tag role: :viewer
    test "a sandbox lists its parent's methods", %{
      conn: conn,
      project: parent,
      user: user
    } do
      method = insert(:webhook_auth_method, project: parent)

      sandbox =
        insert(:project,
          parent: parent,
          project_users: [%{user: user, role: :viewer}]
        )

      conn = get(conn, ~p"/api/projects/#{sandbox.id}/webhook_auth_methods")

      assert %{"data" => [%{"id" => id}]} = json_response(conn, 200)
      assert id == method.id
    end
  end

  describe "attaching to a trigger and deleting" do
    @tag role: :admin
    test "a trigger takes methods; deleting one removes it from the trigger", %{
      conn: conn,
      project: project
    } do
      workflow =
        insert(:simple_workflow, project: project) |> Repo.preload(:triggers)

      [trigger] = workflow.triggers
      method = insert(:webhook_auth_method, project: project)

      conn1 =
        put(
          conn,
          ~p"/api/projects/#{project.id}/triggers/#{trigger.id}/webhook_auth_methods",
          Jason.encode!(%{webhook_auth_method_ids: [method.id]})
        )

      assert json_response(conn1, 200) == %{
               "data" => %{
                 "trigger_id" => trigger.id,
                 "webhook_auth_method_ids" => [method.id]
               }
             }

      conn2 =
        get(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}"
        )

      assert %{"data" => %{"attributes" => %{"triggers" => [%{"id" => tid}]}}} =
               json_response(conn2, 200)

      assert tid == trigger.id

      conn3 =
        delete(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}"
        )

      assert response(conn3, 204) == ""

      assert Repo.preload(trigger, :webhook_auth_methods, force: true).webhook_auth_methods ==
               []

      conn4 =
        delete(
          conn,
          ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}"
        )

      assert_problem(conn4, 409, :scheduled_for_deletion, [])
    end

    @tag role: :admin
    test "a method from another project is refused", %{
      conn: conn,
      project: project
    } do
      workflow =
        insert(:simple_workflow, project: project) |> Repo.preload(:triggers)

      other = insert(:webhook_auth_method, project: build(:project))

      conn =
        put(
          conn,
          ~p"/api/projects/#{project.id}/triggers/#{hd(workflow.triggers).id}/webhook_auth_methods",
          Jason.encode!(%{webhook_auth_method_ids: [other.id]})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/webhook_auth_method_ids/0",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end
  end
end
