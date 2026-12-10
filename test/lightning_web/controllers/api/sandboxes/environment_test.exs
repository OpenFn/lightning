defmodule LightningWeb.API.Sandboxes.EnvironmentTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects

  setup %{conn: conn} do
    editor = insert(:user)
    sandbox = insert(:project, parent: insert(:project), env: "staging")
    insert(:project_user, project: sandbox, user: editor, role: :editor)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(editor)

    %{conn: conn, editor: editor, sandbox: sandbox}
  end

  describe "SANDBOX-08 PUT /api/projects/:id/environment" do
    test "an editor chooses the environment the sandbox's runs use", %{
      conn: conn,
      sandbox: sandbox
    } do
      assert %{"data" => %{"attributes" => %{"env" => "uat"}}} =
               conn
               |> put(~p"/api/projects/#{sandbox.id}/environment", %{env: "uat"})
               |> json_response(200)

      assert Projects.get_project!(sandbox.id).env == "uat"
    end

    test "a missing or malformed env and unknown keys are one 422", %{
      conn: conn,
      sandbox: sandbox
    } do
      for {body, expected} <- [
            {%{}, [{"#/env", "required"}]},
            {%{env: "Not A Slug!"}, [{"#/env", "format"}]},
            {%{env: "uat", other: 1}, [{"#/other", "unknown_key"}]}
          ] do
        assert %{"code" => "invalid", "errors" => errors} =
                 conn
                 |> put(~p"/api/projects/#{sandbox.id}/environment", body)
                 |> json_response(422)

        assert Enum.map(errors, &{&1["pointer"], &1["code"]}) == expected
      end

      assert Projects.get_project!(sandbox.id).env == "staging"
    end

    test "a viewer, a stranger, and anyone on a top-level project are refused 403",
         %{conn: conn, sandbox: sandbox} do
      viewer = insert(:user)
      insert(:project_user, project: sandbox, user: viewer, role: :viewer)
      owner = insert(:user)

      root =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      for {user, project_id} <- [
            {viewer, sandbox.id},
            {insert(:user), sandbox.id},
            {owner, root.id}
          ] do
        assert %{"code" => "forbidden"} =
                 conn
                 |> assign_bearer(user)
                 |> put(~p"/api/projects/#{project_id}/environment", %{
                   env: "uat"
                 })
                 |> json_response(403)
      end
    end

    test "auth.missing_grant: a token without projects:write is 403 insufficient_scope",
         %{conn: conn, sandbox: sandbox} do
      {conn, _account} = with_service_account(conn, ["collections:write"])

      assert %{"code" => "insufficient_scope"} =
               conn
               |> put(~p"/api/projects/#{sandbox.id}/environment", %{env: "uat"})
               |> json_response(403)
    end
  end
end
