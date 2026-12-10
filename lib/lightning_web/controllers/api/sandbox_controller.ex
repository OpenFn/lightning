defmodule LightningWeb.API.SandboxController do
  @moduledoc """
  A project's sandboxes: listing them, creating one under a client's id,
  previewing a merge and merging one into another project of its workspace.

  Deleting a sandbox, restoring one and renaming one go through the project
  routes (`DELETE /api/projects/:id`, `DELETE /api/projects/:id/scheduled_deletion`
  and `PUT /api/projects/:id`), since a sandbox is a project.

  The writes call `Lightning.Projects.Sandboxes`, whose actor must be a
  `User`, so the service account is refused them (403) until it can act
  there. `Lightning.Policies.Sandboxes` holds every rule.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action == :index

  plug AuthorizeAction,
       {:sandboxes, :provision_sandbox}
       when action == :update

  plug AuthorizeAction,
       {:sandboxes, :merge_sandbox}
       when action in [:merge_preview, :merge]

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
    collections: {:array, :string}
  }

  @doc """
  The project's direct sandboxes the caller is a member of, not including
  those scheduled for deletion. Paged.
  """
  def index(conn, params) do
    scope = conn.assigns.scope

    with {:ok, parent} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page =
        Projects.paginate_sandboxes_for(scope, parent.id, Filters.page(params))

      render(conn, "index.json", page: page, filters: %{}, conn: conn)
    end
  end

  @doc """
  Creates a sandbox of the path's project under the path's id. Answers 201
  with it, or 200 with it unchanged when that sandbox already exists.
  """
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, parent} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:sandboxes, :provision_sandbox}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")) do
      case Projects.get_project(id) do
        %Project{parent_id: parent_id} = sandbox when parent_id == parent.id ->
          render_project(conn, sandbox)

        %Project{} ->
          {:error, :id_taken}

        nil ->
          create(conn, parent, id)
      end
    end
  end

  defp create(conn, parent, id) do
    with {:ok, entries} <- Request.check(conn, nil, Map.keys(@create_types)),
         changeset = create_changeset(conn.body_params, parent),
         :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
         :ok <- Projects.ProjectLimiter.limit_new_sandbox(parent.id) do
      attrs =
        changeset
        |> apply_changes()
        |> Map.put(:id, id)

      case Sandboxes.provision(parent, conn.assigns.scope.actor, attrs) do
        {:ok, sandbox} ->
          conn |> put_status(:created) |> render_project(sandbox)

        {:error, :nesting_too_deep} ->
          Errors.refuse([
            Errors.entry(
              {:path, "project_id"},
              {"is already at the instance's maximum sandbox nesting depth",
               code: :not_allowed}
            )
          ])

        {:error, :unauthorized} ->
          {:error, :forbidden}

        {:error, %Ecto.Changeset{} = changeset} ->
          if Request.id_taken?(changeset),
            do: update(conn, %{}),
            else: {:error, changeset}
      end
    end
  end

  defp create_changeset(body, parent) do
    sibling_names =
      parent.id |> Projects.list_sandboxes() |> MapSet.new(& &1.name)

    {%{}, @create_types}
    |> cast(body, Map.keys(@create_types))
    |> validate_required([:name])
    |> validate_format(:color, ~r/^#[0-9a-fA-F]{6}$/,
      message: "must be a hex colour such as #336699",
      code: :format
    )
    |> validate_change(:name, fn :name, name ->
      if MapSet.member?(sibling_names, name),
        do: [name: {"has already been taken", code: :taken}],
        else: []
    end)
    |> validate_change(:dataclip_ids, fn :dataclip_ids, ids ->
      if Sandboxes.copyable_dataclips?(parent, ids),
        do: [],
        else: [
          dataclip_ids: {"names a dataclip you can't copy", code: :not_found}
        ]
    end)
  end

  @doc """
  What merging the sandbox into its parent, or into `target_project_id`, would
  do. Writes nothing.
  """
  def merge_preview(conn, _params) do
    with {:ok, sandbox} <- sandbox(conn),
         {:ok, entries} <- Request.check(conn, nil, [:target_project_id]),
         {:ok, target} <- merge_target(conn, sandbox, entries) do
      preview = Sandboxes.merge_preview(sandbox, target)

      json(conn, %{
        target_project_id: target.id,
        workflows: preview.workflows,
        credentials: preview.credentials,
        collections: preview.collections,
        warnings: warnings(preview)
      })
    end
  end

  @doc """
  Merges the sandbox into its parent, or into `target_project_id`, then
  schedules the sandbox for deletion. Answers 201 with the target project.
  """
  def merge(conn, _params) do
    with {:ok, sandbox} <- sandbox(conn),
         {:ok, entries} <- Request.check(conn, nil, Map.keys(@merge_types)),
         changeset =
           cast({%{}, @merge_types}, conn.body_params, Map.keys(@merge_types)),
         {:ok, target} <-
           merge_target(
             conn,
             sandbox,
             entries ++ Errors.from_changeset(changeset)
           ),
         preview = Sandboxes.merge_preview(sandbox, target),
         {:ok, opts} <- merge_options(changeset, preview) do
      case Sandboxes.merge_and_retire(
             sandbox,
             target,
             conn.assigns.scope.actor,
             opts
           ) do
        {:ok, merged, deletion} ->
          conn
          |> put_status(:created)
          |> render("show.json",
            project: Projects.get_project_with_users!(merged.id),
            meta: %{sandbox_deletion: deletion, warnings: warnings(preview)},
            conn: conn
          )

        {:error, :merge_failed} ->
          {:error, :concurrent_edit}

        error ->
          error
      end
    end
  end

  # The sandbox in the path. As on every route under a project, standing on
  # the path's project comes first, then the id: a sandbox that isn't a direct
  # sandbox of that project is missing. Then the caller must manage the
  # sandbox: an owner or admin of it, or of the project at the top of its tree.
  defp sandbox(conn) do
    scope = conn.assigns.scope

    with {:ok, sandbox} <-
           Target.in_project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &get_sandbox/2
           ) do
      Target.project(scope, sandbox, {:sandboxes, :delete_sandbox})
    end
  end

  defp get_sandbox(parent_id, id) do
    case Projects.get_project(id) do
      %Project{parent_id: ^parent_id} = sandbox -> {:ok, sandbox}
      _other -> {:error, :not_found}
    end
  end

  # The project to merge into. The caller needs editor or above there; a
  # target they can't use is a 422 entry, since it is a reference in the body.
  defp merge_target(conn, sandbox, entries) do
    entries =
      Enum.reject(entries, &(&1[:pointer] == "#/target_project_id"))

    target_id = conn.body_params["target_project_id"] || sandbox.parent_id

    target_entries =
      case Ecto.UUID.cast(target_id) do
        {:ok, uuid} ->
          case Target.project(
                 conn.assigns.scope,
                 %{project_id: uuid},
                 {:sandboxes, :merge_sandbox}
               ) do
            {:ok, target} ->
              if Sandboxes.mergeable_target?(sandbox, target),
                do: {:ok, target},
                else:
                  {:entry,
                   {"can't receive this sandbox: it is the sandbox itself, one of its own sandboxes, in another workspace, or scheduled for deletion",
                    code: :not_allowed}}

            _refused ->
              {:entry, Errors.not_visible()}
          end

        :error ->
          {:entry, {"is not a UUID", code: :type}}
      end

    case target_entries do
      {:ok, target} ->
        with :ok <- Errors.refuse(entries), do: {:ok, target}

      {:entry, error} ->
        Errors.refuse(entries ++ [Errors.entry([:target_project_id], error)])
    end
  end

  defp merge_options(changeset, preview) do
    source_ids =
      for wf <- preview.workflows,
          wf.source_workflow_id,
          do: wf.source_workflow_id

    deletable_ids =
      for %{change: :deleted} = wf <- preview.workflows,
          do: wf.target_workflow_id

    credential_ids =
      Map.new(preview.credentials, &{&1.credential_id, &1.project_credential_id})

    workflow_ids = get_field(changeset, :workflow_ids) || source_ids
    deleted_ids = get_field(changeset, :deleted_target_workflow_ids) || []

    chosen_credentials =
      get_field(changeset, :credential_ids) || Map.keys(credential_ids)

    collections = get_field(changeset, :collections) || preview.collections

    entries =
      outside(workflow_ids, source_ids, :workflow_ids) ++
        outside(deleted_ids, deletable_ids, :deleted_target_workflow_ids) ++
        outside(chosen_credentials, Map.keys(credential_ids), :credential_ids) ++
        outside(collections, preview.collections, :collections)

    with :ok <- Errors.refuse(entries) do
      {:ok,
       %{
         selected_workflow_ids: workflow_ids,
         deleted_target_workflow_ids: deleted_ids,
         selected_credential_ids:
           Enum.map(chosen_credentials, &credential_ids[&1]),
         skip_collections: preview.collections -- collections
       }}
    end
  end

  defp outside(chosen, allowed, key) do
    chosen
    |> Enum.with_index()
    |> Enum.reject(fn {value, _index} -> value in allowed end)
    |> Enum.map(fn {_value, index} ->
      Errors.entry(
        [key, index],
        {"isn't something this merge can bring across", code: :not_found}
      )
    end)
  end

  defp warnings(preview) do
    for %{diverged: true, name: name} <- preview.workflows do
      %{
        code: "diverged",
        workflow: name,
        detail:
          "The target's workflow changed since the sandbox was made. Merging overwrites it."
      }
    end
  end

  defp render_project(conn, project) do
    render(conn, "show.json",
      project: Projects.get_project_with_users!(project.id),
      meta: nil,
      conn: conn
    )
  end
end
