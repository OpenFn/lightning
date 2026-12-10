defmodule LightningWeb.API.Credentials.ScheduledDeletionTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Credentials
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "scheduling a deletion" do
    test "the owner schedules it, which unlinks it from every project and its jobs at once",
         %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      credential = existing_credential(owner, project)

      [project_credential] =
        Repo.preload(credential, :project_credentials).project_credentials

      job =
        insert(:job,
          workflow: build(:workflow, project: project),
          project_credential: project_credential
        )

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")

      assert %{
               "credential" => %{
                 "id" => id,
                 "project_credentials" => [],
                 "projects" => []
               },
               "errors" => %{}
             } = json_response(conn, 200)

      assert id == credential.id
      assert Credentials.get_credential(credential.id).scheduled_deletion
      assert Repo.reload(job).project_credential_id == nil
    end

    test "scheduling one already scheduled changes nothing", %{conn: conn} do
      owner = insert(:user)

      credential =
        scheduled_for_deletion(existing_credential(owner, insert(:project)))

      conn =
        conn
        |> with_pat(owner)
        |> put(~p"/api/credentials/#{credential.id}/scheduled_deletion")

      assert %{"credential" => %{"id" => id}} = json_response(conn, 200)
      assert id == credential.id

      assert Credentials.get_credential(credential.id).scheduled_deletion ==
               credential.scheduled_deletion
    end
  end

  describe "cancelling a deletion" do
    test "the owner cancels it; links removed when it was scheduled stay removed",
         %{conn: conn} do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      credential = existing_credential(owner, project)
      {:ok, _} = Credentials.schedule_credential_deletion(credential, owner)

      conn =
        conn
        |> with_pat(owner)
        |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")

      assert %{"credential" => %{"id" => id, "project_credentials" => []}} =
               json_response(conn, 200)

      assert id == credential.id
      assert Credentials.get_credential(credential.id).scheduled_deletion == nil
    end

    test "a credential that isn't scheduled answers 404", %{conn: conn} do
      owner = insert(:user)
      credential = existing_credential(owner, insert(:project))

      conn
      |> with_pat(owner)
      |> delete(~p"/api/credentials/#{credential.id}/scheduled_deletion")
      |> assert_problem(404, :not_found, [])
    end
  end

  describe "who may reach it" do
    test "anyone but the owner gets the same 403 for it, an unknown id and a malformed one",
         %{conn: conn} do
      owner = insert(:user)

      admin = insert(:user)

      project =
        insert(:project, project_users: [%{user: admin, role: :admin}])

      credential = existing_credential(owner, project)
      unknown = Ecto.UUID.generate()

      {service_account, _account} =
        with_service_account(conn, ["credentials:write"])

      for caller <- [
            with_pat(conn, insert(:user)),
            with_pat(conn, insert(:user, role: :superuser)),
            with_pat(conn, admin),
            service_account
          ],
          verb <- [:put, :delete],
          id <- [credential.id, unknown, "not-a-uuid"] do
        caller
        |> dispatch(@endpoint, verb, "/api/credentials/#{id}/scheduled_deletion")
        |> assert_problem(403, :forbidden, [])
      end

      assert Credentials.get_credential(credential.id).scheduled_deletion == nil
    end

    test "the owner hears 403 for an unknown or malformed id, since nobody may delete every credential",
         %{conn: conn} do
      owner = with_pat(conn, insert(:user))

      for verb <- [:put, :delete], id <- [Ecto.UUID.generate(), "not-a-uuid"] do
        owner
        |> dispatch(@endpoint, verb, "/api/credentials/#{id}/scheduled_deletion")
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
