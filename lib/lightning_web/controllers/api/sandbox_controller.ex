defmodule LightningWeb.API.SandboxController do
  @moduledoc """
  Sandboxes: projects with a parent, made by copying the parent.

    * `GET /api/projects/:project_id/sandboxes` lists the project's direct,
      live sandboxes the caller may list. Paged.
    * `PUT /api/projects/:project_id/sandboxes/:id` creates a sandbox of the
      project under `:id`. A sandbox of this project that already has the id
      answers 200 unchanged.
    * `PATCH /api/projects/:project_id/sandboxes/:id` changes a sandbox's
      `name` and `color`.
    * `POST /api/projects/:project_id/sandboxes/:id/merge_previews` says what
      a merge would do, writing nothing.
    * `POST /api/projects/:project_id/sandboxes/:id/merges` merges the sandbox
      into its parent, or another project in its workspace, and schedules the
      sandbox for deletion.
    * `DELETE /api/projects/:id` schedules a project or sandbox for deletion,
      and `DELETE /api/projects/:id/scheduled_deletion` cancels that.

  Permission is `Lightning.Policies.Sandboxes`, asked through
  `LightningWeb.API.Target`, so a caller without it hears 403 `forbidden`
  whether or not the sandbox exists.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Policies.Permissions
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectLimiter
  alias Lightning.Projects.Sandboxes
  alias Lightning.Scope
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug :put_view, ProjectJSON

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action == :index

  plug AuthorizeAction,
       {:sandboxes, :provision_sandbox}
       when action == :create

  plug AuthorizeAction,
       {:sandboxes, :update_sandbox}
       when action == :update

  plug AuthorizeAction,
       {:sandboxes, :merge_sandbox}
       when action in [:preview, :merge]

  plug AuthorizeAction, {:sandboxes, :delete} when action == :delete
  plug AuthorizeAction, {:sandboxes, :restore} when action == :restore

  plug AuthorizeAction,
       {:sandboxes, :promote_sandbox}
       when action == :promote

  plug AuthorizeAction,
       {:sandboxes, :choose_environment}
       when action == :set_environment

  @color ~r/\A#[0-9a-fA-F]{6}\z/

  @create_types %{
    name: :string,
    color: :string,
    env: :string,
    dataclip_ids: {:array, Ecto.UUID}
  }

  @merge_types %{
    target_project_id: Ecto.UUID,
    workflow_ids: {:array, Ecto.UUID},
    deleted_target_workflow_ids: {:array, Ecto.UUID},
    credential_ids: {:array, Ecto.UUID},
    collection_names: {:array, :string}
  }

  @doc "Lists the project's live, direct sandboxes the caller may list."
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page =
        Projects.paginate_sandboxes_for(
          conn.assigns.scope,
          project.id,
          Filters.page(params)
        )

      render(conn, "index.json", page: page, filters: %{}, conn: conn)
    end
  end

  @doc """
  Creates a sandbox of the path's project under the path's id, copying the
  project's workflows (triggers off), channels, chosen named dataclips,
  credential links, collaborators and settings, with its collections empty.
  """
  def create(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, parent} <- parent(conn, {:sandboxes, :provision_sandbox}),
         {:ok, id} <- Request.id(Request.param(conn, "id")) do
      case Projects.get_project(id) do
        nil ->
          provision(conn, scope, parent, id)

        %Project{parent_id: parent_id} = sandbox when parent_id == parent.id ->
          render_project(conn, sandbox)

        %Project{} ->
          {:error, :id_taken}
      end
    end
  end

  defp provision(conn, scope, parent, id) do
    with {:ok, body} <-
           Request.document(conn, "projects",
             id: id,
             attributes: Map.keys(@create_types)
           ),
         changeset =
           {%{}, @create_types}
           |> cast(body.attributes, Map.keys(@create_types))
           |> validate_required([:name])
           |> validate_format(:color, @color,
             message: "is not a hex colour such as #336699",
             code: :format
           ),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ),
         :ok <- ProjectLimiter.limit_new_sandbox(parent.id) do
      attrs =
        changeset
        |> apply_changes()
        |> Map.put(:id, id)

      case Sandboxes.provision(parent, scope.actor, attrs) do
        {:ok, sandbox} ->
          conn
          |> put_status(:created)
          |> put_resp_header("location", ~p"/api/projects/#{sandbox}")
          |> render_project(sandbox)

        {:error, :nesting_too_deep} ->
          Errors.refuse([
            Errors.entry(
              {:path, "project_id"},
              {"is at the instance's deepest sandbox nesting",
               code: :not_allowed}
            )
          ])

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, Errors.problem(changeset, %{}, under: body.attributes_under)}
      end
    end
  end

  @doc "Changes a sandbox's name and colour."
  def update(conn, _params) do
    with {:ok, sandbox} <- sandbox(conn, {:sandboxes, :update_sandbox}),
         {:ok, body} <-
           Request.document(conn, "projects",
             id: sandbox.id,
             attributes: [:name, :color]
           ),
         changeset =
           {%{}, %{name: :string, color: :string}}
           |> cast(body.attributes, [:name, :color])
           |> validate_format(:color, @color,
             message: "is not a hex colour such as #336699",
             code: :format
           ),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ) do
      case Sandboxes.update_sandbox(
             sandbox,
             conn.assigns.scope.actor,
             changeset.changes
           ) do
        {:ok, sandbox} ->
          render_project(conn, sandbox)

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, Errors.problem(changeset, %{}, under: body.attributes_under)}

        {:error, :unauthorized} ->
          {:error, :forbidden}
      end
    end
  end

  @doc """
  What merging the sandbox into the target would do: each workflow's change,
  whether the target's copy moved on since the sandbox was made, and the
  credentials and collections the target would gain.
  """
  def preview(conn, _params) do
    with {:ok, sandbox, target, _opts} <- merge_request(conn) do
      json(conn, %{data: Sandboxes.merge_preview(sandbox, target)})
    end
  end

  @doc """
  Merges the sandbox into the target, then schedules the sandbox for deletion.
  """
  def merge(conn, _params) do
    with {:ok, sandbox, target, opts} <- merge_request(conn) do
      case Sandboxes.merge_and_retire(
             sandbox,
             target,
             conn.assigns.scope.actor,
             opts
           ) do
        {:ok, target, scheduled?} ->
          conn
          |> put_status(:created)
          |> put_resp_header("x-sandbox-scheduled-for-deletion", "#{scheduled?}")
          |> render_project(target)

        {:error, %Lightning.Extensions.Message{} = message} ->
          {:error, :exceeds_limit, message}

        {:error, :merge_failed} ->
          {:error, :concurrent_edit}
      end
    end
  end

  @doc """
  Creates a promotion request: everything the sandbox changes against its
  parent, merged into the parent as a new version, including the workflows
  the sandbox removed. Open to an editor of the sandbox who is also an editor
  of the parent. The sandbox stays live. Takes no body.
  """
  def promote(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, sandbox} <- sandbox(conn, {:sandboxes, :promote_sandbox}),
         :ok <- Request.check_object(conn.body_params),
         :ok <- Errors.refuse(unknown_keys(conn.body_params, [])),
         {:ok, parent_scope} <- Scope.fetch(scope, sandbox.parent_id),
         :ok <-
           Permissions.permit(
             :sandboxes,
             :merge_sandbox,
             parent_scope,
             parent_scope.project
           ) do
      case Sandboxes.promote(sandbox, scope.actor) do
        {:ok, parent, changes} ->
          conn
          |> put_status(:created)
          |> json(%{
            data: %{
              type: "promotion-requests",
              attributes: %{
                source_project_id: sandbox.id,
                target_project_id: parent.id,
                changes: changes
              }
            }
          })

        {:error, :unchanged} ->
          Errors.refuse([
            Errors.entry(
              {:path, "id"},
              {"changes nothing against its parent", code: :unchanged}
            )
          ])

        {:error, %Lightning.Extensions.Message{} = message} ->
          {:error, :exceeds_limit, message}

        {:error, :merge_failed} ->
          {:error, :concurrent_edit}
      end
    end
  end

  @doc "Schedules a project, or a sandbox and its own sandboxes, for deletion."
  def delete(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "id"),
             {:sandboxes, :delete}
           ) do
      result =
        if Project.sandbox?(project),
          do: Sandboxes.schedule_sandbox_deletion(project, scope.actor),
          else: Projects.schedule_project_deletion(project)

      case result do
        {:ok, _project} -> send_resp(conn, :no_content, "")
        {:error, :unauthorized} -> {:error, :forbidden}
        {:error, _reason, _message} = limited -> limited
        {:error, %Ecto.Changeset{}} = error -> error
      end
    end
  end

  @doc "Cancels a project's or sandbox's scheduled deletion."
  def restore(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "id"),
             {:sandboxes, :restore}
           ),
         :ok <- scheduled(project) do
      result =
        if Project.sandbox?(project),
          do: Sandboxes.cancel_scheduled_sandbox_deletion(project, scope.actor),
          else: Projects.cancel_scheduled_deletion(project.id)

      case result do
        {:ok, project} -> render_project(conn, project)
        {:error, :unauthorized} -> {:error, :forbidden}
        {:error, _reason, _message} = limited -> limited
      end
    end
  end

  @doc """
  Sets the environment a sandbox's runs resolve credentials in. Takes
  `{"env": "staging"}`. Open to the sandbox's editors and above; a root
  project always runs in `main`, so it is refused here.
  """
  def set_environment(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "id"),
             {:sandboxes, :choose_environment}
           ),
         {:ok, body} <-
           Request.document(conn, "projects", id: sandbox.id, attributes: [:env]),
         changeset =
           {%{}, %{env: :string}}
           |> cast(body.attributes, [:env])
           |> validate_required([:env]),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ) do
      case Sandboxes.set_environment(
             sandbox,
             scope.actor,
             get_field(changeset, :env)
           ) do
        {:ok, sandbox} ->
          render_project(conn, sandbox)

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, Errors.problem(changeset, %{}, under: body.attributes_under)}
      end
    end
  end

  defp scheduled(%Project{scheduled_deletion: nil}), do: {:error, :not_found}
  defp scheduled(%Project{}), do: :ok

  # The path's project, once the caller may apply `permission` to it.
  defp parent(conn, permission),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        permission
      )

  # The sandbox under the path's project, once the caller may apply
  # `permission` to the sandbox itself: its own admins need no role on the
  # parent. When the path names no such sandbox, only a caller who may open
  # the parent learns that (404, or 400 for a malformed id); anyone else hears
  # 403 as for one they may not touch.
  defp sandbox(conn, permission) do
    {_location, parent_id} = Request.param(conn, "project_id")
    id_param = Request.param(conn, "id")

    with {:ok, id} <- Ecto.UUID.cast(elem(id_param, 1)),
         {:ok, parent_id} <- Ecto.UUID.cast(parent_id),
         %Project{parent_id: ^parent_id} <- Projects.get_project(id) do
      Target.project(conn.assigns.scope, id_param, permission)
    else
      _missing ->
        with {:ok, _parent} <- parent(conn, {:project_users, :access_project}),
             {:ok, _id} <- Request.id(id_param),
             do: {:error, :not_found}
    end
  end

  # Reads a merge's path and body: the sandbox, which the caller must be able
  # to retire, and the target, on which they must be an editor or above.
  defp merge_request(conn) do
    with {:ok, sandbox} <- sandbox(conn, {:sandboxes, :delete_sandbox}),
         :ok <- Request.check_object(conn.body_params),
         changeset =
           {%{}, @merge_types}
           |> cast(conn.body_params, Map.keys(@merge_types)),
         unknown = unknown_keys(conn.body_params, Map.keys(@merge_types)),
         :ok <- Errors.refuse(unknown ++ Errors.from_changeset(changeset)),
         {:ok, target} <- merge_target(conn, sandbox, changeset) do
      {:ok, sandbox, target, merge_opts(changeset, sandbox, target)}
    end
  end

  defp unknown_keys(body, accepted) do
    accepted = Enum.map(accepted, &Atom.to_string/1)

    for key <- Map.keys(body), key not in accepted do
      Errors.entry(
        [key],
        {"is not a key this route accepts", code: :unknown_key}
      )
    end
  end

  # A target the caller can't use is a problem with the body, so 422 with an
  # entry at `#/target_project_id`, never 403 or 404.
  defp merge_target(conn, sandbox, changeset) do
    target_id = get_field(changeset, :target_project_id) || sandbox.parent_id
    refuse = &Errors.refuse([Errors.entry([:target_project_id], &1)])

    with %Project{} = target <- Projects.get_project(target_id),
         {:ok, scope} <- Scope.fetch(conn.assigns.scope, target),
         true <- Scope.has_standing?(scope) or :not_visible,
         true <- mergeable?(sandbox, target) or :not_mergeable,
         :ok <- Permissions.permit(:sandboxes, :merge_sandbox, scope, target) do
      {:ok, target}
    else
      :not_mergeable ->
        refuse.(
          {"is the sandbox, one of its own sandboxes, outside its workspace, or scheduled for deletion",
           code: :not_allowed}
        )

      {:error, :scheduled_for_deletion} ->
        refuse.(
          {"is the sandbox, one of its own sandboxes, outside its workspace, or scheduled for deletion",
           code: :not_allowed}
        )

      {:error, :forbidden} ->
        refuse.({"needs you to be an editor or above", code: :no_access})

      _missing_or_unseen ->
        refuse.(Errors.not_visible())
    end
  end

  defp mergeable?(sandbox, target) do
    target.id != sandbox.id and is_nil(target.scheduled_deletion) and
      Projects.root_of(target).id == Projects.root_of(sandbox).id and
      target.id not in Sandboxes.descendant_ids(sandbox)
  end

  defp merge_opts(changeset, sandbox, target) do
    collections = get_field(changeset, :collection_names)

    skip =
      if is_nil(collections),
        do: [],
        else:
          sandbox
          |> Sandboxes.preview_collections(target)
          |> Map.get(:to_create, [])
          |> Enum.reject(&(&1 in collections))

    %{
      selected_workflow_ids: get_field(changeset, :workflow_ids),
      deleted_target_workflow_ids:
        get_field(changeset, :deleted_target_workflow_ids) || [],
      selected_credential_ids:
        Sandboxes.project_credential_ids(
          sandbox,
          get_field(changeset, :credential_ids) || []
        ),
      skip_collections: skip
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp render_project(conn, project) do
    render(conn, "show.json",
      project: Projects.get_project_with_users!(project.id),
      conn: conn
    )
  end
end
