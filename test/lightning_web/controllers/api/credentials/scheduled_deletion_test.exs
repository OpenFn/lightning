defmodule LightningWeb.API.Credentials.ScheduledDeletionTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

    credential = existing_credential(owner, project)

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     project: project,
     credential: credential}
  end

  describe "scheduling a deletion" do
    test "schedules it and unlinks it from projects and jobs at once", %{
      conn: conn,
      owner: owner,
      project: project,
      credential: credential
    } do
      [link] = Repo.preload(credential, :project_credentials).project_credentials
      workflow = insert(:workflow, project: project)
      job = insert(:job, workflow: workflow, project_credential_id: link.id)

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")

      assert %{
               "credential" => %{
                 "id" => id,
                 "scheduled_deletion" => scheduled,
                 "project_credentials" => [],
                 "projects" => []
               },
               "errors" => %{}
             } = json_response(conn, 200)

      assert id == credential.id
      assert is_binary(scheduled)
      assert Repo.reload(job).project_credential_id == nil
      assert Credentials.get_credential(credential.id).scheduled_deletion
    end

    test "scheduling one that is already scheduled changes nothing", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      credential = scheduled_for_deletion(credential)

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")

      assert json_response(conn, 200)["credential"]["scheduled_deletion"] ==
               DateTime.to_iso8601(credential.scheduled_deletion)

      assert Repo.reload(credential).scheduled_deletion ==
               credential.scheduled_deletion
    end
  end

  describe "cancelling a deletion" do
    test "clears the schedule", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      credential = scheduled_for_deletion(credential)

      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")

      assert json_response(conn, 200)["credential"]["scheduled_deletion"] == nil
      assert Repo.reload(credential).scheduled_deletion == nil
    end

    test "a credential that isn't scheduled is not found", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "anyone but the owner is refused, whether or not the credential exists",
         %{conn: conn, project: project, credential: credential} do
      superuser = insert(:user, role: :superuser)
      admin = insert(:user)
      insert(:project_user, project: project, user: admin, role: :admin)
      {sa_conn, _account} = with_service_account(conn, ["credentials:write"])

      callers = [
        with_pat(conn, superuser),
        with_pat(conn, admin),
        sa_conn
      ]

      for caller <- callers,
          id <- [credential.id, Ecto.UUID.generate(), "not-a-uuid"],
          request <- [&put/2, &delete/2] do
        caller
        |> request.(~p"/api/credentials/#{id}/scheduled_deletion")
        |> assert_problem(403, :forbidden, [])
      end

      refute Repo.reload(credential).scheduled_deletion
    end
  end

  describe "deleting at once" do
    test "a credential that runs have used is refused as in use", %{
      conn: conn,
      owner: owner,
      credential: credential
    } do
      insert(:step, credential: credential)

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}")
      |> assert_problem(409, :in_use, [])
    end
  end

  describe "a scheduled credential" do
    test "can't be edited", %{conn: conn, owner: owner, credential: credential} do
      credential = scheduled_for_deletion(credential)

      conn
      |> with_pat(owner)
      |> put_credential(credential.id, credential_body(%{}))
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
