defmodule LightningWeb.API.RepoConnectionController do
  @moduledoc """
  A project's connection to a GitHub repository and branch. v3 only.

      GET    /api/v3/projects/:project_id/repo_connection
      PUT    /api/v3/projects/:project_id/repo_connection
      DELETE /api/v3/projects/:project_id/repo_connection
      POST   /api/v3/projects/:project_id/repo_connection/syncs

  Connecting, reconnecting and disconnecting write to the repo with the
  caller's own GitHub token, so the caller must have connected their GitHub
  account. Checking the repo and syncing use Lightning's GitHub App
  installation. Every route answers 501 `not_implemented` on an instance
  without a GitHub App configured.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Extensions.Message
  alias Lightning.VersionControl
  alias Lightning.VersionControl.ProjectRepoConnection
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.RepoConnectionJSON

  action_fallback FallbackController

  @read {:github_sync, :read_repo_connection}
  @write {:github_sync, :write_repo_connection}
  @sync {:github_sync, :sync_repo_connection}

  plug AuthorizeAction, @read when action == :show
  plug AuthorizeAction, @write when action in [:update, :delete]
  plug AuthorizeAction, @sync when action == :sync

  plug :require_github

  @attributes [
    :github_installation_id,
    :repo,
    :branch,
    :sync_direction,
    :config_path
  ]
  # Reconnecting replaces the deploy setup on the same repo and branch.
  @fixed [:github_installation_id, :repo, :branch]

  @doc """
  The project's connection, with what checking the repo on GitHub found.
  GitHub being unreachable doesn't fail the request.
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, project} <- project(conn, @read),
         {:ok, repo_connection} <-
           VersionControl.fetch_repo_connection_for_project(project.id) do
      render_connection(conn, repo_connection)
    end
  end

  @doc """
  Connects the project, or reconnects it. Connecting a sandbox connects only
  the sandbox. Answers 201 on connect and 200 on reconnect.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, project} <- project(conn, @write),
         {:ok, body} <-
           Request.document(conn, "repo_connections", attributes: @attributes),
         {:ok, user} <- github_user(conn) do
      changeset = body_changeset(body.attributes)
      under = body.attributes_under

      case VersionControl.get_repo_connection_for_project(project.id) do
        nil -> connect(conn, project, user, changeset, body.entries, under)
        existing -> reconnect(conn, existing, user, changeset, body, under)
      end
    end
  end

  defp connect(conn, project, user, changeset, entries, under) do
    with :ok <- Errors.refuse(entries ++ from_changeset(changeset, under)) do
      attrs =
        changeset
        |> apply_changes()
        |> Map.merge(%{project_id: project.id, accept: true})
        |> stringify()

      case VersionControl.create_github_connection(attrs, user) do
        {:ok, repo_connection} ->
          conn
          |> put_status(:created)
          |> render_connection(repo_connection)

        error ->
          # Another request connected the project since the lookup. Rerun the
          # request so it reconnects that connection.
          if VersionControl.get_repo_connection_for_project(project.id),
            do: update(conn, conn.params),
            else: refusal(error, under)
      end
    end
  end

  defp reconnect(conn, existing, user, changeset, body, under) do
    entries =
      body.entries ++
        from_changeset(changeset, under) ++
        changed_fixed_entries(existing, body.attributes, under)

    with :ok <- Errors.refuse(entries) do
      params =
        changeset
        |> apply_changes()
        |> Map.take([:sync_direction])
        |> Map.put(:accept, true)
        |> stringify()

      case VersionControl.reconfigure_github_connection(existing, params, user) do
        :ok ->
          # Another request may have disconnected the project meanwhile.
          case VersionControl.fetch_repo_connection_for_project(
                 existing.project_id
               ) do
            {:ok, %{id: id} = repo_connection} when id == existing.id ->
              render_connection(conn, repo_connection)

            _gone ->
              {:error, :concurrent_edit}
          end

        error ->
          refusal(error, under)
      end
    end
  end

  @doc """
  Disconnects the project, then removes the deploy workflow, config and repo
  secret from the repo. The project's files on the branch stay. Answers 204
  whether or not GitHub could be reached.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project} <- project(conn, @write),
         {:ok, repo_connection} <-
           VersionControl.fetch_repo_connection_for_project(project.id),
         {:ok, _deleted} <- remove(conn, repo_connection) do
      send_resp(conn, :no_content, "")
    end
  end

  defp remove(conn, repo_connection) do
    case VersionControl.remove_github_connection(
           repo_connection,
           conn.assigns.current_resource,
           delete_files: false
         ) do
      {:ok, deleted} ->
        {:ok, deleted}

      # Another request deleted it since the lookup.
      {:error, :delete_repo_connection, _changeset, _changes} ->
        {:error, :concurrent_edit}
    end
  end

  @doc """
  Starts the GitHub Action that commits every workflow's latest version to
  the branch. Answers 202 once it has started.
  """
  @spec sync(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def sync(conn, _params) do
    # A body that isn't a JSON object can't be read at all, so it is refused
    # before the connection is looked up.
    with {:ok, project} <- project(conn, @sync),
         :ok <- Request.check_object(conn.body_params),
         {:ok, repo_connection} <-
           VersionControl.fetch_repo_connection_for_project(project.id),
         {:ok, message} <- commit_message(conn) do
      case VersionControl.sync_to_github(repo_connection, message) do
        {:ok, _repo_connection} -> send_resp(conn, :accepted, "")
        error -> refusal(error, [])
      end
    end
  end

  # -- reading the request ---------------------------------------------------

  defp project(conn, permission),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        permission
      )

  defp github_user(%{assigns: %{current_resource: %User{} = user}}) do
    if is_nil(user.github_oauth_token),
      do: {:error, :forbidden},
      else: {:ok, user}
  end

  defp body_changeset(attributes) do
    types = %{
      github_installation_id: :string,
      repo: :string,
      branch: :string,
      sync_direction:
        Ecto.ParameterizedType.init(Ecto.Enum, values: [:pull, :deploy]),
      config_path: :string
    }

    {%{sync_direction: :pull}, types}
    |> cast(attributes, Map.keys(types))
    |> validate_required([:github_installation_id, :repo, :branch])
    |> validate_format(:repo, ~r{\A[\w.-]+/[\w.-]+\z},
      message: "must be owner/name"
    )
  end

  # Reconnecting can't move the connection: changing these means
  # disconnecting and connecting again.
  defp changed_fixed_entries(existing, attributes, under) do
    for field <- @fixed,
        value = attributes[Atom.to_string(field)],
        is_binary(value),
        value != Map.fetch!(existing, field) do
      Errors.entry(
        under ++ [field],
        {"can't change when reconnecting; disconnect first", code: :not_allowed}
      )
    end
  end

  defp commit_message(conn) do
    body = conn.body_params

    entries = Request.unknown_keys(body, [], [:commit_message])

    changeset =
      {%{}, %{commit_message: :string}}
      |> cast(body, [:commit_message])
      |> validate_length(:commit_message, min: 1, max: 1000)

    with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)) do
      {:ok,
       get_change(changeset, :commit_message) ||
         "user #{conn.assigns.current_resource.email} initiated a sync from Lightning"}
    end
  end

  defp from_changeset(changeset, under),
    do: Errors.from_changeset(changeset, %{}, under: under)

  defp stringify(map),
    do: Map.new(map, fn {k, v} -> {Atom.to_string(k), stringify_value(v)} end)

  defp stringify_value(v) when is_atom(v) and not is_nil(v),
    do: Atom.to_string(v)

  defp stringify_value(v), do: v

  # -- answering --------------------------------------------------------------

  defp refusal({:error, %Ecto.Changeset{} = changeset}, under),
    do: {:error, Errors.problem(changeset, %{}, under: under)}

  defp refusal({:error, :branch_used_in_project_tree}, under) do
    entry =
      Errors.entry(
        under ++ [:branch],
        {"is already connected to another project in this sandbox tree",
         code: :tree_branch_conflict}
      )

    Errors.refuse([entry])
  end

  defp refusal({:error, %Message{}}, _under), do: {:error, :exceeds_limit}

  defp refusal({:error, :concurrent_edit} = stale, _under), do: stale

  # The export pre-flight refuses a project whose names collide in the spec.
  defp refusal({:error, message}, _under) when is_binary(message),
    do: {:error, Problem.new(:export_conflict)}

  # GitHub refused or didn't answer.
  defp refusal({:error, _github}, _under),
    do: {:error, Problem.new(:service_unavailable)}

  defp render_connection(conn, %ProjectRepoConnection{} = repo_connection) do
    render(conn, :show,
      repo_connection: repo_connection,
      problems: VersionControl.repo_connection_problems(repo_connection)
    )
  end

  defp require_github(conn, _opts) do
    if VersionControl.github_enabled?() do
      conn
    else
      conn
      |> Problem.respond(Problem.new(:not_implemented))
      |> halt()
    end
  end
end
