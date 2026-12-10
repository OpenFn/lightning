defmodule LightningWeb.API.Projects.AdministeringTest do
  @moduledoc """
  What a superuser and the service account may do to any project: list them
  all, edit them, schedule their deletion and cancel it.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Accounts
  alias Lightning.Auditing.Audit
  alias Lightning.Projects
  alias Lightning.Projects.Project

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp as(conn, user), do: assign_bearer(conn, Accounts.generate_api_token(user))

  defp scheduled_project do
    insert(:project,
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
      project_users: [%{user: insert(:user), role: :owner}]
    )
  end

  describe "listing every project" do
    test "a person who isn't a superuser still lists only their own", %{
      conn: conn
    } do
      user = insert(:user)
      theirs = insert(:project, project_users: [%{user: user, role: :viewer}])
      insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      ids =
        conn
        |> as(user)
        |> get(~p"/api/projects")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["id"])

      assert ids == [theirs.id]
    end
  end

  describe "editing any project" do
    test "a superuser who isn't a member replaces a project's name and description",
         %{conn: conn} do
      project =
        insert(:project,
          name: "old-name",
          project_users: [%{user: insert(:user), role: :owner}]
        )

      conn =
        conn
        |> as(insert(:user, role: :superuser))
        |> put(~p"/api/projects/#{project.id}", %{
          name: "new-name",
          description: "changed by an admin"
        })

      assert %{"data" => %{"attributes" => %{"name" => "new-name"}}} =
               json_response(conn, 200)

      assert %Project{name: "new-name", description: "changed by an admin"} =
               Projects.get_project(project.id)
    end
  end

  describe "DELETE /api/projects/:id" do
    test "a superuser who isn't a member schedules the deletion, stops its triggers and audits it",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)

      project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      workflow = insert(:simple_workflow, project: project)

      conn = conn |> as(superuser) |> delete(~p"/api/projects/#{project.id}")

      assert response(conn, 204) == ""

      assert %Project{scheduled_deletion: %DateTime{}} =
               Projects.get_project(project.id)

      refute Lightning.Repo.reload!(hd(workflow.triggers)).enabled

      assert %Audit{event: "deletion_scheduled", actor_id: actor_id} =
               Lightning.Repo.get_by(Audit, item_id: project.id)

      assert actor_id == superuser.id
    end

    test "the project's owner may schedule it; an admin may not", %{conn: conn} do
      owner = insert(:user)
      admin = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: admin, role: :admin}
          ]
        )

      assert_problem(
        conn |> as(admin) |> delete(~p"/api/projects/#{project.id}"),
        403,
        :forbidden,
        []
      )

      assert response(
               conn |> as(owner) |> delete(~p"/api/projects/#{project.id}"),
               204
             )
    end

    test "the service account with projects:write schedules it", %{conn: conn} do
      project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      conn =
        conn
        |> with_service_account(["projects:write"])
        |> elem(0)
        |> delete(~p"/api/projects/#{project.id}")

      assert response(conn, 204) == ""
    end

    test "a project already scheduled answers 409 scheduled_for_deletion", %{
      conn: conn
    } do
      project = scheduled_project()

      conn =
        conn
        |> as(insert(:user, role: :superuser))
        |> delete(~p"/api/projects/#{project.id}")

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end

    test "a non-member is forbidden for an existing, unknown or malformed id; a superuser hears 404 and 400",
         %{conn: conn} do
      project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      stranger = insert(:user)

      for id <- [project.id, Ecto.UUID.generate(), "nope"] do
        assert_problem(
          conn |> as(stranger) |> delete(~p"/api/projects/#{id}"),
          403,
          :forbidden,
          []
        )
      end

      superuser = insert(:user, role: :superuser)

      assert_problem(
        conn
        |> as(superuser)
        |> delete(~p"/api/projects/#{Ecto.UUID.generate()}"),
        404,
        :not_found,
        []
      )

      assert_problem(
        conn |> as(superuser) |> delete(~p"/api/projects/nope"),
        400,
        :invalid_parameter,
        [%{"path" => "id", "code" => "type", "detail" => "is not a UUID"}]
      )
    end
  end

  describe "DELETE /api/projects/:id/scheduled_deletion" do
    test "a superuser cancels a scheduled deletion and gets the project back, audited",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      project = scheduled_project()

      conn =
        conn
        |> as(superuser)
        |> delete(~p"/api/projects/#{project.id}/scheduled_deletion")

      assert %{"data" => %{"id" => id}} = json_response(conn, 200)
      assert id == project.id
      assert %Project{scheduled_deletion: nil} = Projects.get_project(project.id)

      assert %Audit{event: "deletion_cancelled"} =
               Lightning.Repo.get_by(Audit, item_id: project.id)
    end

    test "the service account with projects:write cancels it", %{conn: conn} do
      project = scheduled_project()

      conn =
        conn
        |> with_service_account(["projects:write"])
        |> elem(0)
        |> delete(~p"/api/projects/#{project.id}/scheduled_deletion")

      assert json_response(conn, 200)
    end

    test "the project's own owner can't cancel it", %{conn: conn} do
      owner = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second),
          project_users: [%{user: owner, role: :owner}]
        )

      assert_problem(
        conn
        |> as(owner)
        |> delete(~p"/api/projects/#{project.id}/scheduled_deletion"),
        403,
        :forbidden,
        []
      )
    end

    test "a project that isn't scheduled answers 404", %{conn: conn} do
      project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      assert_problem(
        conn
        |> as(insert(:user, role: :superuser))
        |> delete(~p"/api/projects/#{project.id}/scheduled_deletion"),
        404,
        :not_found,
        []
      )
    end
  end
end
