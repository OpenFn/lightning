defmodule Lightning.AiAssistant.Sessions do
  @moduledoc """
  The AI assistant's sessions as the API addresses them: by project, by id
  with the project they sit in, and the writes the API makes on them.

  It builds on `Lightning.AiAssistant`, which saves messages and queues them
  for `Lightning.AiAssistant.MessageProcessor`. Nothing here authorises; the
  API asks `Lightning.Policies.AiSessions` first.

  The API's `kind` is `job_code` or `workflow`. Lightning stores a `workflow`
  session as `session_type: "workflow_template"`.
  """
  import Ecto.Query

  alias Ecto.Multi
  alias Lightning.Accounts.User
  alias Lightning.AiAssistant
  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.Invocation.Step
  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Workflow

  @kinds %{"job_code" => "job_code", "workflow" => "workflow_template"}

  @doc "The API's `kind` for a stored `session_type`."
  @spec kind(ChatSession.t()) :: String.t()
  def kind(%ChatSession{session_type: "workflow_template"}), do: "workflow"
  def kind(%ChatSession{session_type: type}), do: type

  @doc """
  The project a session sits in: its own `project_id`, or else that of its
  workflow, or of its job's workflow.
  """
  @spec project_id(Ecto.UUID.t()) :: {:ok, Ecto.UUID.t()} | {:error, :not_found}
  def project_id(id) do
    from(s in ChatSession,
      left_join: w in Workflow,
      on: w.id == s.workflow_id,
      left_join: j in Job,
      on: j.id == s.job_id,
      left_join: jw in Workflow,
      on: jw.id == j.workflow_id,
      where: s.id == ^id and not s.is_deleted,
      select:
        type(
          coalesce(s.project_id, coalesce(w.project_id, jw.project_id)),
          Ecto.UUID
        )
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      project_id -> {:ok, project_id}
    end
  end

  @doc """
  The session `id` names in project `project_id`, with its messages oldest
  first, leaving out cancelled ones.
  """
  @spec get_for_project(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, ChatSession.t()} | {:error, :not_found}
  def get_for_project(project_id, id) do
    with {:ok, ^project_id} <- project_id(id),
         {:ok, session} <- AiAssistant.get_session(id) do
      {:ok, session}
    else
      _missing -> {:error, :not_found}
    end
  end

  @doc """
  A message of `session` by id.
  """
  @spec get_message(ChatSession.t(), Ecto.UUID.t()) ::
          {:ok, ChatMessage.t()} | {:error, :not_found}
  def get_message(%ChatSession{id: session_id}, message_id) do
    from(m in ChatMessage,
      where: m.id == ^message_id and m.chat_session_id == ^session_id
    )
    |> Repo.fetch_one()
  end

  @doc """
  A page of a project's sessions about one job (`job_id`) or one workflow
  (`workflow_id`), newest first by `updated_at`, each with its
  `message_count`. A job or workflow outside the project lists nothing.
  """
  @spec paginate_for_project(Project.t(), map(), keyword()) :: Scrivener.Page.t()
  def paginate_for_project(%Project{id: project_id}, filter, page) do
    from(s in ChatSession,
      left_join: w in Workflow,
      on: w.id == s.workflow_id,
      left_join: j in Job,
      on: j.id == s.job_id,
      left_join: jw in Workflow,
      on: jw.id == j.workflow_id,
      where: not s.is_deleted,
      where:
        coalesce(s.project_id, coalesce(w.project_id, jw.project_id)) ==
          type(^project_id, Ecto.UUID),
      order_by: [desc: s.updated_at, desc: s.id],
      select: %{
        s
        | message_count:
            fragment(
              "(SELECT count(*) FROM ai_chat_messages m WHERE m.chat_session_id = ? AND m.status != 'cancelled')::integer",
              s.id
            )
      }
    )
    |> filter_by(filter)
    |> Repo.paginate(page)
  end

  defp filter_by(query, %{job_id: job_id}),
    do: where(query, [s], s.job_id == ^job_id)

  defp filter_by(query, %{workflow_id: workflow_id}),
    do: where(query, [s], s.workflow_id == ^workflow_id)

  @doc """
  Starts a session in `project` with its first message, saved `pending` and
  queued for the assistant.

  `attrs` holds `kind`, `job_id` (a `job_code` session, required) or
  `workflow_id` (a `workflow` session, optional: none designs a new workflow),
  and the message's `content`, `context` and `attach` as `send_message/3`
  takes them. A job or workflow outside the project is a `not_found` error
  on its key.
  """
  @spec create(Project.t(), User.t(), Ecto.Changeset.t()) ::
          {:ok, ChatSession.t()} | {:error, Ecto.Changeset.t()}
  def create(%Project{} = project, %User{} = user, %Ecto.Changeset{} = changeset) do
    with {:ok, attrs} <- Ecto.Changeset.apply_action(changeset, :insert) do
      message = message_attrs(user, attrs)

      result =
        case attrs.kind do
          "job_code" ->
            AiAssistant.create_session(attrs.job, user, attrs.content,
              meta: message.session_meta
            )

          "workflow" ->
            AiAssistant.create_workflow_session(
              project,
              nil,
              attrs[:workflow],
              user,
              attrs.content,
              meta: message.session_meta
            )
        end

      case result do
        {:ok, session} -> stamp_first_message(session, message.message_meta)
        error -> vanished(error)
      end
    end
  end

  # `create_session/4` and `create_workflow_session/6` take session meta but
  # not message meta, so the first message's attachments are written onto it
  # after, for a retry to send again.
  defp stamp_first_message(session, message_meta) do
    case session.messages do
      [%ChatMessage{} = first | _] ->
        {:ok, first} =
          first
          |> Ecto.Changeset.change(
            meta: Map.merge(first.meta || %{}, message_meta)
          )
          |> Repo.update()

        {:ok, %{session | messages: [first | tl(session.messages)]}}

      _none ->
        {:ok, session}
    end
  end

  @create_types %{
    kind: :string,
    job_id: Ecto.UUID,
    workflow_id: Ecto.UUID,
    content: :string,
    context: :map,
    attach: :map
  }

  @doc "Checks the body of a new session; see `create/3`."
  @spec cast_create(Project.t(), map()) :: Ecto.Changeset.t()
  def cast_create(project, attrs) do
    types = Map.merge(@create_types, %{job: :any, workflow: :any})

    {%{}, types}
    |> Ecto.Changeset.cast(attrs, Map.keys(@create_types))
    |> Ecto.Changeset.validate_required([:kind])
    |> Ecto.Changeset.validate_inclusion(:kind, Map.keys(@kinds),
      message: "must be job_code or workflow"
    )
    |> validate_target(project)
    |> validate_message(project)
  end

  defp validate_target(changeset, project) do
    case Ecto.Changeset.get_field(changeset, :kind) do
      "job_code" ->
        changeset
        |> Ecto.Changeset.validate_required([:job_id])
        |> put_found(:job_id, :job, fn id ->
          Lightning.Jobs.get_job_for_project(project.id, id)
        end)

      "workflow" ->
        put_found(changeset, :workflow_id, :workflow, fn id ->
          Workflows.get_workflow_for_project(project.id, id)
        end)

      _other ->
        changeset
    end
  end

  defp put_found(changeset, key, as, get) do
    case Ecto.Changeset.get_change(changeset, key) do
      nil ->
        changeset

      id ->
        case get.(id) do
          {:ok, record} ->
            Ecto.Changeset.put_change(changeset, as, record)

          _missing ->
            Ecto.Changeset.add_error(changeset, key, "does not exist",
              code: :not_found
            )
        end
    end
  end

  @doc """
  Sends a message in `session`, saved `pending` and queued for the assistant.

  `attrs`:

    * `content` - required, 1 to 10,000 characters.
    * `context` - the job as it is in the editor, saved or not: `name`,
      `body` and `adaptor`. Left out, the assistant uses the saved job.
    * `attach` - `logs` and `io` (each `false` unless set), with the
      `run_id` or `step_id` they come from, which must be in the session's
      project. `code` is accepted; the job's code is always sent today.

  The attachments go on the message's meta, so a retry sends them again, and
  on the session's meta, where the processor reads them.
  """
  @spec send_message(ChatSession.t(), User.t(), Ecto.Changeset.t()) ::
          {:ok, ChatMessage.t()} | {:error, Ecto.Changeset.t()}
  def send_message(%ChatSession{} = session, %User{} = user, changeset) do
    with {:ok, attrs} <- Ecto.Changeset.apply_action(changeset, :insert) do
      message = message_attrs(user, attrs)

      message_attrs =
        %{
          role: :user,
          content: attrs.content,
          user: user,
          meta: message.message_meta
        }
        |> put_job(session)

      session
      |> Repo.preload(:messages)
      |> AiAssistant.save_message(message_attrs, meta: message.session_meta)
      |> case do
        {:ok, saved} -> {:ok, newest_user_message(saved, user)}
        error -> vanished(error)
      end
    end
  rescue
    # The session was deleted by another request after it was read.
    Ecto.StaleEntryError -> {:error, :concurrent_edit}
  end

  defp put_job(attrs, %ChatSession{job_id: job_id}) when is_binary(job_id) do
    case Repo.get(Job, job_id) do
      nil -> attrs
      job -> Map.put(attrs, :job, job)
    end
  end

  defp put_job(attrs, _session), do: attrs

  defp newest_user_message(session, user) do
    session.messages
    |> Enum.filter(&(&1.role == :user and &1.user_id == user.id))
    |> Enum.max_by(& &1.inserted_at, DateTime, fn -> nil end)
  end

  @send_types %{content: :string, context: :map, attach: :map}

  @doc "Checks the body of a message for a session in `project_id`."
  @spec cast_message(Ecto.UUID.t(), map()) :: Ecto.Changeset.t()
  def cast_message(project_id, attrs) do
    {%{}, @send_types}
    |> Ecto.Changeset.cast(attrs, Map.keys(@send_types))
    |> validate_message(%Project{id: project_id})
  end

  defp validate_message(changeset, project) do
    changeset
    |> Ecto.Changeset.validate_required([:content])
    |> Ecto.Changeset.validate_length(:content, min: 1, max: 10_000)
    |> validate_context()
    |> validate_attach(project)
  end

  defp validate_context(changeset) do
    case Ecto.Changeset.get_change(changeset, :context) do
      nil ->
        changeset

      context ->
        if Enum.all?(Map.take(context, ~w(name body adaptor)), fn {_k, v} ->
             is_binary(v) or is_nil(v)
           end) and Enum.all?(Map.keys(context), &(&1 in ~w(name body adaptor))),
           do: changeset,
           else:
             Ecto.Changeset.add_error(
               changeset,
               :context,
               "may hold only name, body and adaptor, each a string",
               code: :invalid
             )
    end
  end

  defp validate_attach(changeset, project) do
    attach = Ecto.Changeset.get_change(changeset, :attach) || %{}
    known = ~w(code logs io run_id step_id)

    cond do
      not Enum.all?(Map.keys(attach), &(&1 in known)) ->
        Ecto.Changeset.add_error(
          changeset,
          :attach,
          "may hold only code, logs, io, run_id and step_id",
          code: :invalid
        )

      not Enum.all?(Map.take(attach, ~w(code logs io)), fn {_k, v} ->
        is_boolean(v)
      end) ->
        Ecto.Changeset.add_error(
          changeset,
          :attach,
          "code, logs and io must be true or false",
          code: :invalid
        )

      true ->
        changeset
        |> check_source(attach, "run_id", &run_in_project?(project.id, &1))
        |> check_source(attach, "step_id", &step_in_project?(project.id, &1))
        |> require_source(attach)
    end
  end

  defp check_source(changeset, attach, key, in_project?) do
    case attach[key] do
      nil ->
        changeset

      id ->
        if is_binary(id) and Lightning.Validators.valid_uuid?(id) and
             in_project?.(id),
           do: changeset,
           else:
             Ecto.Changeset.add_error(
               changeset,
               :attach,
               "names a #{String.trim_trailing(key, "_id")} not in this project",
               code: :not_found
             )
    end
  end

  defp require_source(changeset, attach) do
    wants = attach["logs"] == true or attach["io"] == true
    has = attach["run_id"] != nil or attach["step_id"] != nil

    if wants and not has,
      do:
        Ecto.Changeset.add_error(
          changeset,
          :attach,
          "needs a run_id or step_id to attach logs or io",
          code: :required
        ),
      else: changeset
  end

  defp run_in_project?(project_id, run_id),
    do: match?({:ok, _run}, Lightning.Runs.get_for_project(project_id, run_id))

  defp step_in_project?(project_id, step_id) do
    from(s in Step,
      join: j in Job,
      on: j.id == s.job_id,
      join: w in Workflow,
      on: w.id == j.workflow_id,
      where: s.id == ^step_id and w.project_id == ^project_id
    )
    |> Repo.exists?()
  end

  defp run_for_step(step_id) do
    from(rs in "run_steps",
      where: rs.step_id == type(^step_id, Ecto.UUID),
      select: type(rs.run_id, Ecto.UUID),
      limit: 1
    )
    |> Repo.one()
  end

  # The session meta the processor reads (`message_options`, `runtime_context`)
  # and the message meta a retry restores it from.
  defp message_attrs(_user, attrs) do
    attach = attrs[:attach] || %{}
    step_id = attach["step_id"]
    run_id = attach["run_id"] || (step_id && run_for_step(step_id))

    options = %{
      "log" => attach["logs"] == true,
      "attach_io_data" => attach["io"] == true,
      "step_id" => step_id
    }

    session_meta =
      %{"message_options" => options}
      |> put_present("follow_run_id", run_id)
      |> put_context(attrs[:context])

    message_meta =
      %{"message_options" => options}
      |> put_present("follow_run_id", run_id)
      |> put_present("runtime_context", session_meta["runtime_context"])

    %{session_meta: session_meta, message_meta: message_meta}
  end

  defp put_context(meta, nil), do: meta

  defp put_context(meta, context),
    do:
      Map.put(meta, "runtime_context", %{
        "job_body" => context["body"],
        "job_adaptor" => context["adaptor"],
        "job_name" => context["name"],
        "updated_at" => DateTime.utc_now() |> DateTime.to_iso8601()
      })

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  @doc """
  Asks the assistant again with a failed message: a user message whose status
  is `error`. It is set back to `pending` and queued, with the attachments and
  editor context it was first sent with put back on the session.
  """
  @spec retry(ChatSession.t(), ChatMessage.t()) ::
          {:ok, ChatMessage.t()} | {:error, :not_retryable | Ecto.Changeset.t()}
  def retry(
        %ChatSession{} = session,
        %ChatMessage{role: :user, status: :error} = message
      ) do
    restored =
      Map.take(message.meta || %{}, [
        "message_options",
        "follow_run_id",
        "runtime_context"
      ])

    Multi.new()
    |> Multi.update(
      :session,
      Ecto.Changeset.change(session,
        meta: Map.merge(session.meta || %{}, restored)
      )
    )
    |> Multi.run(:retry, fn _repo, _changes ->
      AiAssistant.retry_message(message)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{retry: {message, _job}}} -> {:ok, message}
      {:error, _step, reason, _changes} -> vanished({:error, reason})
    end
  rescue
    # The message was deleted by another request after it was read.
    Ecto.StaleEntryError -> {:error, :concurrent_edit}
  end

  def retry(_session, _message), do: {:error, :not_retryable}

  # A row the write points at (the project, session, job or workflow) was
  # deleted by another request after it was read.
  defp vanished({:error, %Ecto.Changeset{errors: errors}} = error) do
    if Enum.any?(errors, fn {_key, {_msg, opts}} ->
         opts[:constraint] == :foreign
       end),
       do: {:error, :concurrent_edit},
       else: error
  end

  defp vanished(error), do: error

  @doc """
  Writes a reply's suggested code onto the job of a `job_code` session, as a
  workflow save by `user`, so the workflow gets a new snapshot and anyone with
  it open in the editor sees the change. The job's body before the change is
  kept on the message, for `revert/3`.

  Answers `{:ok, :unchanged, message}` when the message is already applied and
  the job still holds its code. Refuses a message with no code
  (`:nothing_to_apply`), a `workflow` session or one whose job isn't saved
  (`:not_supported`), and a job deleted since (`:not_found`).
  """
  @spec apply(ChatSession.t(), ChatMessage.t(), User.t()) ::
          {:ok, :applied | :unchanged, ChatMessage.t()}
          | {:error, :nothing_to_apply | :not_supported | :not_found | term()}
  def apply(session, message, user) do
    with :ok <- applicable(message),
         {:ok, job} <- session_job(session) do
      application = (message.meta || %{})["application"]

      if application && job.body == message.code do
        {:ok, :unchanged, message}
      else
        with {:ok, _workflow} <- write_body(job, job.body, message.code, user) do
          record_application(message, %{
            "job_id" => job.id,
            "previous_body" => job.body,
            "applied_by" => user.id,
            "applied_at" => DateTime.utc_now() |> DateTime.to_iso8601()
          })
          |> then(fn {:ok, message} -> {:ok, :applied, message} end)
        end
      end
    end
  end

  @doc """
  Reverts an applied message: puts back the job's body from before it, as a
  workflow save by `user`. A message never applied, or already reverted, is
  `:not_found`. A job whose body was changed since it was applied is
  `:concurrent_edit`, and keeps the newer body.
  """
  @spec revert(ChatSession.t(), ChatMessage.t(), User.t()) ::
          {:ok, ChatMessage.t()} | {:error, term()}
  def revert(session, message, user) do
    with %{"previous_body" => previous} <- (message.meta || %{})["application"],
         {:ok, job} <- session_job(session) do
      if job.body == message.code do
        with {:ok, _workflow} <- write_body(job, message.code, previous, user) do
          record_application(message, nil)
        end
      else
        {:error, :concurrent_edit}
      end
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp applicable(%ChatMessage{role: :assistant, code: code})
       when is_binary(code) and code != "",
       do: :ok

  defp applicable(_message), do: {:error, :nothing_to_apply}

  defp session_job(%ChatSession{session_type: "job_code", job_id: job_id})
       when is_binary(job_id) do
    case Repo.get(Job, job_id) do
      nil -> {:error, :not_found}
      job -> {:ok, job}
    end
  end

  defp session_job(_session), do: {:error, :not_supported}

  # The job must still hold `expected` when the workflow is read for the save,
  # and the save's lock on the workflow catches a change after that, so a
  # write never lands over another request's.
  defp write_body(%Job{} = job, expected, body, user) do
    workflow =
      Workflows.get_workflow(job.workflow_id,
        include: [:jobs, :triggers, :edges]
      )

    current = workflow && Enum.find(workflow.jobs, &(&1.id == job.id))

    cond do
      is_nil(current) ->
        {:error, :not_found}

      current.body != expected ->
        {:error, :concurrent_edit}

      true ->
        jobs =
          Enum.map(workflow.jobs, fn
            %Job{id: id} when id == job.id -> %{"id" => id, "body" => body}
            other -> %{"id" => other.id}
          end)

        workflow
        |> Workflows.change_workflow(%{"jobs" => jobs})
        |> Workflows.save_workflow(user)
    end
  end

  defp record_application(message, application) do
    meta =
      if application,
        do: Map.put(message.meta || %{}, "application", application),
        else: Map.delete(message.meta || %{}, "application")

    message
    |> Ecto.Changeset.change(meta: meta)
    |> Repo.update()
  end
end
