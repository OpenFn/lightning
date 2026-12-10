defmodule LightningWeb.API.AiSessionController do
  @moduledoc """
  The AI assistant's conversations, for Lightning's own app.

  Every action takes only a session token (`LightningWeb.SessionToken`), since
  a person has to be behind each request; any other token kind is 403
  `forbidden`. On an instance without the assistant every action is 501
  `not_implemented`. Both come before permission, since neither says anything
  about a project.

  A session belongs to a project, and any member may read it, start one, send
  messages and retry them, viewers included (`:access_project`). Applying a
  suggestion to a job, and reverting it, changes the job, so it needs edit
  rights on the project's workflows (`:edit_workflow`).
  """
  use LightningWeb, :controller

  alias Lightning.AiAssistant
  alias Lightning.AiAssistant.Conversations
  alias Lightning.AiAssistant.Limiter
  alias Lightning.Jobs
  alias Lightning.Workflows
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  @read {:project_users, :access_project}
  @edit {:project_users, :edit_workflow}

  @max_content 10_000

  plug :require_session_token
  plug :require_assistant
  plug AuthorizeAction, @read when action not in [:apply, :revert]
  plug AuthorizeAction, @edit when action in [:apply, :revert]

  def index(conn, params) do
    with {:ok, project} <- project(conn),
         {:ok, filters} <- list_filters(params) do
      page =
        Conversations.list_sessions(project.id, filters, Filters.page(params))

      render(conn, :index, page: page, filters: filters)
    end
  end

  def create(conn, _params) do
    body = conn.body_params
    user = conn.assigns.current_resource

    with {:ok, project} <- project(conn),
         {:ok, attrs} <- read_start(project, body),
         :ok <- check_quota(project.id),
         {:ok, session} <- Conversations.start_session(project, user, attrs) do
      conn
      |> put_status(:created)
      |> render(:show, session: session)
    end
  end

  def show(conn, _params) do
    with {:ok, session} <- session(conn, @read) do
      render(conn, :show, session: session)
    end
  end

  def create_message(conn, _params) do
    user = conn.assigns.current_resource

    with {:ok, session} <- session(conn, @read),
         {:ok, attrs} <-
           read_message(session_project_id(session), conn.body_params, []),
         :ok <- check_quota(session_project_id(session)),
         {:ok, message} <- Conversations.send_message(session, user, attrs) do
      conn
      |> put_status(:created)
      |> render(:message, message: message, session: session)
    end
  end

  def retry(conn, _params) do
    with {:ok, session} <- session(conn, @read),
         {:ok, message} <- message(conn, session),
         :ok <- retryable(message),
         :ok <- check_quota(session_project_id(session)),
         {:ok, message} <- Conversations.retry(message) do
      conn
      |> put_status(:created)
      |> render(:message, message: message, session: session)
    end
  end

  def apply(conn, _params) do
    user = conn.assigns.current_resource

    with {:ok, session} <- session(conn, @edit),
         {:ok, message} <- message(conn, session),
         {:ok, change} <- apply_suggestion(session, message, user) do
      conn
      |> put_status(:created)
      |> render(:applied_change, change: change, session: session)
    end
  end

  def revert(conn, _params) do
    user = conn.assigns.current_resource

    with {:ok, session} <- session(conn, @edit),
         {:ok, id} <- Request.id(Request.param(conn, "applied_change_id")),
         {:ok, change} <- Conversations.get_applied_change(session, id),
         {:ok, change} <- revert_change(change, user) do
      render(conn, :applied_change, change: change, session: session)
    end
  end

  # Refusals that come before permission.

  defp require_session_token(conn, _opts) do
    if conn.assigns[:session_token?] == true,
      do: conn,
      else: halt_with(conn, Problem.new(:forbidden))
  end

  defp require_assistant(conn, _opts) do
    if AiAssistant.enabled?(),
      do: conn,
      else: halt_with(conn, Problem.new(:not_implemented))
  end

  defp halt_with(conn, problem),
    do: conn |> Problem.respond(problem) |> halt()

  # Targets.

  defp project(conn),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        @read
      )

  defp session(conn, permission) do
    Target.in_project_of(
      conn.assigns.scope,
      Request.param(conn, "id"),
      permission,
      &Conversations.project_id/1,
      &Conversations.get_session/2
    )
  end

  defp session_project_id(session) do
    {:ok, project_id} = Conversations.project_id(session.id)
    project_id
  end

  defp message(conn, session) do
    with {:ok, id} <- Request.id(Request.param(conn, "message_id")) do
      Conversations.get_message(session, id)
    end
  end

  # Lists.

  defp list_filters(params) do
    entries =
      for key <- ["job_id", "workflow_id"],
          value = params[key],
          not is_nil(value),
          not uuid?(value) do
        Errors.entry({:parameter, key}, {"is not a UUID", code: :type})
      end

    entries =
      if is_nil(params["job_id"]) and is_nil(params["workflow_id"]),
        do: [
          Errors.entry(
            {:parameter, "job_id"},
            {"send job_id or workflow_id", code: :required}
          )
          | entries
        ],
        else: entries

    case entries do
      [] ->
        {:ok,
         %{job_id: params["job_id"], workflow_id: params["workflow_id"]}
         |> Map.reject(fn {_key, value} -> is_nil(value) end)}

      entries ->
        {:error, Problem.new(:invalid_parameter, errors: entries)}
    end
  end

  # Bodies.

  defp read_start(project, body) do
    kind = Conversations.session_type(body["kind"]) && body["kind"]
    message = body["message"]

    {target, target_entries} = read_target(project.id, kind, body)

    kind_entries = kind_entries(body["kind"], kind)

    message_result =
      if is_map(message),
        do: read_message(project.id, message, ["message"]),
        else:
          {:error,
           [Errors.entry(["message"], {"can't be blank", code: :required})]}

    case {kind_entries ++ target_entries, message_result} do
      {[], {:ok, message_attrs}} ->
        {:ok, Map.merge(Map.put(target, :kind, kind), message_attrs)}

      {entries, {:ok, _attrs}} ->
        Errors.refuse(entries)

      {entries, {:error, more}} ->
        Errors.refuse(entries ++ more)
    end
  end

  defp kind_entries(nil, _kind),
    do: [Errors.entry(["kind"], {"can't be blank", code: :required})]

  defp kind_entries(_sent, nil),
    do: [
      Errors.entry(["kind"], {"must be job_code or workflow", code: :invalid})
    ]

  defp kind_entries(_sent, _kind), do: []

  defp read_target(project_id, "job_code", body) do
    case reference(
           body["job_id"],
           ["job_id"],
           &Jobs.get_job_for_project(project_id, &1)
         ) do
      {:ok, nil} ->
        {%{}, [Errors.entry(["job_id"], {"can't be blank", code: :required})]}

      {:ok, job} ->
        {%{job: job}, []}

      {:error, entry} ->
        {%{}, [entry]}
    end
  end

  defp read_target(project_id, "workflow", body) do
    case reference(
           body["workflow_id"],
           ["workflow_id"],
           &Workflows.get_workflow_for_project(project_id, &1)
         ) do
      {:ok, workflow} -> {%{workflow: workflow}, []}
      {:error, entry} -> {%{}, [entry]}
    end
  end

  defp read_target(_project_id, _kind, _body), do: {%{}, []}

  defp reference(nil, _pointer, _get), do: {:ok, nil}

  defp reference(id, pointer, get) when is_binary(id) do
    with true <- uuid?(id),
         {:ok, record} <- get.(id) do
      {:ok, record}
    else
      _missing -> {:error, Errors.entry(pointer, Errors.not_visible())}
    end
  end

  defp reference(_id, pointer, _get),
    do: {:error, Errors.entry(pointer, {"is invalid", code: :type})}

  # A message's body: `content`, the editor's `context` and what to `attach`.
  # Answers the attributes, or the entries under `prefix`.
  defp read_message(project_id, body, prefix) do
    entries =
      content_entries(body["content"], prefix) ++
        context_entries(body["context"], prefix) ++
        attach_entries(project_id, body["attach"], prefix)

    case entries do
      [] ->
        {:ok,
         %{
           content: body["content"],
           meta: Conversations.message_meta(body["context"], body["attach"])
         }}

      entries when prefix == [] ->
        Errors.refuse(entries)

      entries ->
        {:error, entries}
    end
  end

  defp content_entries(content, prefix) when is_binary(content) do
    length = String.length(content)

    cond do
      String.trim(content) == "" ->
        [
          Errors.entry(
            prefix ++ ["content"],
            {"can't be blank", code: :required}
          )
        ]

      length > @max_content ->
        [
          Errors.entry(
            prefix ++ ["content"],
            {"should be at most %{count} character(s)",
             code: :too_long, count: @max_content}
          )
        ]

      true ->
        []
    end
  end

  defp content_entries(nil, prefix),
    do: [
      Errors.entry(prefix ++ ["content"], {"can't be blank", code: :required})
    ]

  defp content_entries(_content, prefix),
    do: [Errors.entry(prefix ++ ["content"], {"is invalid", code: :type})]

  defp context_entries(nil, _prefix), do: []

  defp context_entries(%{} = context, prefix) do
    for key <- ["name", "body", "adaptor"],
        value = context[key],
        not is_nil(value),
        not is_binary(value) do
      Errors.entry(prefix ++ ["context", key], {"is invalid", code: :type})
    end
  end

  defp context_entries(_context, prefix),
    do: [Errors.entry(prefix ++ ["context"], {"is invalid", code: :type})]

  defp attach_entries(_project_id, nil, _prefix), do: []

  defp attach_entries(project_id, %{} = attach, prefix) do
    flags =
      for key <- ["code", "logs", "io"],
          value = attach[key],
          not is_nil(value),
          not is_boolean(value) do
        Errors.entry(prefix ++ ["attach", key], {"is invalid", code: :type})
      end

    flags ++
      attached_record(
        project_id,
        attach,
        "run_id",
        prefix,
        &Conversations.run_in_project?/2
      ) ++
      attached_record(
        project_id,
        attach,
        "step_id",
        prefix,
        &Conversations.step_in_project?/2
      ) ++
      needs_record(attach, prefix)
  end

  defp attach_entries(_project_id, _attach, prefix),
    do: [Errors.entry(prefix ++ ["attach"], {"is invalid", code: :type})]

  defp attached_record(project_id, attach, key, prefix, in_project?) do
    case attach[key] do
      nil ->
        []

      id when is_binary(id) ->
        if uuid?(id) and in_project?.(project_id, id),
          do: [],
          else: [Errors.entry(prefix ++ ["attach", key], Errors.not_visible())]

      _other ->
        [Errors.entry(prefix ++ ["attach", key], {"is invalid", code: :type})]
    end
  end

  # Logs come from a run, input and output from a step.
  defp needs_record(attach, prefix) do
    [
      {"logs", "run_id"},
      {"io", "step_id"}
    ]
    |> Enum.flat_map(fn {flag, key} ->
      if attach[flag] == true and is_nil(attach[key]),
        do: [
          Errors.entry(
            prefix ++ ["attach", key],
            {"can't be blank", code: :required}
          )
        ],
        else: []
    end)
  end

  defp uuid?(value),
    do: is_binary(value) and Lightning.Validators.valid_uuid?(value)

  # Actions' own refusals.

  defp retryable(%{role: :user, status: :error}), do: :ok

  defp retryable(_message) do
    Errors.refuse([
      Errors.entry({:path, "message_id"}, {"has not failed", code: :not_allowed})
    ])
  end

  defp apply_suggestion(session, message, user) do
    case Conversations.apply_suggestion(session, message, user) do
      {:error, :not_applicable} ->
        Errors.refuse([
          Errors.entry(
            {:path, "message_id"},
            {"has no code to apply", code: :not_supported}
          )
        ])

      {:error, {:invalid_code, reason}} ->
        Errors.refuse([
          Errors.entry({:path, "message_id"}, {reason, code: :invalid})
        ])

      other ->
        other
    end
  end

  defp revert_change(change, user) do
    case Conversations.revert(change, user) do
      {:error, :already_reverted} ->
        Errors.refuse([
          Errors.entry(
            {:path, "applied_change_id"},
            {"has already been reverted", code: :unchanged}
          )
        ])

      other ->
        other
    end
  end

  defp check_quota(project_id) do
    Limiter.validate_quota(project_id)
  end
end
