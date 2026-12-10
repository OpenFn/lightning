defmodule LightningWeb.API.Credentials.ScheduledDeletionTest do
  @moduledoc """
  CREDENTIAL-12: the owner deletes a credential. Deletion is scheduled and can
  be cancelled; scheduling unlinks it from projects and jobs at once.
  Immediate deletion is refused once runs have used it, and the service
  account is refused.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])
    credential = existing_credential(owner, project)

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     project: project,
     credential: credential}
  end

  describe "PUT /api/credentials/:id/scheduled_deletion" do
    test "schedules it, unlinks it from projects and jobs at once", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      workflow = insert(:workflow, project: project)

      job =
        insert(:job,
          workflow: workflow,
          project_credential:
            Repo.get_by!(Lightning.Projects.ProjectCredential,
              credential_id: credential.id
            )
        )

      response =
        conn
        |> with_pat(owner)
        |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
        |> json_response(200)

      assert response["credential"]["scheduled_deletion"]
      assert response["credential"]["project_credentials"] == []

      assert Credentials.get_credential(credential.id).scheduled_deletion
      assert Repo.reload!(job).project_credential_id == nil
    end

    test "scheduling again changes nothing", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      scheduled = scheduled_for_deletion(credential)

      response =
        conn
        |> with_pat(owner)
        |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
        |> json_response(200)

      assert response["credential"]["scheduled_deletion"]

      assert Credentials.get_credential(credential.id).scheduled_deletion ==
               scheduled.scheduled_deletion
    end

    test "is refused to anyone but the owner, existing or not", %{
      conn: conn,
      project: project,
      credential: credential
    } do
      editor = insert(:user)
      insert(:project_user, project: project, user: editor, role: :admin)

      for id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(editor)
        |> put(~p"/api/credentials/#{id}/scheduled_deletion")
        |> assert_problem(403, :forbidden)
      end

      refute Credentials.get_credential(credential.id).scheduled_deletion
    end

    test "is refused to a superuser who doesn't own it", %{
      conn: conn,
      credential: credential
    } do
      conn
      |> with_pat(insert(:user, role: :superuser))
      |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(403, :forbidden)
    end

    test "is refused to the service account", %{
      conn: conn,
      credential: credential
    } do
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn
      |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(403, :forbidden)

      refute Credentials.get_credential(credential.id).scheduled_deletion
    end

    test "needs the credentials:write grant", %{
      conn: conn,
      credential: credential
    } do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(403, :insufficient_scope)
    end
  end

  describe "DELETE /api/credentials/:id/scheduled_deletion" do
    test "cancels a scheduled deletion; links stay removed", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> json_response(200)

      response =
        build_conn()
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")
        |> json_response(200)

      assert response["credential"]["scheduled_deletion"] == nil
      assert response["credential"]["project_credentials"] == []
      refute Credentials.get_credential(credential.id).scheduled_deletion
    end

    test "answers 404 for a credential that isn't scheduled", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(404, :not_found)
    end

    test "is refused to anyone but the owner", %{
      conn: conn,
      credential: credential
    } do
      scheduled_for_deletion(credential)

      conn
      |> with_pat(insert(:user))
      |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(403, :forbidden)

      assert Credentials.get_credential(credential.id).scheduled_deletion
    end
  end

  describe "a credential scheduled for deletion" do
    test "refuses edits with 409, and can still be deleted at once", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      scheduled_for_deletion(credential)

      conn
      |> with_pat(owner)
      |> put_credential(credential.id, credential_body(%{}))
      |> assert_problem(409, :scheduled_for_deletion)

      build_conn()
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}")
      |> response(204)

      refute Credentials.get_credential(credential.id)
    end
  end

  describe "DELETE /api/credentials/:id once runs have used it" do
    test "is refused with 409 in_use, and can be scheduled instead", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      workflow = insert(:workflow, project: project)
      job = insert(:job, workflow: workflow)
      insert(:step, job: job, credential: credential)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}")
      |> assert_problem(409, :in_use)

      assert Credentials.get_credential(credential.id)

      build_conn()
      |> with_pat(owner)
      |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> json_response(200)
    end
  end
end
