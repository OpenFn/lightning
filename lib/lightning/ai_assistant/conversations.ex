defmodule Lightning.AiAssistant.Conversations do
  @moduledoc """
  The AI assistant's conversations as the API sees them: a project's sessions,
  their messages, and suggestions applied to a job and reverted.

  Every function here trusts its caller to have authorised the project. A
  session belongs to the project it names, or to the project of its workflow
  or job when it names none.
  """
  import Ecto.Query

  alias Lightning.AiAssistant
  alias Lightning.AiAssistant.AppliedChange
  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.AiAssistant.WorkflowSpec
  alias Lightning.Invocation.Step
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.Workflows
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Workflow

  @kinds %{"job_code" => "job_code", "workflow" => "workflow_template"}

  @doc "The API's name for a Lightning session type."
  @spec kind(String.t()) :: String.t()
  def kind("workflow_template"), do: "workflow"
  def kind(session_type), do: session_type

  @doc "The Lightning session type for an API kind, or `nil`."
  @spec session_type(String.t() | nil) :: String.t() | nil
  def session_type(kind), do: Map.get(@kinds, kind)

  @doc """
  The id of the project a session belongs to.
  """
  @spec project_id(Ecto.UUID.t()) :: {:ok, Ecto.UUID.t()} | {:error, :not_found}
  def project_id(session_id) do
    from(s in ChatSession,
      left_join: w in Workflow,
      on: w.id == s.workflow_id,
      left_join: j in Job,
      on: j.id == s.job_id,
      left_join: jw in Workflow,
      on: jw.id == j.workflow_id,
      where: s.id == ^session_id and not s.is_deleted,
      select: coalesce(s.project_id, coalesce(w.project_id, jw.project_id))
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      project_id -> {:ok, project_id}
    end
  end

  @doc """
  A session in a project, with its messages oldest first (cancelled ones left
  out).
  """
  @spec get_session(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, ChatSession.t()} | {:error, :not_found}
  def get_session(project_id, session_id) do
    with {:ok, ^project_id} <- project_id(session_id),
         {:ok, session} <- AiAssistant.get_session(session_id) do
      # A session that names no project belongs to its workflow's or job's,
      # which the caller was authorised on; it rides on the struct only.
      {:ok, with_message_count(%{session | project_id: project_id})}
    else
      _other -> {:error, :not_found}
    end
  end

  defp with_message_count(session),
    do: %{session | message_count: length(session.messages)}

  @doc """
  A page of a project's sessions, newest first by `updated_at`, each with its
  `message_count`. `filters` may name a `job_id` or a `workflow_id`.
  """
  @spec list_sessions(Ecto.UUID.t(), map(), keyword()) :: Scrivener.Page.t()
  def list_sessions(project_id, filters, page) do
    counts =
      from(m in ChatMessage,
        where: m.status != :cancelled,
        group_by: m.chat_session_id,
        select: %{chat_session_id: m.chat_session_id, count: count(m.id)}
      )

    from(s in ChatSession,
      left_join: w in Workflow,
      on: w.id == s.workflow_id,
      left_join: j in Job,
      on: j.id == s.job_id,
      left_join: jw in Workflow,
      on: jw.id == j.workflow_id,
      left_join: c in subquery(counts),
      on: c.chat_session_id == s.id,
      where:
        coalesce(s.project_id, coalesce(w.project_id, jw.project_id)) ==
          type(^project_id, Ecto.UUID) and not s.is_deleted,
      order_by: [desc: s.updated_at, desc: s.id],
      select_merge: %{message_count: coalesce(c.count, 0)}
    )
    |> filter_by(filters)
    |> Repo.paginate(page)
  end

  defp filter_by(query, %{job_id: job_id}) when is_binary(job_id),
    do: where(query, [s], s.job_id == ^job_id)

  defp filter_by(query, %{workflow_id: workflow_id}) when is_binary(workflow_id),
    do: where(query, [s], s.workflow_id == ^workflow_id)

  defp filter_by(query, _filters), do: query

  @doc """
  Starts a session in a project with its first message, which is saved
  `pending` and queued. `attrs` carries `kind`, `job` or `workflow` (already
  found in the project), `content` and `meta` (see `message_meta/1`).
  """
  @spec start_session(map(), Lightning.Accounts.User.t(), map()) ::
          {:ok, ChatSession.t()} | {:error, Ecto.Changeset.t()}
  def start_session(
        project,
        user,
        %{kind: "job_code", job: %Job{} = job} = attrs
      ) do
    job
    |> AiAssistant.create_session(user, attrs.content, meta: attrs.meta)
    |> reload(project.id)
  end

  def start_session(project, user, %{kind: "workflow"} = attrs) do
    project
    |> AiAssistant.create_workflow_session(
      nil,
      attrs[:workflow],
      user,
      attrs.content,
      meta: attrs.meta
    )
    |> reload(project.id)
  end

  defp reload({:ok, session}, project_id),
    do: get_session(project_id, session.id)

  defp reload(error, _project_id), do: error

  @doc """
  Saves a user message on a session and queues it. `meta` (from
  `message_meta/1`) replaces the session's attachments and editor context, as
  the web app's messages do. Answers the saved message.
  """
  @spec send_message(ChatSession.t(), Lightning.Accounts.User.t(), map()) ::
          {:ok, ChatMessage.t()}
          | {:error, :concurrent_edit | Ecto.Changeset.t()}
  def send_message(session, user, %{content: content, meta: meta}) do
    meta = Map.merge(Map.drop(session.meta || %{}, message_keys()), meta)

    case save_user_message(session, user, content, meta) do
      {:ok, saved} ->
        {:ok,
         saved.messages
         |> Enum.filter(&(&1.role == :user))
         |> Enum.max_by(& &1.inserted_at, DateTime)}

      error ->
        error
    end
  end

  # A session deleted after it was read fails the save: the message's insert
  # on its foreign key, or the update of the session. Either rolls back both.
  defp save_user_message(session, user, content, meta) do
    AiAssistant.save_message(
      session,
      %{role: :user, content: content, user: user},
      meta: meta
    )
  rescue
    Ecto.StaleEntryError ->
      {:error, :concurrent_edit}

    e in Ecto.ConstraintError ->
      if e.constraint == "ai_chat_messages_chat_session_id_fkey",
        do: {:error, :concurrent_edit},
        else: reraise(e, __STACKTRACE__)
  end

  defp message_keys,
    do: ["runtime_context", "message_options", "follow_run_id"]

  @doc """
  What a message's `context` and `attach` become in the session's `meta`.
  `attach` must already have been checked: `run_id` and `step_id` are in the
  session's project.
  """
  @spec message_meta(map() | nil, map() | nil) :: map()
  def message_meta(context, attach) do
    attach = attach || %{}

    %{}
    |> put_context(context)
    |> Map.put("message_options", %{
      "log" => attach["logs"] == true,
      "attach_io_data" => attach["io"] == true,
      "attach_code" => attach["code"] == true,
      "step_id" => attach["step_id"]
    })
    |> put_run(attach)
  end

  defp put_context(meta, %{} = context),
    do:
      Map.put(meta, "runtime_context", %{
        "job_name" => context["name"],
        "job_body" => context["body"],
        "job_adaptor" => context["adaptor"],
        "updated_at" => DateTime.to_iso8601(DateTime.utc_now())
      })

  defp put_context(meta, _none), do: meta

  defp put_run(meta, %{"run_id" => run_id}) when is_binary(run_id),
    do: Map.put(meta, "follow_run_id", run_id)

  defp put_run(meta, _attach), do: meta

  @doc "Whether a run is in a project."
  @spec run_in_project?(Ecto.UUID.t(), Ecto.UUID.t()) :: boolean()
  def run_in_project?(project_id, run_id) do
    from(r in Run,
      join: wo in assoc(r, :work_order),
      join: w in assoc(wo, :workflow),
      where: r.id == ^run_id and w.project_id == ^project_id
    )
    |> Repo.exists?()
  end

  @doc "Whether a step is in a project."
  @spec step_in_project?(Ecto.UUID.t(), Ecto.UUID.t()) :: boolean()
  def step_in_project?(project_id, step_id) do
    from(s in Step,
      join: j in assoc(s, :job),
      join: w in assoc(j, :workflow),
      where: s.id == ^step_id and w.project_id == ^project_id
    )
    |> Repo.exists?()
  end

  @doc "A message in a session."
  @spec get_message(ChatSession.t(), Ecto.UUID.t()) ::
          {:ok, ChatMessage.t()} | {:error, :not_found}
  def get_message(session, message_id) do
    case Enum.find(session.messages, &(&1.id == message_id)) do
      nil -> {:error, :not_found}
      message -> {:ok, message}
    end
  end

  @doc """
  Asks again with a failed user message: sets it back to `pending` and queues
  it. Only a user message whose answer failed can be retried.
  """
  @spec retry(ChatMessage.t()) ::
          {:ok, ChatMessage.t()}
          | {:error, :not_retryable | :concurrent_edit | Ecto.Changeset.t()}
  def retry(%ChatMessage{role: :user, status: :error} = message) do
    case AiAssistant.retry_message(message) do
      {:ok, {message, _oban_job}} -> {:ok, message}
      error -> error
    end
  rescue
    # The message was deleted after it was read.
    Ecto.StaleEntryError -> {:error, :concurrent_edit}
  end

  def retry(_message), do: {:error, :not_retryable}

  @doc """
  Applies an assistant message's suggested code, through
  `Lightning.Workflows.save_workflow/3`, so a snapshot is taken and anyone with
  the workflow open in the editor sees the change. In a `job_code` session the
  code is the job's new body. In a workflow session it is workflow YAML
  (`Lightning.AiAssistant.WorkflowSpec`), which replaces the session's workflow,
  or makes a new one in the project when the session has none, which the
  session then names. Records what it replaced, for `revert/2`.
  """
  @spec apply_suggestion(
          ChatSession.t(),
          ChatMessage.t(),
          Lightning.Accounts.User.t()
        ) ::
          {:ok, AppliedChange.t()}
          | {:error,
             :not_applicable
             | {:invalid_code, String.t()}
             | :concurrent_edit
             | :workflow_deleted
             | :snapshot_failed
             | Ecto.Changeset.t()}
  def apply_suggestion(
        %ChatSession{session_type: "job_code", job_id: job_id} = session,
        %ChatMessage{role: :assistant, code: code} = message,
        user
      )
      when is_binary(job_id) and is_binary(code) do
    with {:ok, job} <- fetch_job(job_id),
         {:ok, _workflow} <- set_job_body(job, code, user) do
      %AppliedChange{
        chat_session_id: session.id,
        chat_message_id: message.id,
        user_id: user.id,
        job_id: job.id,
        previous_body: job.body || "",
        applied_body: code
      }
      |> Repo.insert()
    end
  end

  def apply_suggestion(
        %ChatSession{session_type: "workflow_template"} = session,
        %ChatMessage{role: :assistant, code: code} = message,
        user
      )
      when is_binary(code) do
    change = %AppliedChange{
      chat_session_id: session.id,
      chat_message_id: message.id,
      user_id: user.id
    }

    case session.workflow_id && load_workflow(session.workflow_id) do
      nil when is_binary(session.workflow_id) ->
        {:error, :workflow_deleted}

      nil ->
        create_workflow(session, code, change, user)

      workflow ->
        replace_workflow(workflow, code, change, user)
    end
  end

  def apply_suggestion(_session, _message, _user),
    do: {:error, :not_applicable}

  defp create_workflow(session, code, change, user) do
    with {:ok, attrs} <- read_spec(code, nil),
         name =
           Workflows.unique_workflow_name(attrs["name"], session.project_id),
         {:ok, workflow} <-
           attrs
           |> Map.merge(%{"name" => name, "project_id" => session.project_id})
           |> Workflows.save_workflow(user) do
      session
      |> Ecto.Changeset.change(workflow_id: workflow.id)
      |> Repo.update!()

      Repo.insert(%{
        change
        | workflow_id: workflow.id,
          created_workflow: true,
          applied_lock_version: workflow.lock_version
      })
    end
  end

  defp replace_workflow(workflow, code, change, user) do
    previous = WorkflowSpec.state_of(workflow)

    with {:ok, attrs} <- read_spec(code, workflow),
         {:ok, saved} <-
           workflow
           |> Workflow.changeset(attrs)
           |> Workflows.save_workflow(user) do
      Repo.insert(%{
        change
        | workflow_id: workflow.id,
          previous_state: previous,
          applied_lock_version: saved.lock_version
      })
    end
  end

  defp read_spec(code, workflow) do
    case WorkflowSpec.to_attrs(code, workflow) do
      {:ok, attrs} -> {:ok, attrs}
      {:error, reason} -> {:error, {:invalid_code, reason}}
    end
  end

  defp load_workflow(workflow_id) do
    case Workflows.get_workflow(workflow_id, include: [:jobs, :edges, :triggers]) do
      %Workflow{deleted_at: nil} = workflow -> workflow
      _deleted_or_missing -> nil
    end
  end

  @doc "A change applied from a session."
  @spec get_applied_change(ChatSession.t(), Ecto.UUID.t()) ::
          {:ok, AppliedChange.t()} | {:error, :not_found}
  def get_applied_change(session, id) do
    from(a in AppliedChange,
      where: a.id == ^id and a.chat_session_id == ^session.id
    )
    |> Repo.fetch_one()
  end

  @doc """
  Reverts an applied change: puts the job's body or the workflow back as it was
  before, or deletes a workflow the suggestion made. Refused as
  `:concurrent_edit` when the job or workflow has changed since the change was
  applied, and as `:already_reverted` when it has been reverted.
  """
  @spec revert(AppliedChange.t(), Lightning.Accounts.User.t()) ::
          {:ok, AppliedChange.t()}
          | {:error, :already_reverted | :concurrent_edit | term()}
  def revert(%AppliedChange{reverted_at: %DateTime{}}, _user),
    do: {:error, :already_reverted}

  def revert(%AppliedChange{workflow_id: workflow_id} = change, user)
      when is_binary(workflow_id) do
    with %Workflow{} = workflow <- load_workflow(workflow_id),
         true <- workflow.lock_version == change.applied_lock_version,
         {:ok, _workflow} <- put_back(workflow, change, user) do
      mark_reverted(change)
    else
      {:error, _reason} = error -> error
      _changed_or_gone -> {:error, :concurrent_edit}
    end
  end

  def revert(%AppliedChange{} = change, user) do
    with {:ok, job} <- fetch_job(change.job_id),
         :ok <- unchanged_since(job, change),
         {:ok, _workflow} <- set_job_body(job, change.previous_body, user) do
      mark_reverted(change)
    end
  end

  defp put_back(workflow, %AppliedChange{created_workflow: true}, user),
    do: Workflows.mark_for_deletion(workflow, user)

  defp put_back(workflow, change, user) do
    workflow
    |> Workflow.changeset(change.previous_state)
    |> Workflows.save_workflow(user)
  end

  defp mark_reverted(change) do
    change
    |> Ecto.Changeset.change(reverted_at: DateTime.utc_now())
    |> Repo.update()
  end

  defp unchanged_since(%Job{body: body}, %AppliedChange{applied_body: body}),
    do: :ok

  defp unchanged_since(_job, _change), do: {:error, :concurrent_edit}

  defp fetch_job(job_id) do
    case Repo.get(Job, job_id) do
      nil -> {:error, :concurrent_edit}
      job -> {:ok, job}
    end
  end

  defp set_job_body(job, body, user) do
    case Workflows.get_workflow(job.workflow_id,
           include: [:jobs, :edges, :triggers]
         ) do
      nil ->
        {:error, :workflow_deleted}

      workflow ->
        jobs =
          Enum.map(workflow.jobs, fn
            %{id: id} when id == job.id -> %{"id" => id, "body" => body}
            %{id: id} -> %{"id" => id}
          end)

        workflow
        |> Workflow.changeset(%{"jobs" => jobs})
        |> Workflows.save_workflow(user)
    end
  end
end
