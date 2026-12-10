defmodule LightningWeb.ApiProjectMembersHelpers do
  @moduledoc """
  Requests and expected documents for the project members routes.
  """
  use LightningWeb, :verified_routes

  import Phoenix.ConnTest, only: [post: 3, put: 3]
  import Plug.Conn, only: [put_req_header: 3]

  @endpoint LightningWeb.Endpoint

  def put_member(conn, project_id, user_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(
      ~p"/api/projects/#{project_id}/members/#{user_id}",
      Jason.encode!(body)
    )
  end

  def post_invitation(conn, project_id, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/projects/#{project_id}/invitations", Jason.encode!(body))
  end

  @doc "One member's resource object, as the routes answer it."
  def member_resource(project_id, project_user) do
    user = project_user.user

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
      "links" => %{"self" => member_url(project_id, user.id)}
    }
  end

  def member_document(project_id, project_user) do
    %{
      "data" => member_resource(project_id, project_user),
      "included" => [],
      "links" => %{"self" => member_url(project_id, project_user.user.id)}
    }
  end

  def member_url(project_id, user_id),
    do:
      "#{LightningWeb.Endpoint.url()}/api/projects/#{project_id}/members/#{user_id}"

  def role_of(project_id, user_id) do
    case Lightning.Projects.get_project_member(project_id, user_id) do
      {:ok, member} -> member.role
      {:error, :not_found} -> nil
    end
  end
end
