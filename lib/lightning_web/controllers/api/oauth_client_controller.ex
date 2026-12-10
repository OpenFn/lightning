defmodule LightningWeb.API.OauthClientController do
  @moduledoc """
  OAuth clients: the app registration (client id and secret, endpoints and
  scopes) that `oauth` credentials authorise against.

      GET    /api/oauth_clients
      GET    /api/projects/:project_id/oauth_clients
      PUT    /api/oauth_clients/:id
      DELETE /api/oauth_clients/:id

  A client belongs to the person who registered it, who may link it to
  projects where they are an editor or above. A superuser may make it
  global, which lists it in every project. `client_secret` is never returned.

  `Lightning.OauthClients` writes on behalf of a person, so the service
  account may list a project's clients but not write one.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Credentials.OauthClient
  alias Lightning.OauthClients
  alias Lightning.Policies.Permissions
  alias Lightning.Policies.ProjectUsers
  alias Lightning.Scope
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :list_project_credentials}
       when action == :index and is_map_key(conn.params, "project_id")

  plug AuthorizeAction,
       {:credentials, :write_oauth_client}
       when action != :index or not is_map_key(conn.params, "project_id")

  @fields ~w(name client_id client_secret authorization_endpoint token_endpoint
             revocation_endpoint userinfo_endpoint introspection_endpoint
             scopes_doc_url mandatory_scopes optional_scopes)

  @accepted Enum.map(@fields, &String.to_atom/1) ++ [:id, :global, :project_ids]

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, %{"project_id" => _}) do
    with {:ok, project} <-
           LightningWeb.API.Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ) do
      json(conn, %{data: Enum.map(OauthClients.list_clients(project), &client/1)})
    end
  end

  def index(conn, _params) do
    with :ok <- person(conn) do
      list_own(conn)
    end
  end

  defp list_own(conn) do
    json(conn, %{
      data:
        Enum.map(
          OauthClients.list_clients(conn.assigns.current_resource),
          &client/1
        )
    })
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    actor = conn.assigns.current_resource
    body = conn.body_params

    with :ok <- person(conn),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- target(id, actor),
         :ok <- Request.check_object(body),
         {project_entries, project_ids} <- check_projects(body, target, conn),
         :ok <-
           Errors.refuse(
             Request.unknown_keys(body, [], @accepted) ++
               global_entries(body, actor) ++ project_entries
           ) do
      attrs =
        body
        |> Map.take(["global" | @fields])
        |> Map.put("project_oauth_clients", links(target, project_ids))

      opts = [allow_global: superuser?(actor)]

      case target do
        :new ->
          with {:ok, client} <-
                 OauthClients.create_client(
                   Map.put(attrs, "user_id", actor.id),
                   actor,
                   [id: id] ++ opts
                 ) do
            conn
            |> put_status(:created)
            |> json(%{data: client(OauthClients.get_client(client.id))})
          end

        client ->
          with {:ok, client} <-
                 refusal(OauthClients.update_client(client, attrs, actor, opts)) do
            json(conn, %{data: client(OauthClients.get_client(client.id))})
          end
      end
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    actor = conn.assigns.current_resource

    with :ok <- person(conn),
         {:ok, client} <- owned(Request.param(conn, "id"), actor),
         {:ok, _deleted} <- refusal(OauthClients.delete_client(client, actor)) do
      send_resp(conn, :no_content, "")
    end
  end

  defp person(conn),
    do:
      Permissions.permit(
        :credentials,
        :write_oauth_client,
        conn.assigns.scope,
        nil
      )

  # Only the owner may delete, so nobody learns whether another id exists.
  defp owned(param, actor) do
    with {:ok, id} <- Request.id(param),
         %OauthClient{user_id: owner_id} = client when owner_id == actor.id <-
           OauthClients.get_client(id) do
      {:ok, client}
    else
      _refused -> {:error, :forbidden}
    end
  end

  # Anyone who may own a client may create one, so a free id is a create. An
  # id held by someone else's client is 403, even one the caller can see.
  defp target(id, actor) do
    case OauthClients.get_client(id) do
      nil ->
        {:ok, :new}

      %OauthClient{user_id: owner_id} = client when owner_id == actor.id ->
        {:ok, client}

      _theirs ->
        {:error, :forbidden}
    end
  end

  defp refusal({:error, :unauthorized}), do: {:error, :forbidden}
  defp refusal(result), do: result

  defp superuser?(%User{role: :superuser}), do: true
  defp superuser?(_actor), do: false

  defp global_entries(%{"global" => true}, actor) do
    if superuser?(actor),
      do: [],
      else: [
        Errors.entry(
          [:global],
          {"only a superuser may make a client global", code: :not_allowed}
        )
      ]
  end

  defp global_entries(_body, _actor), do: []

  # Links are only ever added, as on credentials: a project the client is
  # already linked to stays even if the body leaves it out.
  defp check_projects(%{"project_ids" => ids}, target, conn) when is_list(ids) do
    held = held_project_ids(target)

    results =
      ids
      |> Enum.with_index()
      |> Enum.map(fn {id, index} ->
        {index, id, check_project(id, held, conn)}
      end)

    {for(
       {index, _id, {:error, error}} <- results,
       do: Errors.entry([:project_ids, index], error)
     ), Enum.uniq(for {_index, id, :add} <- results, do: id)}
  end

  defp check_projects(%{"project_ids" => _}, _target, _conn),
    do: {[Errors.entry([:project_ids], {"is invalid", code: :type})], []}

  defp check_projects(_body, _target, _conn), do: {[], []}

  defp check_project(id, held, conn) when is_binary(id) do
    if id in held do
      :held
    else
      case Request.id({[:project_ids], id}) do
        {:ok, id} -> project_refusal(Scope.fetch(conn.assigns.scope, id))
        _invalid -> {:error, Errors.not_visible()}
      end
    end
  end

  defp check_project(_id, _held, _conn),
    do: {:error, {"is invalid", code: :type}}

  defp project_refusal({:ok, project_scope}) do
    case ProjectUsers.authorize(
           :create_project_credential,
           project_scope,
           project_scope.project
         ) do
      true ->
        :add

      {:error, :no_standing} ->
        {:error, Errors.not_visible()}

      _refused ->
        {:error, {"you may not link a client to this project", code: :no_access}}
    end
  end

  defp project_refusal(_missing), do: {:error, Errors.not_visible()}

  defp held_project_ids(:new), do: []

  defp held_project_ids(%OauthClient{project_oauth_clients: links}),
    do: Enum.map(links, & &1.project_id)

  defp links(:new, project_ids),
    do: Enum.map(project_ids, &%{"project_id" => &1})

  defp links(%OauthClient{project_oauth_clients: held}, project_ids),
    do:
      Enum.map(held, &%{"id" => &1.id, "project_id" => &1.project_id}) ++
        Enum.map(project_ids, &%{"project_id" => &1})

  defp client(%OauthClient{} = client) do
    client
    |> Map.take([
      :id,
      :name,
      :client_id,
      :authorization_endpoint,
      :token_endpoint,
      :revocation_endpoint,
      :userinfo_endpoint,
      :introspection_endpoint,
      :scopes_doc_url,
      :mandatory_scopes,
      :optional_scopes,
      :global,
      :user_id,
      :inserted_at,
      :updated_at
    ])
    |> Map.put(:project_ids, project_ids(client))
  end

  defp project_ids(%OauthClient{project_oauth_clients: links})
       when is_list(links),
       do: links |> Enum.map(& &1.project_id) |> Enum.sort()

  defp project_ids(%OauthClient{projects: projects}) when is_list(projects),
    do: projects |> Enum.map(& &1.id) |> Enum.sort()

  defp project_ids(_client), do: []
end
