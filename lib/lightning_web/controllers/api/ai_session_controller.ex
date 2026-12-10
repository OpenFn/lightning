defmodule LightningWeb.API.AiSessionController do
  @moduledoc """
  The AI assistant's chats, for Lightning's own app. Only `/api/v3` routes
  here, and only the web app's session token: a person has to accept the
  assistant's disclaimer in the app before anything is sent to it, so a
  personal access token or the service account gets 403 `forbidden`, whatever
  it holds. An instance without the assistant answers 501 `not_implemented`.

  A chat belongs to a project. Any project member may list and read its chats,
  start one, send messages and retry them, viewers included
  (`{:ai_assistant, :use_ai_assistant}`). Applying the code a reply suggests,
  and reverting it, needs a role that may edit workflows
  (`{:ai_assistant, :apply_ai_changes}`).

  `GET /api/v3/projects/:project_id/ai_sessions` is paginated: `page` (default
  1) and `page_size` (default 10, at most 100), with `job_id` or `workflow_id`.
  """
  use LightningWeb, :controller

  alias Lightning.AiAssistant
  alias Lightning.AiAssistant.Conversations
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.AiSessionJSON

  plug :require_session_token
  plug :require_assistant

  plug AuthorizeAction,
       {:ai_assistant, :apply_ai_changes}
       when action in [:create_application, :delete_application]

  plug AuthorizeAction,
       {:ai_assistant, :use_ai_assistant}
       when action not in [:create_application, :delete_application]

  @use {:ai_assistant, :use_ai_assistant}
  @apply {:ai_assistant, :apply_ai_changes}
  @max_content 10_000

  @doc """
  A page of the project's chats about `job_id` or `workflow_id`, newest first,
  without their messages.
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @use
           ),
         {:ok, filter} <- list_filter(params) do
      page =
        Conversations.paginate_sessions(
          project.id,
          filter,
          LightningWeb.API.Filters.page(params)
        )

      render(conn, "index.json", page: page, filter: filter, conn: conn)
    end
  end

  @doc """
  Starts a chat about a job (`kind` `job_code`) or a workflow (`kind`
  `workflow`, with no `workflow_id` for a new one), with its first `message`.
  Answers 201 with the chat, its message `pending`.
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(scope, Request.param(conn, "project_id"), @use),
         {:ok, body} <-
           Request.document(conn, "ai_sessions",
             attributes: [:kind, :job_id, :workflow_id, :message]
           ),
         {:ok, kind, job, workflow, entries} <-
           read_subject(project.id, body.attributes),
         message = body.attributes["message"],
         {:ok, content, request, message_entries} <-
           read_message(
             project.id,
             message,
             [:data, :attributes, :message],
             object?: true
           ),
         :ok <- Errors.refuse(body.entries ++ entries ++ message_entries),
         :ok <- Conversations.check_quota(project.id),
         {:ok, session} <-
           Conversations.start_session(
             project,
             kind,
             job,
             workflow,
             scope.actor,
             content,
             request
           ) do
      conn
      |> put_status(:created)
      |> put_resp_header("location", ~p"/api/v3/ai_sessions/#{session.id}")
      |> render("show.json", session: session, conn: conn)
    end
  end

  @doc "A chat with its messages, oldest first."
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, session} <- session(conn, @use) do
      render(conn, "show.json", session: session, conn: conn)
    end
  end

  @doc """
  Sends a message in a chat. Answers 201 with the message, `pending`; fetch
  the chat again to see the answer.
  """
  @spec create_message(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create_message(conn, _params) do
    with {:ok, session} <- session(conn, @use),
         {:ok, body} <-
           Request.document(conn, "ai_messages",
             attributes: [:content, :context, :attach]
           ),
         {:ok, content, request, entries} <-
           read_message(
             project_id(session),
             body.attributes,
             [:data, :attributes],
             object?: false
           ),
         :ok <- Errors.refuse(body.entries ++ entries),
         :ok <- Conversations.check_quota(project_id(session)),
         {:ok, message} <-
           Conversations.send_message(
             session,
             conn.assigns.scope.actor,
             content,
             request
           ) do
      conn
      |> put_status(:created)
      |> render("message.json", message: message, session: session, conn: conn)
    end
  end

  @doc """
  Asks again with what a failed message sent the first time. Answers 201 with
  the message, `pending`. Only a failed message a person sent can be retried.
  """
  @spec retry(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def retry(conn, _params) do
    with {:ok, session} <- session(conn, @use),
         {:ok, message} <- message(conn, session),
         :ok <- retryable(message),
         :ok <- Conversations.check_quota(project_id(session)),
         {:ok, message} <- Conversations.retry_message(session, message) do
      conn
      |> put_status(:created)
      |> render("message.json", message: message, session: session, conn: conn)
    end
  end

  @doc """
  Applies the code an assistant message suggests to the chat's job, saving the
  workflow. Answers 201 with the message, its `application` filled in.
  """
  @spec create_application(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def create_application(conn, _params) do
    with {:ok, session} <- session(conn, @apply),
         {:ok, message} <- message(conn, session),
         {:ok, message} <-
           message
           |> then(
             &Conversations.apply_message(session, &1, conn.assigns.scope.actor)
           )
           |> application_refusal() do
      conn
      |> put_status(:created)
      |> render("message.json", message: message, session: session, conn: conn)
    end
  end

  @doc """
  Reverts an applied message: puts the job's code back as it was before.
  Answers 200 with the message, its `application` marked reverted.
  """
  @spec delete_application(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def delete_application(conn, _params) do
    with {:ok, session} <- session(conn, @apply),
         {:ok, message} <- message(conn, session),
         {:ok, message} <-
           message
           |> then(
             &Conversations.revert_message(session, &1, conn.assigns.scope.actor)
           )
           |> application_refusal() do
      render(conn, "message.json",
        message: message,
        session: session,
        conn: conn
      )
    end
  end

  ## Plugs

  defp require_session_token(conn, _opts) do
    if conn.assigns[:session_token?] do
      conn
    else
      conn |> FallbackController.call({:error, :forbidden}) |> halt()
    end
  end

  defp require_assistant(conn, _opts) do
    if AiAssistant.enabled?() do
      conn
    else
      conn |> Problem.respond(Problem.new(:not_implemented)) |> halt()
    end
  end

  ## Targets

  defp session(conn, permission) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      permission,
      &Conversations.get_project_id/1,
      &Conversations.get_session_for_project/2
    )
  end

  defp message(conn, session) do
    with {:ok, id} <- Request.id(Request.param(conn, "message_id")),
         do: Conversations.get_message(session, id)
  end

  defp project_id(session) do
    {:ok, project_id} = Conversations.get_project_id(session.id)
    project_id
  end

  ## Reading the request

  defp list_filter(params) do
    case {params["job_id"], params["workflow_id"]} do
      {nil, nil} ->
        parameter_error(:required, "job_id", "send job_id or workflow_id")

      {job_id, nil} ->
        with {:ok, id} <- Request.id({{:parameter, "job_id"}, job_id}),
             do: {:ok, %{job_id: id}}

      {nil, workflow_id} ->
        with {:ok, id} <-
               Request.id({{:parameter, "workflow_id"}, workflow_id}),
             do: {:ok, %{workflow_id: id}}

      {_job_id, _workflow_id} ->
        parameter_error(
          :exclusive,
          "workflow_id",
          "send job_id or workflow_id, not both"
        )
    end
  end

  defp parameter_error(code, name, detail),
    do:
      {:error,
       Problem.new(:invalid_parameter,
         errors: [Errors.entry({:parameter, name}, {detail, code: code})]
       )}

  defp read_subject(project_id, attributes) do
    under = [:data, :attributes]
    kind = attributes["kind"]
    job_id = attributes["job_id"]
    workflow_id = attributes["workflow_id"]

    cond do
      kind not in Conversations.kinds() ->
        {:ok, nil, nil, nil,
         [entry(under ++ [:kind], "must be job_code or workflow", :not_allowed)]}

      kind == "job_code" and not is_nil(workflow_id) ->
        {:ok, kind, nil, nil,
         [
           entry(
             under ++ [:workflow_id],
             "is not taken by a job_code session",
             :not_allowed
           )
         ]}

      kind == "workflow" and not is_nil(job_id) ->
        {:ok, kind, nil, nil,
         [
           entry(
             under ++ [:job_id],
             "is not taken by a workflow session",
             :not_allowed
           )
         ]}

      kind == "job_code" ->
        reference(
          under ++ [:job_id],
          job_id,
          &Conversations.get_job(project_id, &1),
          required: true
        )
        |> then(fn {record, entries} -> {:ok, kind, record, nil, entries} end)

      true ->
        reference(
          under ++ [:workflow_id],
          workflow_id,
          &Conversations.get_workflow(project_id, &1),
          required: false
        )
        |> then(fn {record, entries} -> {:ok, kind, nil, record, entries} end)
    end
  end

  defp reference(location, nil, _get, required: true),
    do: {nil, [entry(location, "can't be blank", :required)]}

  defp reference(_location, nil, _get, required: false), do: {nil, []}

  defp reference(location, id, get, _opts) do
    with {:ok, id} <- Request.id({location, id}),
         {:ok, record} <- get.(id) do
      {record, []}
    else
      _missing -> {nil, [Errors.entry(location, Errors.not_visible())]}
    end
  end

  # The content, and what the message asks to send, of a message: the body's
  # attributes when sending one, or the `message` object when starting a chat.
  defp read_message(_project_id, message, location, object?: true)
       when not is_map(message) do
    {:ok, nil, %{},
     [
       if(is_nil(message),
         do: entry(location, "can't be blank", :required),
         else: entry(location, "must be an object", :type)
       )
     ]}
  end

  defp read_message(project_id, message, location, opts) do
    accepted = ["content", "context", "attach"]

    unknown =
      if Keyword.fetch!(opts, :object?),
        do:
          for(
            key <- Map.keys(message),
            key not in accepted,
            do: entry(location ++ [key], "is not accepted", :unknown_key)
          ),
        else: []

    content = message["content"]

    {context, context_entries} =
      read_context(message["context"], location ++ [:context])

    {attach, attach_entries} =
      read_attach(project_id, message["attach"], location ++ [:attach])

    {:ok, content, %{"context" => context, "attach" => attach},
     unknown ++
       content_entries(content, location ++ [:content]) ++
       context_entries ++ attach_entries}
  end

  defp content_entries(nil, location),
    do: [entry(location, "can't be blank", :required)]

  defp content_entries(content, location) when not is_binary(content),
    do: [entry(location, "must be a string", :type)]

  defp content_entries(content, location) do
    cond do
      String.trim(content) == "" ->
        [entry(location, "can't be blank", :required)]

      String.length(content) > @max_content ->
        [entry(location, "should be at most 10000 characters", :too_long)]

      true ->
        []
    end
  end

  defp read_context(nil, _location), do: {nil, []}

  defp read_context(context, location) when is_map(context) do
    keys = ["name", "body", "adaptor"]

    entries =
      Enum.flat_map(context, fn {key, value} ->
        context_entry(key, value, keys, location ++ [key])
      end)

    {Map.take(context, keys), entries}
  end

  defp read_context(_context, location),
    do: {nil, [entry(location, "must be an object", :type)]}

  defp context_entry(key, value, keys, location) do
    cond do
      key not in keys -> [entry(location, "is not accepted", :unknown_key)]
      not is_binary(value) -> [entry(location, "must be a string", :type)]
      true -> []
    end
  end

  defp read_attach(_project_id, nil, _location), do: {%{}, []}

  defp read_attach(project_id, attach, location) when is_map(attach) do
    flags = ["code", "logs", "io"]
    ids = ["step_id", "run_id"]

    entries =
      Enum.flat_map(attach, fn {key, value} ->
        attach_entry(project_id, key, value, {flags, ids}, location ++ [key])
      end)

    needs_source =
      (attach["logs"] == true or attach["io"] == true) and
        is_nil(attach["step_id"]) and is_nil(attach["run_id"])

    source_entries =
      if needs_source,
        do: [
          entry(
            location ++ ["run_id"],
            "is needed to attach logs or io",
            :required
          )
        ],
        else: []

    {Map.take(attach, flags ++ ids), entries ++ source_entries}
  end

  defp read_attach(_project_id, _attach, location),
    do: {%{}, [entry(location, "must be an object", :type)]}

  defp attach_entry(project_id, key, value, {flags, ids}, location) do
    cond do
      key in flags and not is_boolean(value) ->
        [entry(location, "must be true or false", :type)]

      key in ids ->
        attachment_source(project_id, key, value, location)

      key not in (flags ++ ids) ->
        [entry(location, "is not accepted", :unknown_key)]

      true ->
        []
    end
  end

  defp attachment_source(project_id, key, value, location) do
    in_project? =
      case Request.id({location, value}) do
        {:ok, id} when key == "step_id" ->
          Conversations.step_in_project?(project_id, id)

        {:ok, id} ->
          Conversations.run_in_project?(project_id, id)

        _invalid ->
          false
      end

    if in_project?, do: [], else: [Errors.entry(location, Errors.not_visible())]
  end

  defp entry(location, detail, code),
    do: Errors.entry(location, {detail, code: code})

  ## Refusals

  defp retryable(%{role: :user, status: :error}), do: :ok

  defp retryable(_message),
    do:
      Errors.refuse([
        entry(
          {:path, "message_id"},
          "is not a failed message a person sent",
          :not_allowed
        )
      ])

  defp application_refusal({:error, :not_applicable}),
    do:
      Errors.refuse([
        entry(
          {:path, "message_id"},
          "suggests no code for a saved job",
          :not_supported
        )
      ])

  defp application_refusal({:error, :already_applied}),
    do:
      Errors.refuse([
        entry({:path, "message_id"}, "is already applied", :unchanged)
      ])

  defp application_refusal({:error, :not_applied}),
    do:
      Errors.refuse([
        entry({:path, "message_id"}, "is not applied", :not_allowed)
      ])

  defp application_refusal(other), do: other
end
