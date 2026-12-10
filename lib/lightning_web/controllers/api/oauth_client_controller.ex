defmodule LightningWeb.API.OauthClientController do
  @moduledoc """
  OAuth clients: the app registrations (client id and secret, endpoints and
  scopes) that `oauth` credentials authorise against.

      GET    /api/oauth_clients
      GET    /api/projects/:project_id/oauth_clients
      PUT    /api/oauth_clients/:id
      DELETE /api/oauth_clients/:id

  A client belongs to the person who registered it. Its owner can link it to
  projects where they are an editor or above, and a superuser can make it
  global, which lists it in every project. `client_secret` is never returned.

  Writes are for people only: `Lightning.OauthClients` records the owner as
  the actor, so the service account hears 403 `forbidden`. Anyone but the
  owner hears 403 for a client, whether or not it exists.
  """
  use LightningWeb, :controller

  alias Lightning.OauthClients
  alias Lightning.Policies.Permissions
  alias Lightning.Policies.ProjectUsers
  alias Lightning.Scope
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:credentials, :list_credentials} when action == :index

  plug AuthorizeAction,
       {:credentials, :write_oauth_client} when action in [:update, :delete]

  @fields [
    :name,
    :client_id,
    :client_secret,
    :authorization_endpoint,
    :token_endpoint,
    :revocation_endpoint,
    :userinfo_endpoint,
    :introspection_endpoint,
    :scopes_doc_url,
    :mandatory_scopes,
    :optional_scopes
  ]

  @accepted [:id, :global, :project_ids | @fields]

  @doc """
  Without a project, lists the caller's own clients and the global ones. With
  one, lists the clients linked to it and the global ones, to anyone who may
  list its credentials. Paged.
  """
  def index(conn, %{"project_id" => _} = params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ) do
      list(conn, project, params, %{project_id: project.id})
    end
  end

  def index(conn, params) do
    scope = conn.assigns.scope

    with :ok <- Permissions.permit(:credentials, :list_credentials, scope, nil) do
      list(conn, scope.actor, params, %{})
    end
  end

  defp list(conn, subject, params, filters) do
    page = OauthClients.paginate_clients(subject, Filters.page(params))

    json(conn, %{
      oauth_clients: Enum.map(page.entries, &client_data/1),
      errors: %{},
      links: LightningWeb.API.Helpers.pagination_links(conn, page, filters)
    })
  end

  @doc """
  Registers the client under the path's id, or replaces the one the caller
  owns. `project_ids` is the whole list of linked projects; each new one needs
  the caller to be an editor or above there. `global` needs a superuser.
  Leaving `client_secret` out of a replace keeps it.
  """
  def update(conn, _params) do
    scope = conn.assigns.scope
    body = conn.body_params

    with {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- update_target(id, scope),
         {:ok, key_entries} <- Request.check(conn, id, @accepted),
         {link_entries, links} = links(body, target, scope),
         :ok <-
           Errors.refuse(
             key_entries ++ global_entries(body, scope) ++ link_entries
           ) do
      attrs =
        body
        |> Map.take(Enum.map(@fields ++ [:global], &Atom.to_string/1))
        |> Map.put("project_oauth_clients", links)

      opts = [allow_global: Map.has_key?(body, "global")]
      actor = conn.assigns.current_resource

      case target do
        :new ->
          attrs
          |> Map.put("user_id", actor.id)
          |> OauthClients.create_client(actor, [{:id, id} | opts])
          |> respond(conn, :created)

        client ->
          client
          |> OauthClients.update_client(attrs, actor, opts)
          |> respond(conn, :ok)
      end
    end
  end

  defp respond({:ok, client}, conn, status) do
    conn
    |> put_status(status)
    |> json(%{oauth_client: client_data(OauthClients.get_client(client.id))})
  end

  defp respond({:error, %Ecto.Changeset{} = changeset}, _conn, _status),
    do:
      {:error, Errors.problem(changeset, %{project_oauth_clients: :project_ids})}

  defp respond(error, _conn, _status), do: error

  defp update_target(id, scope) do
    case OauthClients.get_client(id) do
      nil ->
        with :ok <-
               Permissions.permit(:credentials, :list_credentials, scope, nil),
             do: {:ok, :new}

      client ->
        with :ok <-
               Permissions.permit(
                 :credentials,
                 :write_oauth_client,
                 scope,
                 client
               ),
             do: {:ok, client}
    end
  end

  defp global_entries(%{"global" => global}, _scope) when not is_boolean(global),
    do: [Errors.entry([:global], {"is invalid", code: :type})]

  defp global_entries(%{"global" => true}, scope) do
    case Permissions.permit(:credentials, :make_oauth_client_global, scope, nil) do
      :ok ->
        []

      _refused ->
        [
          Errors.entry(
            [:global],
            {"only a superuser may make a client global", code: :not_allowed}
          )
        ]
    end
  end

  defp global_entries(_body, _scope), do: []

  # The list of links replaces the client's. A link the client already holds
  # keeps its id so it isn't recreated; a new one needs editor or above.
  defp links(%{"project_ids" => ids}, target, scope) when is_list(ids) do
    held = held_links(target)

    new_ids =
      for id <- ids, is_binary(id), not Map.has_key?(held, id), do: id

    scopes =
      Scope.fetch_all(
        scope,
        for(id <- new_ids, match?({:ok, _}, Ecto.UUID.cast(id)), do: id)
      )

    results =
      ids
      |> Enum.with_index()
      |> Enum.map(fn {id, index} ->
        cond do
          not is_binary(id) ->
            {:error,
             Errors.entry([:project_ids, index], {"is invalid", code: :type})}

          Map.has_key?(held, id) ->
            {:ok, %{"id" => held[id], "project_id" => id}}

          refusal = link_refusal(scopes[id]) ->
            {:error, Errors.entry([:project_ids, index], refusal)}

          true ->
            {:ok, %{"project_id" => id}}
        end
      end)

    {for({:error, entry} <- results, do: entry),
     results
     |> Enum.flat_map(fn
       {:ok, link} -> [link]
       _ -> []
     end)
     |> Enum.uniq_by(& &1["project_id"])}
  end

  defp links(%{"project_ids" => _}, _target, _scope),
    do: {[Errors.entry([:project_ids], {"is invalid", code: :type})], []}

  defp links(_body, target, _scope),
    do:
      {[],
       Enum.map(held_links(target), fn {project_id, id} ->
         %{"id" => id, "project_id" => project_id}
       end)}

  defp held_links(:new), do: %{}

  defp held_links(client),
    do: Map.new(client.project_oauth_clients, &{&1.project_id, &1.id})

  defp link_refusal(nil), do: Errors.not_visible()

  defp link_refusal(project_scope) do
    case ProjectUsers.authorize(
           :create_project_credential,
           project_scope,
           project_scope.project
         ) do
      true -> nil
      {:error, :no_standing} -> Errors.not_visible()
      _refused -> {"you may not link a client to this project", code: :no_access}
    end
  end

  @doc """
  Deletes a client the caller owns. Credentials that used it stay, but can't
  get new tokens until they are given another client.
  """
  def delete(conn, _params) do
    with {:ok, client} <-
           Target.record(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:credentials, :write_oauth_client},
             &fetch/1
           ),
         {:ok, _client} <-
           OauthClients.delete_client(client, conn.assigns.current_resource) do
      send_resp(conn, :no_content, "")
    end
  end

  defp fetch(id) do
    case OauthClients.get_client(id) do
      nil -> {:error, :not_found}
      client -> {:ok, client}
    end
  end

  defp client_data(client) do
    client
    |> Map.take([:id, :global, :user_id, :inserted_at, :updated_at | @fields])
    |> Map.delete(:client_secret)
    |> Map.put(
      :project_ids,
      Enum.map(client.project_oauth_clients, & &1.project_id)
    )
  end
end
