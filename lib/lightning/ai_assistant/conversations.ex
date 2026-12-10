defmodule Lightning.AiAssistant.Conversations do
  @moduledoc """
  The AI assistant's chats as the request and response API sees them: a chat
  belongs to a project, everyone in the project may read it, and each message
  carries what it asked to send to the assistant, so a retry sends the same.

  It does no authorisation. The API asks `Lightning.Policies.AiAssistant`
  first, through `LightningWeb.API.Target`.

  Two kinds of chat:

    * `job_code`, about one saved job, stored as a `job_code` session.
    * `workflow`, about a whole workflow or a new one, stored as Lightning's
      `workflow_template` session.

  What a message asks to send is kept on the message under `meta["request"]`:
  `context` (the job as it is in the editor) and `attach` (`code`, `logs`,
  `io`, `step_id`, `run_id`). Before a message is queued, the session's meta is
  set from it, since `Lightning.AiAssistant.MessageProcessor` reads the
  session's meta.
  """
  import Ecto.Query

  alias Ecto.Multi
  alias Lightning.AiAssistant
  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.AiAssistant.Limiter
  alias Lightning.Invocation
  alias Lightning.Jobs
  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Runs
  alias Lightning.Workflows
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow

  @kinds %{"job_code" => "job_code", "workflow" => "workflow_template"}

  @typedoc "What a message asks to send: `context` and `attach`."
  @type request :: %{optional(String.t()) => map()}

  @doc "The API's name for a session's kind."
  @spec kind(ChatSession.t()) :: String.t()
  def kind(%ChatSession{session_type: "workflow_template"}), do: "workflow"
  def kind(%ChatSession{}), do: "job_code"

  @doc "The kinds the API accepts."
  @spec kinds() :: [String.t()]
  def kinds, do: Map.keys(@kinds)

  @doc """
  A page of the project's sessions, newest first by `updated_at`, each with
  its `message_count`. `filter` is `%{job_id: id}` or `%{workflow_id: id}`.
  """
  @spec paginate_sessions(Ecto.UUID.t(), map(), map()) :: Scrivener.Page.t()
  def paginate_sessions(project_id, filter, page_params) do
    message_counts =
      from(m in ChatMessage,
        where: m.status != :cancelled,
        group_by: m.chat_session_id,
        select: %{chat_session_id: m.chat_session_id, count: count(m.id)}
      )

    from(s in ChatSession,
      as: :session,
      left_join: c in subquery(message_counts),
      on: c.chat_session_id == s.id,
      where: s.is_deleted == false,
      where: ^in_project(project_id),
      order_by: [desc: s.updated_at, desc: s.id],
      select: %{s | message_count: coalesce(c.count, 0)}
    )
    |> filter_sessions(filter)
    |> Repo.paginate(page_params)
  end

  defp filter_sessions(query, %{job_id: job_id}),
    do: where(query, [s], s.job_id == ^job_id)

  defp filter_sessions(query, %{workflow_id: workflow_id}),
    do:
      where(
        query,
        [s],
        s.workflow_id == ^workflow_id and s.session_type == "workflow_template"
      )

  # A session sits in a project through its own `project_id`, or through its
  # job's or workflow's.
  defp in_project(project_id) do
    dynamic(
      [session: s],
      s.project_id == ^project_id or
        s.workflow_id in subquery(
          from(w in Workflow, where: w.project_id == ^project_id, select: w.id)
        ) or
        s.job_id in subquery(
          from(j in Job,
            join: w in assoc(j, :workflow),
            where: w.project_id == ^project_id,
            select: j.id
          )
        )
    )
  end

  @doc """
  The id of the project the session `id` sits in, or `{:error, :not_found}`
  when no session has that id, it is deleted, or it sits in no project (a chat
  about a job never saved, which only its owner can open, in the app).
  """
  @spec get_project_id(Ecto.UUID.t()) ::
          {:ok, Ecto.UUID.t()} | {:error, :not_found}
  def get_project_id(id) do
    from(s in ChatSession,
      left_join: w in assoc(s, :workflow),
      left_join: j in assoc(s, :job),
      left_join: jw in assoc(j, :workflow),
      where: s.id == ^id and s.is_deleted == false,
      select: coalesce(s.project_id, coalesce(w.project_id, jw.project_id))
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      project_id -> {:ok, project_id}
    end
  end

  @doc """
  The session `id` in the project, with its messages oldest first, leaving out
  cancelled ones, or `{:error, :not_found}`.
  """
  @spec get_session_for_project(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, ChatSession.t()} | {:error, :not_found}
  def get_session_for_project(project_id, id) do
    case get_project_id(id) do
      {:ok, ^project_id} ->
        {:ok, session} = AiAssistant.get_session(id)
        {:ok, %{session | message_count: length(session.messages)}}

      _other ->
        {:error, :not_found}
    end
  end

  @doc """
  The project's job `id`, or the workflow `id`, for a new session, or
  `{:error, :not_found}`.
  """
  @spec get_job(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, Job.t()} | {:error, :not_found}
  def get_job(project_id, id), do: Jobs.get_job_for_project(project_id, id)

  @spec get_workflow(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, Workflow.t()} | {:error, :not_found}
  def get_workflow(project_id, id) do
    case Workflows.get_workflow(id) do
      %Workflow{project_id: ^project_id, deleted_at: nil} = workflow ->
        {:ok, workflow}

      _other ->
        {:error, :not_found}
    end
  end

  @doc """
  Whether a step or run with `id` sits in the project, for an attachment.
  """
  @spec step_in_project?(Ecto.UUID.t(), Ecto.UUID.t()) :: boolean()
  def step_in_project?(project_id, step_id),
    do: not is_nil(Invocation.get_step_with_dataclips(step_id, project_id))

  @spec run_in_project?(Ecto.UUID.t(), Ecto.UUID.t()) :: boolean()
  def run_in_project?(project_id, run_id),
    do: match?({:ok, _run}, Runs.get_for_project(project_id, run_id))

  @doc """
  Whether the project may spend another message, as
  `Lightning.AiAssistant.Limiter.validate_quota/1` answers.
  """
  @spec check_quota(Ecto.UUID.t()) ::
          :ok | Lightning.Extensions.UsageLimiting.error()
  def check_quota(project_id), do: Limiter.validate_quota(project_id)

  @doc """
  Starts a session in `project` about `job` (kind `job_code`) or `workflow`
  (kind `workflow`, which may be `nil` for a new workflow), with its first
  message queued.
  """
  @spec start_session(
          Project.t(),
          String.t(),
          Job.t() | nil,
          Workflow.t() | nil,
          Lightning.Accounts.User.t(),
          String.t(),
          request()
        ) :: {:ok, ChatSession.t()} | {:error, Ecto.Changeset.t()}
  def start_session(project, kind, job, workflow, user, content, request) do
    session_attrs = %{
      project_id: project.id,
      job_id: job && job.id,
      workflow_id: (workflow && workflow.id) || (job && job.workflow_id),
      session_type: Map.fetch!(@kinds, kind),
      user_id: user.id,
      title: AiAssistant.title_for(content),
      meta: session_meta(%{}, request, job)
    }

    Multi.new()
    |> Multi.insert(
      :session,
      ChatSession.changeset(%ChatSession{}, session_attrs)
    )
    |> Multi.run(:message, fn repo, %{session: session} ->
      insert_message(repo, session, user, content, request)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{session: session}} -> {:ok, reload(session)}
      {:error, _step, changeset, _changes} -> {:error, changeset}
    end
  end

  @doc """
  Saves a user message in `session` and queues it, with what it asks to send.
  """
  @spec send_message(
          ChatSession.t(),
          Lightning.Accounts.User.t(),
          String.t(),
          request()
        ) ::
          {:ok, ChatMessage.t()} | {:error, Ecto.Changeset.t()}
  def send_message(session, user, content, request) do
    job = session.job_id && Repo.get(Job, session.job_id)

    Multi.new()
    |> Multi.update(
      :session,
      ChatSession.meta_changeset(session, %{
        meta: session_meta(session.meta, request, job)
      })
    )
    |> Multi.run(:message, fn repo, %{session: session} ->
      insert_message(repo, session, user, content, request)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{message: message}} -> {:ok, message}
      {:error, _step, changeset, _changes} -> {:error, changeset}
    end
  end

  @doc """
  The message `id` in the session, or `{:error, :not_found}`.
  """
  @spec get_message(ChatSession.t(), Ecto.UUID.t()) ::
          {:ok, ChatMessage.t()} | {:error, :not_found}
  def get_message(session, id) do
    from(m in ChatMessage,
      where: m.id == ^id and m.chat_session_id == ^session.id,
      where: m.status != :cancelled
    )
    |> Repo.fetch_one()
  end

  @doc """
  Queues a failed user message again, with what it asked to send the first
  time. Anything else is `{:error, :not_retryable}`.
  """
  @spec retry_message(ChatSession.t(), ChatMessage.t()) ::
          {:ok, ChatMessage.t()} | {:error, :not_retryable | Ecto.Changeset.t()}
  def retry_message(session, %ChatMessage{role: :user, status: :error} = message) do
    request = get_in(message.meta || %{}, ["request"]) || %{}
    job = session.job_id && Repo.get(Job, session.job_id)

    with {:ok, _session} <-
           session
           |> ChatSession.meta_changeset(%{
             meta: session_meta(session.meta, request, job)
           })
           |> Repo.update(),
         {:ok, {message, _job}} <- AiAssistant.retry_message(message) do
      {:ok, message}
    end
  end

  def retry_message(_session, _message), do: {:error, :not_retryable}

  @doc """
  Applies the code an assistant message suggests to the session's job, saving
  the workflow as an editor would. The job's code before is kept on the
  message, so `revert_message/3` can put it back.

  Refuses with `{:error, :not_applicable}` for a message with no code, a
  session about no saved job, or a `workflow` session (Lightning's suggested
  workflows are YAML the server can't apply yet); `{:error, :already_applied}`;
  and `{:error, :being_edited}` while the workflow is open in the editor.
  """
  @spec apply_message(
          ChatSession.t(),
          ChatMessage.t(),
          Lightning.Accounts.User.t()
        ) ::
          {:ok, ChatMessage.t()} | {:error, term()}
  def apply_message(session, message, user) do
    with {:ok, job} <- applicable_job(session, message),
         :ok <- not_applied(message),
         :ok <- not_open(job.workflow),
         previous_body = job.body,
         {:ok, _workflow} <- save_job_body(job, message.code, user) do
      put_application(message, %{
        "job_id" => job.id,
        "previous_body" => previous_body,
        "applied_body" => message.code,
        "applied_at" => DateTime.utc_now(),
        "applied_by" => user.id,
        "reverted_at" => nil
      })
    end
  end

  @doc """
  Puts back the job's code from before `apply_message/3`. Refuses with
  `{:error, :not_applied}` when the message is not applied, and
  `{:error, :concurrent_edit}` when the job has changed since.
  """
  @spec revert_message(
          ChatSession.t(),
          ChatMessage.t(),
          Lightning.Accounts.User.t()
        ) ::
          {:ok, ChatMessage.t()} | {:error, term()}
  def revert_message(session, message, user) do
    with %{"applied_at" => applied_at, "reverted_at" => nil} = application
         when not is_nil(applied_at) <- application(message),
         {:ok, job} <- applicable_job(session, message),
         :ok <- unchanged_since(job, application),
         :ok <- not_open(job.workflow),
         {:ok, _workflow} <-
           save_job_body(job, application["previous_body"], user) do
      put_application(
        message,
        Map.put(application, "reverted_at", DateTime.utc_now())
      )
    else
      {:error, _reason} = error -> error
      _not_applied -> {:error, :not_applied}
    end
  end

  @doc "The message's application, if it was applied."
  @spec application(ChatMessage.t()) :: map() | nil
  def application(%ChatMessage{meta: meta}), do: (meta || %{})["application"]

  defp applicable_job(
         %ChatSession{session_type: "job_code", job_id: job_id},
         %ChatMessage{role: :assistant, code: code}
       )
       when is_binary(job_id) and is_binary(code) and code != "" do
    case Repo.get(Job, job_id) do
      nil -> {:error, :not_applicable}
      job -> {:ok, Repo.preload(job, :workflow)}
    end
  end

  defp applicable_job(_session, _message), do: {:error, :not_applicable}

  defp not_applied(message) do
    case application(message) do
      %{"applied_at" => applied, "reverted_at" => nil}
      when not is_nil(applied) ->
        {:error, :already_applied}

      _other ->
        :ok
    end
  end

  defp unchanged_since(job, %{"applied_body" => body}) do
    if job.body == body, do: :ok, else: {:error, :concurrent_edit}
  end

  defp not_open(workflow) do
    if Presence.has_any_presence?(workflow),
      do: {:error, :being_edited},
      else: :ok
  end

  defp save_job_body(job, body, user) do
    workflow = Repo.preload(job.workflow, [:jobs, :edges, :triggers])

    jobs =
      Enum.map(workflow.jobs, fn
        %Job{id: id} = other when id == job.id ->
          Job.changeset(other, %{body: body})

        other ->
          Ecto.Changeset.change(other)
      end)

    # The lock bumps `lock_version`, so the save takes a snapshot of its own,
    # as every save from the editor does.
    workflow
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.optimistic_lock(:lock_version)
    |> Ecto.Changeset.put_assoc(:jobs, jobs)
    |> Workflows.save_workflow(user)
  end

  defp put_application(message, application) do
    message
    |> Ecto.Changeset.change(
      meta: Map.put(message.meta || %{}, "application", application)
    )
    |> Repo.update()
  end

  defp insert_message(repo, session, user, content, request) do
    %ChatMessage{}
    |> ChatMessage.changeset(%{
      "role" => :user,
      "content" => content,
      "user" => user,
      "chat_session_id" => session.id,
      "job_id" => session.job_id,
      "meta" => message_meta(request)
    })
    |> repo.insert()
    |> case do
      {:ok, message} ->
        with {:ok, _job} <-
               Oban.insert(
                 Lightning.Oban,
                 AiAssistant.MessageProcessor.new(%{message_id: message.id})
               ),
             do: {:ok, message}

      error ->
        error
    end
  end

  defp message_meta(request) do
    attach = Map.get(request, "attach", %{})

    case attach["run_id"] do
      nil -> %{"request" => request}
      run_id -> %{"request" => request, "follow_run_id" => run_id}
    end
  end

  # What `MessageProcessor` reads from a session: `message_options`, the run
  # to take logs from (`follow_run_id`), and the job as it is in the editor
  # (`runtime_context`). Code not asked for is sent as empty.
  defp session_meta(meta, request, job) do
    attach = Map.get(request, "attach", %{})
    context = Map.get(request, "context") || %{}

    meta = meta || %{}

    meta
    |> Map.drop(["runtime_context", "follow_run_id", "message_options"])
    |> Map.put("message_options", %{
      "log" => attach["logs"] == true,
      "attach_io_data" => attach["io"] == true,
      "step_id" => if(attach["io"] == true, do: attach["step_id"]),
      "code" => attach["code"] == true
    })
    |> put_unless_nil(
      "follow_run_id",
      if(attach["logs"] == true or attach["io"] == true, do: attach["run_id"])
    )
    |> put_unless_nil("runtime_context", runtime_context(job, context, attach))
  end

  defp runtime_context(nil, _context, _attach), do: nil

  defp runtime_context(job, context, attach) do
    %{
      "job_body" =>
        if(attach["code"] == true, do: context["body"] || job.body, else: ""),
      "job_adaptor" => context["adaptor"] || job.adaptor,
      "job_name" => context["name"] || job.name
    }
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp reload(session) do
    {:ok, session} = AiAssistant.get_session(session.id)
    %{session | message_count: length(session.messages)}
  end
end
