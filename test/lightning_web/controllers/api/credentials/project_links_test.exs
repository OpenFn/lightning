defmodule LightningWeb.API.Credentials.ProjectLinksTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp owned_credential(owner) do
    insert(:credential, name: "Acme", schema: "raw", user: owner)
    |> with_body(%{name: "main", body: %{"password" => "x"}})
  end

  describe "linking" do
    test "an owner who is an editor links their credential, and it reaches the project's sandboxes",
         %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project, project_users: [%{user: owner, role: :editor}])

      sandbox =
        insert(:project,
          parent: project,
          project_users: [%{user: owner, role: :editor}]
        )

      credential = owned_credential(owner)

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")

      response = json_response(conn, 201)
      assert response["credential"]["id"] == credential.id

      assert Projects.get_project_credential(project.id, credential.id)
      assert Projects.get_project_credential(sandbox.id, credential.id)
    end

    test "linking again answers 200 and writes nothing", %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project, project_users: [%{user: owner, role: :editor}])

      credential = existing_credential(owner, project)
      before = audit_ids(credential.id)

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")

      assert %{"credential" => %{"id" => _}} = json_response(conn, 200)
      assert audit_ids(credential.id) == before
    end

    test "the service account links a credential whose owner is a member",
         %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project, project_users: [%{user: owner, role: :viewer}])

      credential = owned_credential(owner)

      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> json_response(201)

      assert Projects.get_project_credential(project.id, credential.id)
    end

    test "an owner who isn't a member of the project is a no_access entry",
         %{conn: conn} do
      owner = insert(:user)
      project = insert(:project)
      credential = owned_credential(owner)

      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "project_id",
          "code" => "no_access",
          "detail" => "the credential's owner is not a member of this project"
        }
      ])
    end

    test "a credential scheduled for deletion answers 409", %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project, project_users: [%{user: owner, role: :editor}])

      credential = scheduled_for_deletion(owned_credential(owner))

      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "who may reach it", %{conn: conn} do
      owner = insert(:user)
      viewer = insert(:user)
      editor = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :viewer},
            %{user: viewer, role: :viewer},
            %{user: editor, role: :editor}
          ]
        )

      credential = owned_credential(owner)
      unknown = Ecto.UUID.generate()

      # No role that may link, whatever the credential id.
      for caller <- [insert(:user), viewer, owner],
          id <- [credential.id, unknown, "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> put(~p"/api/projects/#{project.id}/credentials/#{id}")
        |> assert_problem(403, :forbidden, [])
      end

      # An editor who doesn't own the credential.
      conn
      |> with_pat(editor)
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(403, :forbidden, [])

      conn
      |> with_pat(editor)
      |> put(~p"/api/projects/#{project.id}/credentials/#{unknown}")
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(editor)
      |> put(~p"/api/projects/#{project.id}/credentials/not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])

      refute Projects.get_project_credential(project.id, credential.id)
    end
  end

  describe "unlinking" do
    test "a project admin unlinks someone else's credential, and its jobs lose it",
         %{conn: conn} do
      owner = insert(:user)
      admin = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :editor},
            %{user: admin, role: :admin}
          ]
        )

      credential = existing_credential(owner, project)

      project_credential =
        Projects.get_project_credential(project.id, credential.id)

      job =
        insert(:job,
          workflow: build(:workflow, project: project),
          project_credential: project_credential
        )

      conn =
        conn
        |> with_pat(admin)
        |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")

      assert response(conn, 204) == ""
      refute Projects.get_project_credential(project.id, credential.id)
      assert Repo.reload(job).project_credential_id == nil
    end

    test "the owner unlinks their own credential as an editor", %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project, project_users: [%{user: owner, role: :editor}])

      credential = existing_credential(owner, project)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> response(204)

      refute Projects.get_project_credential(project.id, credential.id)
    end

    test "a credential that isn't linked answers 404", %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project, project_users: [%{user: owner, role: :owner}])

      credential = owned_credential(owner)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(404, :not_found, [])
    end

    test "an editor who doesn't own it, and a stranger, are refused",
         %{conn: conn} do
      owner = insert(:user)
      editor = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :editor},
            %{user: editor, role: :editor}
          ]
        )

      credential = existing_credential(owner, project)

      for caller <- [editor, insert(:user)] do
        conn
        |> with_pat(caller)
        |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
        |> assert_problem(403, :forbidden, [])
      end

      assert Projects.get_project_credential(project.id, credential.id)
    end
  end
end
