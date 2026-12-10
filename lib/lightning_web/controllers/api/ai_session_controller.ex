defmodule LightningWeb.API.AiSessionController do
  @moduledoc """
  The AI assistant's sessions, for Lightning's own app. Every route takes only
  the app's session token (`LightningWeb.Plugs.RequireSessionToken`), and an
  instance without the assistant answers 501 `not_implemented`.

  A session belongs to a project and every collaborator may read it
  (`Lightning.Policies.AiSessions`). Members, viewers included, may start one,
  send messages and retry a failed one. Applying a reply's suggested code to
  its job, and reverting that, needs an editor.

  `GET /api/projects/:project_id/ai_sessions` is paginated. It takes `page`
  (default 1) and `page_size` (default 10, at most 100), and exactly one of
  `job_id` or `workflow_id`.
  """
  use LightningWeb, :controller

  alias Lightning.AiAssistant
  alias Lightning.AiAssistant.Limiter
  alias Lightning.AiAssistant.Sessions
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug :require_assistant

  plug AuthorizeAction,
       {:ai_sessions, :access_ai_sessions} when action in [:index, :show]

  plug AuthorizeAction,
       {:ai_sessions, :use_ai_assistant}
       when action in [:create, :create_message, :retry_message]

  plug AuthorizeAction,
       {:ai_sessions, :apply_ai_changes}
       when action in [:apply_message, :revert_message]

  @create_keys [:kind, :job_id, :workflow_id, :content, :context, :attach]
  @message_keys [:content, :context, :attach]

  @doc "A page of a project's sessions about one job or one workflow."
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:ai_sessions, :access_ai_sessions}
           ),
         {:ok, filter} <- list_filter(params) do
      page =
        Sessions.paginate_for_project(project, filter, Filters.page(params))

      render(conn, "index.json", page: page, filters: filter, conn: conn)
    end
  end

  @doc "Starts a session with its first message."
  def create(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:ai_sessions, :use_ai_assistant}
           ),
         {:ok, unknown} <- Request.check(conn, nil, @create_keys),
         changeset = Sessions.cast_create(project, conn.body_params),
         :ok <- Errors.refuse(unknown ++ entries(changeset)),
         :ok <- Limiter.validate_quota(project.id),
         {:ok, session} <- Sessions.create(project, scope.actor, changeset) do
      conn
      |> put_status(:created)
      |> render("show.json", session: session, conn: conn)
    end
  end

  @doc "A session with its messages, oldest first."
  def show(conn, _params) do
    with {:ok, session} <- session(conn, :access_ai_sessions) do
      render(conn, "show.json", session: session, conn: conn)
    end
  end

  @doc "Sends a message in a session."
  def create_message(conn, _params) do
    with {:ok, session} <- session(conn, :use_ai_assistant),
         {:ok, project_id} <- Sessions.project_id(session.id),
         {:ok, unknown} <- Request.check(conn, nil, @message_keys),
         changeset = Sessions.cast_message(project_id, conn.body_params),
         :ok <- Errors.refuse(unknown ++ entries(changeset)),
         :ok <- Limiter.validate_quota(project_id),
         {:ok, message} <-
           Sessions.send_message(session, conn.assigns.scope.actor, changeset) do
      conn
      |> put_status(:created)
      |> render("message.json", message: message)
    end
  end

  @doc "Asks the assistant again with a failed message."
  def retry_message(conn, _params) do
    with {:ok, session} <- session(conn, :use_ai_assistant),
         {:ok, message} <- message(conn, session),
         {:ok, project_id} <- Sessions.project_id(session.id),
         {:ok, unknown} <- Request.check(conn, nil, []),
         :ok <- Errors.refuse(unknown),
         :ok <- retryable(message),
         :ok <- Limiter.validate_quota(project_id),
         {:ok, message} <- Sessions.retry(session, message) do
      conn
      |> put_status(:created)
      |> render("message.json", message: message)
    end
  end

  @doc """
  Writes a reply's suggested code onto its session's job. 201 when it
  applies, 200 when it was already applied and the job still holds it.
  """
  def apply_message(conn, _params) do
    with {:ok, session} <- session(conn, :apply_ai_changes),
         {:ok, message} <- message(conn, session),
         {:ok, unknown} <- Request.check(conn, nil, []),
         :ok <- Errors.refuse(unknown),
         {:ok, outcome, message} <-
           session
           |> Sessions.apply(message, conn.assigns.scope.actor)
           |> refuse_application() do
      conn
      |> put_status(if outcome == :applied, do: :created, else: :ok)
      |> render("message.json", message: message)
    end
  end

  @doc "Reverts an applied suggestion, putting back the job's earlier body."
  def revert_message(conn, _params) do
    with {:ok, session} <- session(conn, :apply_ai_changes),
         {:ok, message} <- message(conn, session),
         {:ok, _message} <-
           session
           |> Sessions.revert(message, conn.assigns.scope.actor)
           |> refuse_application() do
      send_resp(conn, :no_content, "")
    end
  end

  defp require_assistant(conn, _opts) do
    if AiAssistant.enabled?(),
      do: conn,
      else: Problem.halt(conn, Problem.new(:not_implemented))
  end

  defp session(conn, action) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      {:ai_sessions, action},
      &Sessions.project_id/1,
      &Sessions.get_for_project/2
    )
  end

  defp message(conn, session) do
    with {:ok, id} <- Request.id(Request.param(conn, "message_id")),
         do: Sessions.get_message(session, id)
  end

  defp entries(%Ecto.Changeset{valid?: true}), do: []
  defp entries(changeset), do: Errors.from_changeset(changeset)

  defp retryable(%{role: :user, status: :error}), do: :ok

  defp retryable(_message),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, "message_id"},
          {"is not a failed message", code: :not_allowed}
        )
      ])

  defp refuse_application({:error, :nothing_to_apply}),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, "message_id"},
          {"has no suggested code", code: :not_allowed}
        )
      ])

  defp refuse_application({:error, :not_supported}),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, "id"},
          {"is not about a saved job", code: :not_supported}
        )
      ])

  defp refuse_application(result), do: result

  @list_types %{job_id: Ecto.UUID, workflow_id: Ecto.UUID}

  defp list_filter(params) do
    changeset =
      {%{}, @list_types}
      |> Ecto.Changeset.cast(params, Map.keys(@list_types))

    changeset =
      case {Map.has_key?(params, "job_id"), Map.has_key?(params, "workflow_id")} do
        {false, false} ->
          Ecto.Changeset.add_error(changeset, :job_id, "can't be blank",
            code: :required
          )

        {true, true} ->
          Ecto.Changeset.add_error(
            changeset,
            :workflow_id,
            "can't be sent with job_id",
            code: :exclusive
          )

        _one ->
          changeset
      end

    changeset
    |> Ecto.Changeset.apply_action(:validate)
    |> Errors.refuse_parameters()
  end
end
