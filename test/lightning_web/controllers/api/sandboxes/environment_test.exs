defmodule LightningWeb.API.Sandboxes.EnvironmentTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Projects.Environment
  alias Lightning.Repo

  setup %{conn: conn} do
    editor = insert(:user)
    viewer = insert(:user)

    root =
      insert(:project,
        project_users: [%{user_id: editor.id, role: :owner}]
      )

    sandbox =
      insert(:project,
        parent: root,
        project_users: [
          %{user_id: editor.id, role: :editor},
          %{user_id: viewer.id, role: :viewer}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     editor: editor,
     viewer: viewer,
     root: root,
     sandbox: sandbox}
  end

  describe "choosing a sandbox's environment" do
    test "an editor sets the environment its runs resolve credentials in", %{
      conn: conn,
      editor: editor,
      sandbox: sandbox
    } do
      assert Environment.fetch(sandbox) == {:error, :environment_not_configured}

      body =
        conn
        |> assign_bearer(editor)
        |> put(~p"/api/projects/#{sandbox}/environment", %{"env" => "staging"})
        |> json_response(200)

      assert body["data"]["attributes"]["env"] == "staging"
      assert Environment.fetch(Repo.reload!(sandbox)) == {:ok, "staging"}
    end

    test "refuses an environment name that isn't a short slug", %{
      conn: conn,
      editor: editor,
      sandbox: sandbox
    } do
      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{sandbox}/environment", %{"env" => "Not A Slug"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/env",
          "code" => "format",
          "detail" => "must be a short slug"
        }
      ])
    end

    test "a viewer is refused, and so is anyone on a root project", %{
      conn: conn,
      editor: editor,
      viewer: viewer,
      root: root,
      sandbox: sandbox
    } do
      conn
      |> assign_bearer(viewer)
      |> put(~p"/api/projects/#{sandbox}/environment", %{"env" => "staging"})
      |> assert_problem(403, :forbidden, [])

      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{root}/environment", %{"env" => "staging"})
      |> assert_problem(403, :forbidden, [])
    end
  end
end
