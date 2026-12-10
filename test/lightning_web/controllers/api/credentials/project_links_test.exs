defmodule LightningWeb.API.Credentials.ProjectLinksTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    home = insert(:project, project_users: [%{user_id: owner.id, role: :owner}])
    credential = existing_credential(owner, home)

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     home: home,
     credential: credential}
  end

  describe "linking" do
    test "links the credential to a project the owner edits, and its sandboxes",
         %{conn: conn, owner: owner, home: home, credential: credential} do
      project =
        insert(:project, project_users: [%{user_id: owner.id, role: :editor}])

      sandbox = insert(:project, parent: project)

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")

      response = json_response(conn, 201)

      assert linked_project_ids(response) ==
               Enum.sort([home.id, project.id])

      assert Credentials.linked_to_project?(credential, project.id)
      assert Credentials.linked_to_project?(credential, sandbox.id)
    end

    test "linking again answers 200 and changes nothing", %{
      conn: conn,
      owner: owner,
      home: home,
      credential: credential
    } do
      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/projects/#{home.id}/credentials/#{credential.id}")

      assert linked_project_ids(json_response(conn, 200)) == [home.id]
    end

    test "the owner must be a member of the project", %{
      conn: conn,
      credential: credential
    } do
      project = insert(:project)
      {sa_conn, _} = with_service_account(conn, ["credentials:write"])

      sa_conn
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "project_id",
          "code" => "no_access",
          "detail" => "the credential's owner is not a member of this project"
        }
      ])

      refute Credentials.linked_to_project?(credential, project.id)
    end

    test "an editor who doesn't own the credential is refused", %{
      conn: conn,
      home: home,
      credential: credential
    } do
      editor = insert(:user)
      insert(:project_user, project: home, user: editor, role: :editor)
      other = insert(:project)
      insert(:project_user, project: other, user: editor, role: :editor)

      conn
      |> with_pat(editor)
      |> put(~p"/api/projects/#{other.id}/credentials/#{credential.id}")
      |> assert_problem(403, :forbidden, [])
    end

    test "a viewer or stranger is refused whether or not the credential exists",
         %{conn: conn, owner: owner, credential: credential} do
      project =
        insert(:project, project_users: [%{user_id: owner.id, role: :viewer}])

      stranger = insert(:user)

      for user <- [owner, stranger],
          id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(user)
        |> put(~p"/api/projects/#{project.id}/credentials/#{id}")
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "an editor hears 404 for an unknown credential and 400 for a bad id", %{
      conn: conn,
      owner: owner,
      home: home
    } do
      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{home.id}/credentials/#{Ecto.UUID.generate()}")
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{home.id}/credentials/not-a-uuid")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])
    end
  end

  describe "unlinking" do
    setup %{home: home, credential: credential} do
      [link] = Repo.preload(credential, :project_credentials).project_credentials
      workflow = insert(:workflow, project: home)
      job = insert(:job, workflow: workflow, project_credential_id: link.id)
      {:ok, job: job}
    end

    test "the owner unlinks it, and jobs lose it", %{
      conn: conn,
      owner: owner,
      home: home,
      credential: credential,
      job: job
    } do
      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/projects/#{home.id}/credentials/#{credential.id}")

      assert response(conn, 204) == ""
      refute Credentials.linked_to_project?(credential, home.id)
      assert Repo.reload(job).project_credential_id == nil
    end

    test "a project admin may unlink someone else's credential", %{
      conn: conn,
      home: home,
      credential: credential
    } do
      admin = insert(:user)
      insert(:project_user, project: home, user: admin, role: :admin)

      conn =
        conn
        |> with_pat(admin)
        |> delete(~p"/api/projects/#{home.id}/credentials/#{credential.id}")

      assert response(conn, 204) == ""
      refute Credentials.linked_to_project?(credential, home.id)
    end

    test "an editor who doesn't own it is refused", %{
      conn: conn,
      home: home,
      credential: credential
    } do
      editor = insert(:user)
      insert(:project_user, project: home, user: editor, role: :editor)

      conn
      |> with_pat(editor)
      |> delete(~p"/api/projects/#{home.id}/credentials/#{credential.id}")
      |> assert_problem(403, :forbidden, [])

      assert Credentials.linked_to_project?(credential, home.id)
    end

    test "a credential that isn't linked is not found", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      project =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(404, :not_found, [])
    end
  end
end
