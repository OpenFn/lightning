defmodule LightningWeb.API.RepoConnectionController do
  @moduledoc """
  A project's GitHub repo connection, `/api/v3/projects/:project_id/repo_connection`.
  Only `/api/v3` routes to it.

    * `GET` shows the connection, checked against the repo on GitHub, and
      when it last synced in each direction. Anyone who may access the
      project may read it.
    * `PUT` connects the project to a repo and branch, or reconnects it:
      201 when it connects, 200 when it reconnects. Reconnecting keeps the
      repo, branch and installation and writes the deploy setup to the repo
      again; a body naming a different repo, branch, installation or config
      path is a 422
      `not_allowed` entry, since that is a disconnect and a new connect.
      Owners and admins, as people: it writes to the repo with the caller's
      own GitHub account.
    * `DELETE` disconnects, and removes the deploy setup from the repo. 204
      even when GitHub can't be reached. Owners and admins.
    * `POST .../syncs` starts the GitHub Action that commits the project to
      the branch. 202 with no body. Owners, admins, editors and support users.

  An instance without GitHub configured answers every route 501
  `not_implemented`, after the token's grant and before permission.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Extensions.Message
  alias Lightning.VersionControl
  alias Lightning.VersionControl.ProjectRepoConnection
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.RepoConnectionJSON

  plug AuthorizeAction, {:project_users, :access_project} when action == :show

  plug AuthorizeAction,
       {:project_users, :write_github_connection}
       when action in [:update, :delete]

  plug AuthorizeAction,
       {:project_users, :initiate_github_sync}
       when action == :sync

  plug :require_github

  @type_name "repo-connections"
  @sync_type "repo-connection-syncs"
  @accepted [
    :github_installation_id,
    :repo,
    :branch,
    :sync_direction,
    :config_path
  ]
  @identity ["github_installation_id", "repo", "branch"]

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, project} <- project(conn, :access_project),
         {:ok, repo_connection} <- fetch(project) do
      render_connection(conn, repo_connection)
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, project} <- project(conn, :write_github_connection),
         {:ok, body} <-
           Request.document(conn, @type_name, attributes: @accepted),
         attributes = body.attributes,
         existing = VersionControl.get_repo_connection_for_project(project.id),
         :ok <-
           Errors.refuse(
             body.entries ++
               required(existing, attributes, body.attributes_under) ++
               unchanged(existing, attributes, body.attributes_under)
           ) do
      user = conn.assigns.scope.actor

      case existing do
        nil -> connect(conn, project, attributes, user, body.attributes_under)
        found -> reconnect(conn, found, attributes, user, body.attributes_under)
      end
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project} <- project(conn, :write_github_connection),
         {:ok, repo_connection} <- fetch(project),
         {:ok, _removed} <- remove(repo_connection, conn.assigns.scope.actor) do
      send_resp(conn, :no_content, "")
    end
  end

  @spec sync(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def sync(conn, _params) do
    with {:ok, project} <- project(conn, :initiate_github_sync),
         {:ok, commit_message} <- commit_message(conn),
         {:ok, repo_connection} <- fetch(project) do
      case VersionControl.initiate_sync(repo_connection, commit_message) do
        :ok -> send_resp(conn, :accepted, "")
        error -> github_error(error, [])
      end
    end
  end

  # Another request disconnected it since the lookup.
  defp remove(repo_connection, user) do
    case VersionControl.remove_github_connection(repo_connection, user,
           delete_files: false
         ) do
      {:ok, removed} ->
        {:ok, removed}

      {:error, :delete_repo_connection, _changeset, _changes} ->
        {:error, :concurrent_edit}
    end
  end

  defp connect(conn, project, attributes, user, under) do
    attrs =
      attributes
      |> Map.take(Enum.map(@accepted, &Atom.to_string/1))
      |> Map.merge(%{"project_id" => project.id, "accept" => true})
      |> Map.put_new("sync_direction", "pull")

    with :ok <-
           installation_access(user, attributes["github_installation_id"], under) do
      case VersionControl.create_github_connection(attrs, user) do
        {:ok, repo_connection} ->
          conn
          |> put_status(:created)
          |> render_connection(repo_connection)

        error ->
          github_error(error, under)
      end
    end
  end

  defp reconnect(conn, repo_connection, attributes, user, under) do
    params = %{
      "sync_direction" => Map.get(attributes, "sync_direction", "pull"),
      "accept" => true
    }

    case VersionControl.reconfigure_github_connection(
           repo_connection,
           params,
           user
         ) do
      :ok -> render_connection(conn, repo_connection)
      error -> github_error(error, under)
    end
  end

  defp project(conn, action) do
    Target.project(
      conn.assigns.scope,
      Request.param(conn, "project_id"),
      {:project_users, action}
    )
  end

  defp fetch(project) do
    case VersionControl.get_repo_connection_for_project(project.id) do
      nil -> {:error, :not_found}
      repo_connection -> {:ok, repo_connection}
    end
  end

  # A connect names its repo; a reconnect may leave it out and keeps its own.
  defp required(nil, attributes, under) do
    for key <- @identity,
        blank?(attributes[key]),
        do: Errors.entry(under ++ [key], {"can't be blank", code: :required})
  end

  defp required(_existing, _attributes, _under), do: []

  defp unchanged(nil, _attributes, _under), do: []

  defp unchanged(existing, attributes, under) do
    for key <- @identity ++ ["config_path"],
        Map.has_key?(attributes, key),
        attributes[key] != Map.fetch!(existing, String.to_existing_atom(key)),
        do:
          Errors.entry(
            under ++ [key],
            {"can't change on a connected project; disconnect it first",
             code: :not_allowed}
          )
  end

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  defp installation_access(user, installation_id, under) do
    case VersionControl.check_installation_access(user, installation_id) do
      :ok -> :ok
      _refused -> Errors.refuse([no_access(under)])
    end
  end

  defp no_access(under),
    do:
      Errors.entry(
        under ++ [:github_installation_id],
        {"is not an installation your GitHub account can reach",
         code: :no_access}
      )

  defp commit_message(conn) do
    case conn.body_params do
      body when body == %{} ->
        {:ok, default_commit_message(conn.assigns.scope.actor)}

      _body ->
        with {:ok, body} <-
               Request.document(conn, @sync_type, attributes: [:commit_message]),
             :ok <- Errors.refuse(body.entries ++ message_entries(body)) do
          {:ok,
           body.attributes["commit_message"] ||
             default_commit_message(conn.assigns.scope.actor)}
        end
    end
  end

  defp message_entries(%{attributes: %{"commit_message" => message}} = body)
       when not is_binary(message) or message == "",
       do: [
         Errors.entry(
           body.attributes_under ++ [:commit_message],
           {"must be a non-empty string", code: :type}
         )
       ]

  defp message_entries(_body), do: []

  defp default_commit_message(%User{email: email}),
    do: "user #{email} initiated a sync from Lightning"

  defp default_commit_message(_actor),
    do: "the service account initiated a sync from Lightning"

  defp github_error({:error, %Ecto.Changeset{} = changeset}, under),
    do: {:error, Errors.problem(changeset, %{}, under: under)}

  defp github_error({:error, :branch_used_in_project_tree}, under),
    do:
      Errors.refuse([
        Errors.entry(
          under ++ [:branch],
          {"is already connected to another project in this project's family",
           code: :tree_branch_conflict}
        )
      ])

  defp github_error({:error, _reason, %Message{}} = limited, _under),
    do: limited

  # The GitHub sync limiter drops its reason, so any refusal is the plan's.
  defp github_error({:error, %Message{}}, _under),
    do: {:error, Problem.new(:exceeds_limit)}

  # The export pre-flight names colliding workflows or jobs.
  defp github_error({:error, reason}, _under) when is_binary(reason),
    do: {:error, Problem.new(:export_conflict)}

  defp github_error({:error, _github}, _under),
    do: {:error, Problem.new(:service_unavailable)}

  defp require_github(conn, _opts) do
    if VersionControl.github_enabled?() do
      conn
    else
      conn
      |> FallbackController.call({:error, Problem.new(:not_implemented)})
      |> halt()
    end
  end

  defp render_connection(conn, %ProjectRepoConnection{} = repo_connection) do
    repo_connection =
      VersionControl.get_repo_connection_for_project(repo_connection.project_id) ||
        repo_connection

    render(conn, "show.json",
      repo_connection: repo_connection,
      problems: VersionControl.repo_problems(repo_connection),
      conn: conn
    )
  end
end
