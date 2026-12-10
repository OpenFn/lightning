defmodule LightningWeb.API.SandboxController do
  @moduledoc """
  A project's sandboxes: listing them, creating one, and previewing and
  merging one into another project in its workspace.

  A sandbox is a project, so reading, renaming, deleting and restoring one go
  through `/api/projects/:id` (`LightningWeb.API.ProjectController`).

    * `GET /api/projects/:project_id/sandboxes` lists the project's direct,
      live sandboxes the caller is a member of (every one, to the service
      account). Paged.
    * `PUT /api/projects/:project_id/sandboxes/:id` creates a sandbox under
      the id in the path from a flat body of `name` (required), `color`,
      `env` and `dataclip_ids`. A sandbox of this project that already has
      the id answers 200 unchanged.
    * `POST /api/projects/:project_id/sandboxes/:id/merge_previews` says
      what a merge would do, writing nothing.
    * `POST /api/projects/:project_id/sandboxes/:id/merges` merges the
      sandbox into `target_project_id` (default: its parent), then schedules
      it for deletion.
    * `POST /api/projects/:project_id/sandboxes/:id/promotions` merges the
      sandbox into its parent, every change it makes included, removals too.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectLimiter
  alias Lightning.Projects.Sandboxes
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:sandboxes, :list_sandboxes}
       when action == :index

  plug AuthorizeAction,
       {:sandboxes, :provision_sandbox}
       when action == :update

  plug AuthorizeAction,
       {:sandboxes, :manage_sandbox}
       when action in [:merge_preview, :merge, :promote]

  @create_attributes [:name, :color, :env, :dataclip_ids]
  @merge_attributes [
    :target_project_id,
    :workflow_ids,
    :deleted_target_workflow_ids,
    :credential_ids,
    :collection_names
  ]

  @doc "Lists the project's direct, live sandboxes the caller may see."
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    scope = conn.assigns.scope

    with {:ok, parent} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:sandboxes, :list_sandboxes}
           ) do
      page =
        Projects.paginate_sandboxes_for(scope, parent.id, Filters.page(params))

      render(conn, :index, page: page, filters: %{}, conn: conn)
    end
  end

  @doc """
  Creates a sandbox under the id in the path, or answers 200 with the sandbox
  of this project that already has it.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope
    {_location, _value} = id_param = Request.param(conn, "id")

    with {:ok, parent} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:sandboxes, :provision_sandbox}
           ),
         {:ok, id} <- Request.id(id_param) do
      case Projects.get_project(id) do
        nil ->
          create(conn, parent, id)

        %Project{parent_id: parent_id} = sandbox when parent_id == parent.id ->
          existing(conn, sandbox)

        %Project{} ->
          {:error, :id_taken}
      end
    end
  end

  defp existing(conn, sandbox) do
    with {:ok, sandbox} <-
           Target.project(
             conn.assigns.scope,
             sandbox,
             {:project_users, :access_project}
           ) do
      render_project(conn, sandbox)
    end
  end

  defp create(conn, parent, id) do
    with {:ok, body} <-
           Request.document(conn, "projects",
             id: id,
             attributes: @create_attributes
           ),
         {:ok, attrs} <- create_attrs(body, parent),
         :ok <- ProjectLimiter.limit_new_sandbox(parent.id) do
      case Sandboxes.provision(
             parent,
             conn.assigns.scope.actor,
             Map.put(attrs, :id, id)
           ) do
        {:ok, sandbox} ->
          conn
          |> put_status(:created)
          |> put_resp_header("location", ~p"/api/projects/#{sandbox}")
          |> render_project(sandbox)

        {:error, :nesting_too_deep} ->
          Errors.refuse([
            Errors.entry(
              {:path, "project_id"},
              {"is at the instance's maximum sandbox nesting depth",
               code: :not_allowed}
            )
          ])

        {:error, %Ecto.Changeset{} = changeset} ->
          if Request.id_taken?(changeset),
            do: update(conn, %{}),
            else: {:error, Errors.problem(changeset)}
      end
    end
  end

  @create_types %{
    name: :string,
    color: :string,
    env: :string,
    dataclip_ids: {:array, :binary_id}
  }

  defp create_attrs(body, parent) do
    changeset =
      {%{}, @create_types}
      |> cast(body.attributes, Map.keys(@create_types))
      |> validate_required(:name)
      |> validate_dataclips(parent)

    project =
      Project.changeset(
        %Project{parent_id: parent.id},
        Map.take(changes(changeset), [:name, :color, :env])
      )

    project_entries =
      for {field, error} <- project.errors,
          field in [:name, :color, :env],
          not Keyword.has_key?(changeset.errors, field),
          do: Errors.entry([field], error)

    with :ok <-
           Errors.refuse(
             body.entries ++ Errors.from_changeset(changeset) ++ project_entries
           ) do
      {:ok, changes(changeset)}
    end
  end

  defp changes(changeset), do: apply_changes(changeset)

  defp validate_dataclips(changeset, parent) do
    validate_change(changeset, :dataclip_ids, fn :dataclip_ids, ids ->
      if Sandboxes.copyable_dataclips?(parent, ids),
        do: [],
        else: [
          dataclip_ids:
            {"names a dataclip that can't be copied", code: :not_found}
        ]
    end)
  end

  @doc "What merging the sandbox would do. Nothing is written."
  @spec merge_preview(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def merge_preview(conn, _params) do
    with {:ok, sandbox} <- source(conn),
         {:ok, body} <-
           Request.document(conn, "merges", attributes: [:target_project_id]),
         {:ok, target} <- target(conn, sandbox, body) do
      preview = Sandboxes.merge_preview(sandbox, target)
      render(conn, :merge_preview, preview: preview, target: target)
    end
  end

  @doc """
  Merges the sandbox into the target, then schedules it for deletion.
  Answers 201 with the target project.
  """
  @spec merge(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def merge(conn, _params) do
    with {:ok, sandbox} <- source(conn),
         {:ok, body} <-
           Request.document(conn, "merges", attributes: @merge_attributes),
         {:ok, target} <- target(conn, sandbox, body),
         {:ok, opts} <- merge_opts(body, sandbox, target) do
      do_merge(conn, sandbox, target, opts)
    end
  end

  @doc """
  A promotion request: merges every change the sandbox makes against its
  parent into the parent as a new version, workflows the sandbox removed
  included, with every sandbox-only credential and collection. Answers 201
  with what was promoted and the parent.
  """
  @spec promote(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def promote(conn, _params) do
    with {:ok, sandbox} <- source(conn),
         {:ok, body} <- Request.document(conn, "promotions", attributes: []),
         :ok <- Errors.refuse(body.entries),
         {:ok, parent} <- parent_target(conn, sandbox) do
      preview = Sandboxes.merge_preview(sandbox, parent)

      opts = %{
        deleted_target_workflow_ids:
          for(
            %{change: :deleted} = row <- preview.workflows,
            do: row.target_workflow_id
          ),
        selected_credential_ids:
          Enum.map(preview.credentials, & &1.project_credential_id),
        skip_collections: []
      }

      case Sandboxes.merge_and_retire(
             sandbox,
             parent,
             conn.assigns.scope.actor,
             opts
           ) do
        {:ok, parent, scheduled?} ->
          conn
          |> put_status(:created)
          |> render(:promotion,
            preview: preview,
            project: Projects.get_project_with_users!(parent.id),
            scheduled?: scheduled?,
            conn: conn
          )

        {:error, reason} ->
          merge_error(reason)
      end
    end
  end

  defp do_merge(conn, sandbox, target, opts) do
    diverged =
      sandbox
      |> Sandboxes.merge_preview(target)
      |> Map.fetch!(:workflows)
      |> Enum.filter(& &1.diverged)
      |> Enum.map(& &1.name)

    case Sandboxes.merge_and_retire(
           sandbox,
           target,
           conn.assigns.scope.actor,
           opts
         ) do
      {:ok, target, scheduled?} ->
        conn
        |> put_status(:created)
        |> render(:merge,
          project: Projects.get_project_with_users!(target.id),
          scheduled?: scheduled?,
          diverged: diverged,
          conn: conn
        )

      {:error, reason} ->
        merge_error(reason)
    end
  end

  defp merge_error(:merge_failed), do: {:error, :concurrent_edit}
  defp merge_error(%{} = _message), do: {:error, :exceeds_limit}
  defp merge_error(other), do: {:error, other}

  # The sandbox in the path, once the caller may merge it as the source: its
  # owner or admin, or its root's. A caller with standing on the parent learns
  # that the id names no sandbox of it.
  defp source(conn) do
    scope = conn.assigns.scope

    with {:ok, sandbox} <-
           Target.in_project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &get_sandbox/2
           ),
         {:ok, sandbox} <-
           Target.project(scope, sandbox, {:sandboxes, :manage_sandbox}) do
      {:ok, sandbox}
    end
  end

  defp get_sandbox(parent_id, id) do
    case Projects.get_project(id) do
      %Project{parent_id: ^parent_id} = sandbox -> {:ok, sandbox}
      _other -> {:error, :not_found}
    end
  end

  # The project named at `#/target_project_id`, or the sandbox's parent. A
  # project the caller may not merge into, or one that isn't a legal target,
  # is a 422 on the body, not a 403.
  defp target(conn, sandbox, body) do
    with :ok <- Errors.refuse(body.entries) do
      case Map.get(body.attributes, "target_project_id") do
        nil -> parent_target(conn, sandbox)
        id -> named_target(conn, sandbox, id)
      end
    end
  end

  defp parent_target(conn, sandbox) do
    case Target.project(
           conn.assigns.scope,
           %{project_id: sandbox.parent_id},
           {:sandboxes, :merge_sandbox}
         ) do
      {:ok, parent} ->
        {:ok, parent}

      {:error, {:insufficient_scope, _}} = refused ->
        refused

      {:error, _reason} ->
        refuse_target({"you may not merge into it", code: :no_access})
    end
  end

  defp named_target(conn, sandbox, id) do
    with {:ok, _uuid} <- target_id(id),
         {:ok, target} <- merge_target(conn, id) do
      if Sandboxes.mergeable_target?(sandbox, target),
        do: {:ok, target},
        else:
          refuse_target(
            {"is the sandbox, one of its sandboxes, or outside its workspace",
             code: :not_allowed}
          )
    end
  end

  defp target_id(id) do
    case Request.id({[:target_project_id], id}) do
      {:ok, uuid} -> {:ok, uuid}
      {:error, _} -> refuse_target({"is not a UUID", code: :type})
    end
  end

  defp merge_target(conn, id) do
    case Target.project(
           conn.assigns.scope,
           {[:target_project_id], id},
           {:sandboxes, :merge_sandbox}
         ) do
      {:ok, target} ->
        {:ok, target}

      {:error, :scheduled_for_deletion} ->
        refuse_target({"is scheduled for deletion", code: :not_allowed})

      {:error, _reason} ->
        refuse_target(Errors.not_visible())
    end
  end

  defp refuse_target(error),
    do: Errors.refuse([Errors.entry([:target_project_id], error)])

  @merge_types %{
    workflow_ids: {:array, :binary_id},
    deleted_target_workflow_ids: {:array, :binary_id},
    credential_ids: {:array, :binary_id},
    collection_names: {:array, :string}
  }

  defp merge_opts(body, sandbox, target) do
    changeset =
      cast({%{}, @merge_types}, body.attributes, Map.keys(@merge_types))

    preview = Sandboxes.merge_preview(sandbox, target)

    changeset =
      changeset
      |> validate_subset_of(
        :workflow_ids,
        for(%{source_workflow_id: id} <- preview.workflows, id, do: id)
      )
      |> validate_subset_of(
        :deleted_target_workflow_ids,
        for(
          %{change: :deleted} = row <- preview.workflows,
          do: row.target_workflow_id
        )
      )
      |> validate_subset_of(
        :credential_ids,
        Enum.map(preview.credentials, & &1.credential_id)
      )

    with :ok <- Errors.refuse(Errors.from_changeset(changeset)) do
      fields = apply_changes(changeset)

      {:ok,
       %{
         selected_workflow_ids: Map.get(fields, :workflow_ids),
         deleted_target_workflow_ids:
           Map.get(fields, :deleted_target_workflow_ids, []),
         selected_credential_ids:
           credential_links(preview, Map.get(fields, :credential_ids)),
         skip_collections:
           skipped_collections(preview, Map.get(fields, :collection_names))
       }
       |> Map.reject(fn {_key, value} -> is_nil(value) end)}
    end
  end

  defp validate_subset_of(changeset, field, allowed) do
    validate_change(changeset, field, fn ^field, ids ->
      if Enum.all?(ids, &(&1 in allowed)),
        do: [],
        else: [
          {field, {"names something this merge can't take", code: :not_found}}
        ]
    end)
  end

  # Credentials are named by credential id. `merge/4` takes the sandbox's
  # project credential ids.
  defp credential_links(_preview, nil), do: []

  defp credential_links(preview, credential_ids) do
    for %{credential_id: id} = row <- preview.credentials,
        id in credential_ids,
        do: row.project_credential_id
  end

  # Collections are chosen by name; the rest of what the merge would create
  # is skipped. Without a list, every one is created.
  defp skipped_collections(_preview, nil), do: []

  defp skipped_collections(preview, names),
    do: Enum.reject(preview.collections, &(&1 in names))

  defp render_project(conn, project) do
    conn
    |> put_view(LightningWeb.API.ProjectJSON)
    |> render("show.json",
      project: Projects.get_project_with_users!(project.id),
      conn: conn
    )
  end
end
