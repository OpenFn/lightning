defmodule LightningWeb.ApiMembersHelpers do
  @moduledoc false
  use LightningWeb, :verified_routes

  import Phoenix.ConnTest, only: [post: 3, put: 3]
  import Plug.Conn, only: [put_req_header: 3]

  @endpoint LightningWeb.Endpoint

  @doc "`PUT /api/projects/:project_id/members/:user_id` with `body`."
  def put_member(conn, project_id, user_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      ~p"/api/projects/#{project_id}/members/#{user_id}",
      Jason.encode!(body)
    )
  end

  @doc "`POST /api/projects/:project_id/invitations` with `body`."
  def post_invitation(conn, project_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/projects/#{project_id}/invitations", Jason.encode!(body))
  end

  @doc "The member resource the API answers for `project_user`."
  def member_resource(project_user, user) do
    %{
      "type" => "project_members",
      "id" => user.id,
      "attributes" => %{
        "email" => user.email,
        "first_name" => user.first_name,
        "last_name" => user.last_name,
        "role" => to_string(project_user.role),
        "failure_alert" => project_user.failure_alert,
        "digest" => to_string(project_user.digest)
      },
      "relationships" => %{},
      "links" => %{
        "self" =>
          "#{LightningWeb.Endpoint.url()}/api/projects/#{project_user.project_id}/members/#{user.id}"
      }
    }
  end

  def role_of(project_id, user_id) do
    case Lightning.Repo.get_by(Lightning.Projects.ProjectUser,
           project_id: project_id,
           user_id: user_id
         ) do
      nil -> nil
      project_user -> project_user.role
    end
  end
end
