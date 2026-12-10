defmodule LightningWeb.API.ProjectSettings.NotificationsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  setup %{conn: conn} do
    viewer = insert(:user, first_name: "Vera", last_name: "Viewer")
    owner = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: viewer, role: :viewer},
          %{user: owner, role: :owner}
        ]
      )

    conn = put_req_header(conn, "accept", "application/json")

    %{
      conn: conn,
      project: project,
      viewer_user: viewer,
      owner_user: owner,
      viewer: with_pat(conn, viewer),
      owner: with_pat(conn, owner)
    }
  end

  defp put_prefs(conn, project, user_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      "/api/projects/#{project.id}/members/#{user_id}/notifications",
      Jason.encode!(body)
    )
  end

  defp prefs(project, user) do
    pu = Repo.get_by!(ProjectUser, project_id: project.id, user_id: user.id)
    {pu.failure_alert, pu.digest}
  end

  describe "setting your own notifications" do
    test "a viewer turns failure alerts on and picks a weekly digest",
         %{viewer: viewer, project: project, viewer_user: user} do
      conn =
        put_prefs(viewer, project, user.id, %{
          "failure_alert" => true,
          "digest" => "weekly"
        })

      url =
        "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members/#{user.id}"

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "project_members",
                 "id" => user.id,
                 "attributes" => %{
                   "email" => user.email,
                   "first_name" => "Vera",
                   "last_name" => "Viewer",
                   "role" => "viewer",
                   "failure_alert" => true,
                   "digest" => "weekly"
                 },
                 "relationships" => %{},
                 "links" => %{"self" => url}
               },
               "included" => [],
               "links" => %{"self" => url <> "/notifications"}
             }

      assert prefs(project, user) == {true, :weekly}
    end

    test "a digest outside the list and a missing alert are refused together",
         %{viewer: viewer, project: project, viewer_user: user} do
      viewer
      |> put_prefs(project, user.id, %{"digest" => "hourly"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/failure_alert",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{
          "pointer" => "#/digest",
          "code" => "not_allowed",
          "detail" => "is invalid"
        }
      ])

      assert prefs(project, user) == {false, :never}
    end
  end

  describe "who may set them" do
    test "nobody may change another member's, whatever their role",
         %{owner: owner, project: project, viewer_user: user, conn: conn} do
      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      for caller <- [owner, service_account] do
        caller
        |> put_prefs(project, user.id, %{
          "failure_alert" => true,
          "digest" => "daily"
        })
        |> assert_problem(403, :forbidden, [])
      end

      assert prefs(project, user) == {false, :never}
    end

    test "a member hears 404 for a user who isn't a member and 400 for a malformed id; a stranger hears 403 for all",
         %{conn: conn, viewer: viewer, project: project} do
      body = %{"failure_alert" => true, "digest" => "daily"}

      viewer
      |> put_prefs(project, Ecto.UUID.generate(), body)
      |> assert_problem(404, :not_found, [])

      viewer
      |> put_prefs(project, "nope", body)
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "user_id"})
      ])

      stranger = with_pat(conn, insert(:user))

      for user_id <- [Ecto.UUID.generate(), "nope"] do
        stranger
        |> put_prefs(project, user_id, body)
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
