defmodule LightningWeb.API.AiSessions.RefusalsTest do
  use LightningWeb.ConnCase, async: true

  @moduletag :capture_log

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import LightningWeb.ApiAiSessionHelpers

  setup :assistant_on

  defp session_in(project, user) do
    insert(:chat_session,
      session_type: "workflow_template",
      project: project,
      user: user,
      title: "Plan"
    )
  end

  defp read_paths(project_id, session_id) do
    [
      {:get,
       "/api/projects/#{project_id}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}"},
      {:get, "/api/ai_sessions/#{session_id}"},
      {:post, "/api/ai_sessions/#{session_id}/messages"},
      {:post,
       "/api/ai_sessions/#{session_id}/messages/#{Ecto.UUID.generate()}/retries"}
    ]
  end

  describe "who may reach it" do
    test "a caller with no standing is refused alike for a session that exists, is unknown, or isn't a UUID",
         %{conn: conn} do
      stranger = insert(:user)
      conn = session_conn(conn, stranger)
      project = insert(:project)
      session = session_in(project, insert(:user))

      for session_id <- [session.id, Ecto.UUID.generate(), "nope"],
          {verb, path} <- read_paths(project.id, session_id) do
        conn
        |> dispatch(@endpoint, verb, path, %{"content" => "hi"})
        |> assert_problem(403, :forbidden, [])
      end

      for project_id <- [project.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> post(~p"/api/projects/#{project_id}/ai_sessions", %{})
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a member is refused alike for an unknown or malformed session id, since a session's project comes from the session",
         %{conn: conn} do
      %{conn: conn} = member_with_session(conn, :viewer)

      conn
      |> get(~p"/api/ai_sessions/#{Ecto.UUID.generate()}")
      |> assert_problem(403, :forbidden, [])

      conn
      |> get(~p"/api/ai_sessions/nope")
      |> assert_problem(403, :forbidden, [])
    end

    test "a member who hasn't met the project's MFA requirement is refused",
         %{conn: conn} do
      user = insert(:user)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user_id: user.id, role: :owner}]
        )

      session = session_in(project, user)
      conn = session_conn(conn, user)

      for {verb, path} <- read_paths(project.id, session.id) do
        conn
        |> dispatch(@endpoint, verb, path, %{"content" => "hi"})
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a project scheduled for deletion answers 409 to a member", %{
      conn: conn
    } do
      user = insert(:user)

      project =
        insert(:project,
          scheduled_deletion: ~U[2026-01-01 00:00:00Z],
          project_users: [%{user_id: user.id, role: :owner}]
        )

      conn
      |> session_conn(user)
      |> get(
        ~p"/api/projects/#{project.id}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}"
      )
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  describe "token kinds" do
    test "a personal access token is refused, since a person must be behind each request",
         %{conn: conn} do
      %{project: project, user: user} = member_with_session(conn, :owner)
      token = Lightning.Accounts.generate_api_token(user)

      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")
      |> get(
        ~p"/api/projects/#{project.id}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}"
      )
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "an instance without the assistant" do
    test "does not offer it", %{conn: conn} do
      %{conn: conn, project: project} = member_with_session(conn, :owner)

      Mox.stub(Lightning.MockConfig, :apollo, fn _key -> nil end)

      conn
      |> post(~p"/api/projects/#{project.id}/ai_sessions", %{
        "kind" => "workflow",
        "message" => %{"content" => "hi"}
      })
      |> assert_problem(501, :not_implemented, [])
    end
  end
end
