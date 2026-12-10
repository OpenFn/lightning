defmodule LightningWeb.API.Credentials.ProjectLinksTest do
  @moduledoc """
  Sharing a credential with projects: linking it to a project (an editor or
  above there, and the credential's owner or the service account) and
  unlinking it, which takes it off that project's jobs.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :editor}])

    credential =
      insert(:credential, name: "Acme", schema: "raw", user: owner)
      |> with_body(%{name: "main", body: %{"password" => "x"}})

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     project: project,
     credential: credential}
  end

  defp linked?(credential, project),
    do:
      Repo.exists?(
        from pc in ProjectCredential,
          where:
            pc.credential_id == ^credential.id and
              pc.project_id == ^project.id
      )

  describe "linking" do
    test "links the owner's credential to a project they edit, then answers 200 again",
         %{conn: conn, owner: owner, project: project, credential: credential} do
      response =
        conn
        |> with_pat(owner)
        |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
        |> json_response(201)

      assert linked_project_ids(response) == [project.id]
      assert linked?(credential, project)

      again =
        build_conn()
        |> with_pat(owner)
        |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
        |> json_response(200)

      assert linked_project_ids(again) == [project.id]
    end

    test "copies the link to the project's sandboxes", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      sandbox =
        insert(:project,
          parent: project,
          project_users: [%{user: owner, role: :editor}]
        )

      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> json_response(201)

      assert linked?(credential, sandbox)
    end

    test "the service account links a credential whose owner is a member", %{
      conn: conn,
      project: project,
      credential: credential
    } do
      {conn, _account} =
        with_service_account(conn, ["credentials:write", "projects:write"])

      conn
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> json_response(201)

      assert linked?(credential, project)
    end

    test "refuses with no_access when the owner isn't a member", %{
      conn: conn,
      credential: credential
    } do
      other = insert(:project)

      {conn, _account} =
        with_service_account(conn, ["credentials:write", "projects:write"])

      conn
      |> put(~p"/api/projects/#{other.id}/credentials/#{credential.id}")
      |> assert_problem(422, :invalid, [
        %{
          "path" => "project_id",
          "code" => "no_access",
          "detail" => "the credential's owner is not a member of this project"
        }
      ])

      refute linked?(credential, other)
    end

    test "refuses a second credential with the same external id in the project",
         %{conn: conn, owner: owner, project: project, credential: credential} do
      Repo.update!(Ecto.Changeset.change(credential, external_id: "ext-1"))

      insert(:credential,
        name: "Other",
        user: insert(:user),
        external_id: "ext-1",
        project_credentials: [%{project_id: project.id}]
      )

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")

      assert %{"code" => "invalid", "errors" => [%{"code" => "taken"}]} =
               json_response(conn, 422)

      refute linked?(credential, project)
    end

    test "who may reach it", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      viewer = insert(:user)
      insert(:project_user, project: project, user: viewer, role: :viewer)
      stranger = insert(:user)

      for caller <- [viewer, stranger],
          project_id <- [project.id, Ecto.UUID.generate()] do
        conn
        |> with_pat(caller)
        |> put(~p"/api/projects/#{project_id}/credentials/#{credential.id}")
        |> assert_problem(403, :forbidden)
      end

      # An editor who doesn't own the credential may not link it.
      editor = insert(:user)
      insert(:project_user, project: project, user: editor, role: :editor)

      conn
      |> with_pat(editor)
      |> put(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(403, :forbidden)

      # A permitted caller learns that a credential doesn't exist.
      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{project.id}/credentials/#{Ecto.UUID.generate()}")
      |> assert_problem(404, :not_found)

      conn
      |> with_pat(owner)
      |> put(~p"/api/projects/#{project.id}/credentials/not-a-uuid")
      |> assert_problem(400, :invalid_parameter)

      refute linked?(credential, project)
    end
  end

  describe "unlinking" do
    test "unlinks it and takes it off the project's jobs", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      link =
        insert(:project_credential, project: project, credential: credential)

      job =
        insert(:job,
          workflow: insert(:workflow, project: project),
          project_credential: link
        )

      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> response(204)

      refute linked?(credential, project)
      assert Repo.reload!(job).project_credential_id == nil
    end

    test "answers 404 when it isn't linked", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(404, :not_found)
    end

    test "refuses a member who doesn't own the credential", %{
      conn: conn,
      project: project,
      credential: credential
    } do
      insert(:project_credential, project: project, credential: credential)
      admin = insert(:user)
      insert(:project_user, project: project, user: admin, role: :admin)

      conn
      |> with_pat(admin)
      |> delete(~p"/api/projects/#{project.id}/credentials/#{credential.id}")
      |> assert_problem(403, :forbidden)

      assert linked?(credential, project)
    end
  end
end
