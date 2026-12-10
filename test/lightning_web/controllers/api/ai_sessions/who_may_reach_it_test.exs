defmodule LightningWeb.API.AiSessions.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiAiSessionHelpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Repo
  alias LightningWeb.API.SessionHelpers

  setup :assistant_on

  setup do
    [stranger, short_of_mfa, member] = insert_list(3, :user)
    support = insert(:user, support_user: true)
    superuser = insert(:user, role: :superuser)

    project =
      insert(:project,
        project_users: [
          %{user: member, role: :viewer},
          %{user: short_of_mfa, role: :owner}
        ],
        requires_mfa: true
      )

    # The member has MFA; the owner beside them doesn't.
    insert(:user_totp, user: member)

    member =
      Repo.reload!(member)
      |> Ecto.Changeset.change(mfa_enabled: true)
      |> Repo.update!()

    session =
      insert(:chat_session, session_type: "workflow_template", project: project)

    message =
      insert(:chat_message, chat_session: session, role: :user, status: :error)

    %{
      project: project,
      session: session,
      message: message,
      member: member,
      refused: [
        stranger: stranger,
        short_of_mfa: short_of_mfa,
        support_without_access: support,
        superuser: superuser
      ]
    }
  end

  test "a caller refused on a project gets the same 403 for it, an unknown project and one that isn't a UUID, and nothing is written",
       %{project: project, refused: refused} do
    for {who, user} <- refused,
        project_id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"],
        superuser_learns?(who, project_id, project) == false,
        {method, path, body} <- [
          {:get,
           "/api/projects/#{project_id}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}",
           nil},
          {:post, "/api/projects/#{project_id}/ai_sessions",
           %{"kind" => "workflow", "content" => "Hi"}}
        ] do
      build_conn()
      |> SessionHelpers.session_conn(user)
      |> dispatch(@endpoint, method, path, body && Jason.encode!(body))
      |> assert_problem(403, :forbidden, [])
    end

    assert Repo.aggregate(ChatSession, :count) == 1
  end

  test "a superuser, who may learn which projects exist, hears 404 and 400 for a project id",
       %{refused: refused} do
    conn = SessionHelpers.session_conn(build_conn(), refused[:superuser])

    conn
    |> get(
      "/api/projects/#{Ecto.UUID.generate()}/ai_sessions?job_id=#{Ecto.UUID.generate()}"
    )
    |> assert_problem(404, :not_found, [])

    conn
    |> get("/api/projects/not-a-uuid/ai_sessions?job_id=#{Ecto.UUID.generate()}")
    |> assert_problem(400, :invalid_parameter, [
      %{"path" => "project_id", "code" => "type", "detail" => "is not a UUID"}
    ])
  end

  test "a session's routes give the same 403 for a session, an unknown one and one that isn't a UUID",
       %{session: session, message: message, refused: refused, member: member} do
    callers = Keyword.put(refused, :member_any_session_id, member)

    for {who, user} <- callers,
        session_id <- [session.id, Ecto.UUID.generate(), "not-a-uuid"],
        # The member may reach their own project's session.
        not (who == :member_any_session_id and session_id == session.id),
        {method, path, body} <- [
          {:get, "/api/ai_sessions/#{session_id}", nil},
          {:post, "/api/ai_sessions/#{session_id}/messages",
           %{"content" => "Hi"}},
          {:post,
           "/api/ai_sessions/#{session_id}/messages/#{message.id}/retries", nil},
          {:put,
           "/api/ai_sessions/#{session_id}/messages/#{message.id}/application",
           nil},
          {:delete,
           "/api/ai_sessions/#{session_id}/messages/#{message.id}/application",
           nil}
        ] do
      build_conn()
      |> SessionHelpers.session_conn(user)
      |> dispatch(@endpoint, method, path, body && Jason.encode!(body))
      |> assert_problem(403, :forbidden, [])
    end

    assert Repo.aggregate(ChatMessage, :count) == 1
    assert Repo.reload!(message).status == :error
  end

  test "a project scheduled for deletion answers 409 to its members", %{
    project: project,
    session: session,
    member: member
  } do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    conn = SessionHelpers.session_conn(build_conn(), member)

    for {method, path, body} <- [
          {:get,
           "/api/projects/#{project.id}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}",
           nil},
          {:post, "/api/projects/#{project.id}/ai_sessions",
           %{"kind" => "workflow", "content" => "Hi"}},
          {:get, "/api/ai_sessions/#{session.id}", nil},
          {:post, "/api/ai_sessions/#{session.id}/messages",
           %{"content" => "Hi"}}
        ] do
      conn
      |> dispatch(@endpoint, method, path, body && Jason.encode!(body))
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  test "an instance without the assistant offers none of its routes", %{
    project: project,
    session: session,
    message: message,
    member: member
  } do
    assistant_off()
    conn = SessionHelpers.session_conn(build_conn(), member)

    for {method, path} <- [
          {:get,
           "/api/projects/#{project.id}/ai_sessions?workflow_id=#{Ecto.UUID.generate()}"},
          {:post, "/api/projects/#{project.id}/ai_sessions"},
          {:get, "/api/ai_sessions/#{session.id}"},
          {:post, "/api/ai_sessions/#{session.id}/messages"},
          {:post,
           "/api/ai_sessions/#{session.id}/messages/#{message.id}/retries"},
          {:put,
           "/api/ai_sessions/#{session.id}/messages/#{message.id}/application"},
          {:delete,
           "/api/ai_sessions/#{session.id}/messages/#{message.id}/application"}
        ] do
      conn
      |> dispatch(@endpoint, method, path, nil)
      |> assert_problem(501, :not_implemented, [])
    end
  end

  # A superuser may learn that a project id names nothing, or isn't a UUID;
  # those answers are held by their own test.
  defp superuser_learns?(:superuser, project_id, project),
    do: project_id != project.id

  defp superuser_learns?(_who, _project_id, _project), do: false
end
