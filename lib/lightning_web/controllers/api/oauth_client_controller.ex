defmodule LightningWeb.API.OauthClientController do
  @moduledoc """
  OAuth clients: the app registration (client id and secret, endpoints and
  scopes) that `oauth` credentials use to get tokens.

      GET /api/oauth_clients
      GET /api/projects/:project_id/oauth_clients
      PUT /api/oauth_clients/:id
      DELETE /api/oauth_clients/:id

  A client belongs to the person who created it. Its owner may link it to
  projects where they are an editor or above, and only a superuser may make
  it global, which lists it in every project. `client_secret` is never
  returned. Writing is for people only: a client records its owner.
  """
  use LightningWeb, :controller

  import LightningWeb.API.Helpers, only: [pagination_links: 3]

  alias Lightning.Accounts.User
  alias Lightning.OauthClients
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
       {:project_users, :list_project_credentials}
       when action == :index

  plug AuthorizeAction,
       {:credentials, :list_credentials}
       when action in [:update, :delete]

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
  Without a project, the caller's own clients and the global ones; with one,
  the clients linked to it and the global ones. Paged.
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, %{"project_id" => _} = params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :list_project_credentials}
           ) do
      list(conn, project, params)
    end
  end

  def index(conn, params) do
    case conn.assigns.current_resource do
      %User{} = user -> list(conn, user, params)
      _service_account -> {:error, :forbidden}
    end
  end

  defp list(conn, owner_or_project, params) do
    page = OauthClients.paginate_clients(owner_or_project, Filters.page(params))

    json(conn, %{
      data: Enum.map(page.entries, &client_data/1),
      links: pagination_links(conn, page, %{})
    })
  end

  @doc """
  Creates the client under the path's id, or replaces the one that has it.
  `project_ids`, when sent, is the client's whole list of projects. Leaving
  `client_secret` out of a replace keeps it. Answers 201 on create and 200 on
  replace.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope
    body = conn.body_params

    with {:ok, user} <- person(conn),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- target(id, user),
         {:ok, key_entries} <- Request.check(conn, id, @accepted),
         {link_entries, links} = links(body, target, scope),
         :ok <-
           Errors.refuse(
             key_entries ++ global_entries(body, scope) ++ link_entries
           ) do
      attrs =
        body
        |> Map.take(Enum.map([:global | @fields], &Atom.to_string/1))
        |> drop_blank_secret(target)
        |> then(fn attrs ->
          if links,
            do: Map.put(attrs, "project_oauth_clients", links),
            else: attrs
        end)

      opts = [allow_global: scope.instance_role == :superuser]
      write(conn, target, id, attrs, user, opts)
    end
  end

  defp write(conn, :new, id, attrs, user, opts) do
    attrs = Map.put(attrs, "user_id", user.id)

    with {:ok, client} <-
           OauthClients.create_client(attrs, user, [{:id, id} | opts]) do
      conn
      |> put_status(:created)
      |> json(%{data: client_data(OauthClients.get_client(client.id))})
    end
  end

  defp write(conn, client, _id, attrs, user, opts) do
    with {:ok, client} <- OauthClients.update_client(client, attrs, user, opts) do
      json(conn, %{data: client_data(OauthClients.get_client(client.id))})
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, user} <- person(conn),
         {:ok, client} <- owned(Request.param(conn, "id"), user),
         {:ok, _deleted} <- OauthClients.delete_client(client, user) do
      send_resp(conn, :no_content, "")
    end
  end

  defp person(conn) do
    case conn.assigns.current_resource do
      %User{} = user -> {:ok, user}
      _service_account -> {:error, :forbidden}
    end
  end

  # Anyone may create a client, so an unknown id is a create. One that names
  # someone else's client is refused, as is deleting a client nobody owns.
  defp target(id, user) do
    case OauthClients.get_client(id) do
      nil -> {:ok, :new}
      %{user_id: owner_id} = client when owner_id == user.id -> {:ok, client}
      _someone_elses -> {:error, :forbidden}
    end
  end

  # Nobody may delete every client, so only an owner learns anything: an id
  # that is malformed, unknown or someone else's is 403 alike.
  defp owned(param, user) do
    with {:ok, id} <- Request.id(param),
         {:ok, %{} = client} <- target(id, user) do
      {:ok, client}
    else
      _refused -> {:error, :forbidden}
    end
  end

  defp drop_blank_secret(attrs, :new), do: attrs

  defp drop_blank_secret(attrs, _client) do
    case attrs do
      %{"client_secret" => secret} when secret in [nil, ""] ->
        Map.delete(attrs, "client_secret")

      _ ->
        attrs
    end
  end

  defp global_entries(%{"global" => true}, %Scope{instance_role: :superuser}),
    do: []

  defp global_entries(%{"global" => true}, _scope),
    do: [
      Errors.entry(
        [:global],
        {"only a superuser may make a client global", code: :not_allowed}
      )
    ]

  defp global_entries(_body, _scope), do: []

  # The whole list of links, with the ids of the links the client already
  # holds so they are kept, and those left out marked for deletion. Only new
  # links need the caller to be an editor or above in the project.
  defp links(%{"project_ids" => ids}, target, scope) when is_list(ids) do
    held = held_links(target)

    shaped =
      ids
      |> Enum.with_index()
      |> Enum.map(fn {id, index} ->
        {index, Request.id({[:project_ids, index], id})}
      end)

    new_ids = for {_i, {:ok, id}} <- shaped, not Map.has_key?(held, id), do: id
    scopes = Scope.fetch_all(scope, new_ids)
    entries = Enum.flat_map(shaped, &shaped_entries(&1, held, scopes))
    kept = Enum.uniq(for {_i, {:ok, id}} <- shaped, do: id)

    {entries, kept_links(kept, held) ++ dropped_links(kept, held)}
  end

  defp links(%{"project_ids" => _not_a_list}, _target, _scope),
    do: {[Errors.entry([:project_ids], {"is invalid", code: :type})], nil}

  defp links(_body, _target, _scope), do: {[], nil}

  # A project the caller has no standing in is named as missing, the same as
  # one that doesn't exist.
  defp link_refusal(index, project_scope) do
    case ProjectUsers.authorize(
           :create_project_credential,
           project_scope,
           project_scope.project
         ) do
      true ->
        []

      {:error, :no_standing} ->
        [link_entry(index, Errors.not_visible())]

      _refused ->
        [
          link_entry(
            index,
            {"you may not link a client to this project", code: :no_access}
          )
        ]
    end
  end

  defp held_links(:new), do: %{}

  defp held_links(client),
    do: Map.new(client.project_oauth_clients, &{&1.project_id, &1.id})

  defp shaped_entries({index, {:error, _invalid}}, _held, _scopes),
    do: [link_entry(index, Errors.not_visible())]

  defp shaped_entries({index, {:ok, id}}, held, scopes) do
    cond do
      Map.has_key?(held, id) -> []
      is_nil(scopes[id]) -> [link_entry(index, Errors.not_visible())]
      true -> link_refusal(index, scopes[id])
    end
  end

  defp kept_links(kept, held) do
    Enum.map(kept, fn project_id ->
      case held do
        %{^project_id => link_id} ->
          %{"id" => link_id, "project_id" => project_id}

        _ ->
          %{"project_id" => project_id}
      end
    end)
  end

  defp dropped_links(kept, held) do
    for {project_id, link_id} <- held,
        project_id not in kept,
        do: %{"id" => link_id, "project_id" => project_id, "delete" => "true"}
  end

  defp link_entry(index, error), do: Errors.entry([:project_ids, index], error)

  defp client_data(client) do
    %{
      id: client.id,
      name: client.name,
      client_id: client.client_id,
      authorization_endpoint: client.authorization_endpoint,
      token_endpoint: client.token_endpoint,
      revocation_endpoint: client.revocation_endpoint,
      userinfo_endpoint: client.userinfo_endpoint,
      introspection_endpoint: client.introspection_endpoint,
      scopes_doc_url: client.scopes_doc_url,
      mandatory_scopes: client.mandatory_scopes,
      optional_scopes: client.optional_scopes,
      global: client.global,
      user_id: client.user_id,
      project_ids: Enum.map(client.project_oauth_clients, & &1.project_id),
      inserted_at: client.inserted_at,
      updated_at: client.updated_at
    }
  end
end
