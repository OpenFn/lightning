defmodule LightningWeb.API.RepoConnectionController do
  @moduledoc """
  A project's GitHub repo connection, routed only under `/api/v3`.

      GET    /api/v3/projects/:project_id/repo_connection
      PUT    /api/v3/projects/:project_id/repo_connection
      DELETE /api/v3/projects/:project_id/repo_connection
      POST   /api/v3/projects/:project_id/repo_connection/syncs

  Connecting and disconnecting write to GitHub as the person asking. Reading
  checks the repo through Lightning's GitHub App installation, and syncing
  starts the repo's pull workflow through it. An instance with GitHub sync
  unconfigured answers 501 `not_implemented` to a caller who may act on the
  project.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Extensions.Message
  alias Lightning.Scope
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

  plug AuthorizeAction,
       {:repo_connections, :see_repo_connection} when action in [:show]

  plug AuthorizeAction,
       {:repo_connections, :write_repo_connection}
       when action in [:update, :delete]

  plug AuthorizeAction,
       {:repo_connections, :sync_repo_connection} when action in [:sync]

  @attributes [
    :github_installation_id,
    :repo,
    :branch,
    :sync_direction,
    :config_path
  ]
  @fixed [:github_installation_id, :repo, :branch]

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, project} <- project(conn, :see_repo_connection),
         :ok <- github_enabled(),
         {:ok, repo_connection} <- fetch(project) do
      render_connection(conn, repo_connection)
    end
  end

  @doc """
  Connects the project, or reconnects it when it already has a connection.

  A reconnect keeps the repo, branch and installation and writes the deploy
  setup to the repo again, so a body naming a different one is refused with a
  `not_allowed` entry: disconnect first to move the project.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    user = conn.assigns.current_resource

    with {:ok, project} <- project(conn, :write_repo_connection),
         :ok <- github_enabled(),
         {:ok, body} <-
           Request.document(conn, "repo_connections", attributes: @attributes),
         :ok <- github_account(user) do
      attrs = body.attributes

      case VersionControl.get_repo_connection_for_project(project.id) do
        nil -> connect(conn, project, user, attrs, body)
        existing -> reconnect(conn, existing, user, attrs, body)
      end
    end
  end

  defp connect(conn, project, user, attrs, body) do
    attrs =
      attrs
      |> Map.put("project_id", project.id)
      |> Map.put("accept", true)

    changeset =
      ProjectRepoConnection.create_changeset(%ProjectRepoConnection{}, attrs)

    with :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ),
         {:ok, _created} <-
           attrs
           |> VersionControl.create_github_connection(user)
           |> github_result(body),
         {:ok, repo_connection} <- fetch(project) do
      conn
      |> put_status(:created)
      |> render_connection(repo_connection)
    end
  end

  defp reconnect(conn, existing, user, attrs, body) do
    params = Map.put(attrs, "accept", true)

    changeset =
      existing
      |> ProjectRepoConnection.reconfigure_changeset(params)
      |> keep_fixed(attrs)

    with :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ),
         :ok <-
           existing
           |> VersionControl.reconfigure_github_connection(params, user)
           |> github_result(body),
         {:ok, repo_connection} <- refetch(existing) do
      render_connection(conn, repo_connection)
    end
  end

  defp keep_fixed(changeset, attrs) do
    Enum.reduce(@fixed, changeset, fn field, changeset ->
      sent = Map.get(attrs, Atom.to_string(field))

      if is_nil(sent) or sent == Map.fetch!(changeset.data, field) do
        changeset
      else
        Ecto.Changeset.add_error(
          changeset,
          field,
          "can't change on a reconnect; disconnect first",
          code: :not_allowed
        )
      end
    end)
  end

  @doc """
  Removes the connection, then the deploy workflow and secret from the repo.
  The project's files on the branch stay.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project} <- project(conn, :write_repo_connection),
         :ok <- github_enabled(),
         {:ok, repo_connection} <- fetch(project),
         {:ok, _removed} <-
           repo_connection
           |> VersionControl.remove_github_connection(
             conn.assigns.current_resource
           )
           |> removed() do
      send_resp(conn, :no_content, "")
    end
  end

  # Another request removed it since the lookup.
  defp removed({:ok, _} = ok), do: ok

  defp removed({:error, :delete_repo_connection, _, _}),
    do: {:error, :concurrent_edit}

  @doc """
  Starts the repo's pull workflow, which commits the project to the branch.
  Takes an optional `commit_message`.
  """
  @spec sync(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def sync(conn, _params) do
    body = conn.body_params
    user = conn.assigns.current_resource

    with {:ok, project} <- project(conn, :sync_repo_connection),
         :ok <- github_enabled(),
         {:ok, repo_connection} <- fetch(project),
         :ok <- Request.check_object(body),
         :ok <-
           Errors.refuse(
             Request.unknown_keys(body, [], [:commit_message]) ++
               commit_message_entries(body)
           ),
         :ok <-
           repo_connection
           |> VersionControl.initiate_sync(
             body["commit_message"] || default_message(user)
           )
           |> github_result(nil) do
      send_resp(conn, :accepted, "")
    end
  end

  defp commit_message_entries(%{"commit_message" => message})
       when not is_binary(message) and not is_nil(message),
       do: [Errors.entry([:commit_message], {"is invalid", code: :type})]

  defp commit_message_entries(_body), do: []

  defp default_message(%User{email: email}),
    do: "user #{email} initiated a sync from Lightning"

  # The service account is refused whatever project it names, so it never
  # learns which exist: the part of the rule that needs no project goes first.
  defp project(conn, action) do
    if Scope.operator?(conn.assigns.scope) do
      {:error, :forbidden}
    else
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        {:repo_connections, action}
      )
    end
  end

  defp fetch(%{project_id: project_id}), do: fetch(%{id: project_id})

  defp fetch(%{id: project_id}) do
    case VersionControl.get_repo_connection_for_project(project_id) do
      nil -> {:error, :not_found}
      repo_connection -> {:ok, repo_connection}
    end
  end

  # Gone since the lookup means another request disconnected it mid-write.
  defp refetch(repo_connection) do
    case fetch(repo_connection) do
      {:error, :not_found} -> {:error, :concurrent_edit}
      found -> found
    end
  end

  defp github_enabled do
    if VersionControl.github_enabled?(),
      do: :ok,
      else: {:error, Problem.new(:not_implemented)}
  end

  # Connecting writes to the repo with the caller's own GitHub token.
  defp github_account(%User{github_oauth_token: token}) when is_map(token),
    do: :ok

  defp github_account(_user), do: {:error, :forbidden}

  # What GitHub or the plan said, in the API's terms. The changeset errors are
  # the ones only the write finds, such as two connects racing for a branch.
  defp github_result(:ok, _body), do: :ok
  defp github_result({:ok, _} = ok, _body), do: ok

  defp github_result({:error, %Ecto.Changeset{} = changeset}, body),
    do:
      {:error,
       Errors.problem(changeset, %{},
         under: (body && body.attributes_under) || []
       )}

  defp github_result({:error, :branch_used_in_project_tree}, body),
    do:
      Errors.refuse([
        Errors.entry(
          ((body && body.attributes_under) || []) ++ [:branch],
          {"this branch is already linked to another project in the same project family; use a different branch",
           code: :tree_branch_conflict}
        )
      ])

  defp github_result({:error, %Message{}}, _body), do: {:error, :exceeds_limit}

  # The export pre-flight names colliding workflows or jobs in a plain string.
  defp github_result({:error, message}, _body) when is_binary(message),
    do: {:error, Problem.new(:invalid, errors: [])}

  defp github_result({:error, _github}, _body),
    do: {:error, Problem.new(:service_unavailable)}

  defp render_connection(conn, repo_connection) do
    render(conn, :show,
      repo_connection: repo_connection,
      problems: VersionControl.check_repo_connection(repo_connection)
    )
  end
end
