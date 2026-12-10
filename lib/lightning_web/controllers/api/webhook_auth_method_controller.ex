defmodule LightningWeb.API.WebhookAuthMethodController do
  @moduledoc """
  A project's webhook auth methods: the Basic auth or API key a webhook
  trigger's caller must present.

  Any member lists them; owners and admins read one, create, replace and
  delete (`{:project_users, :write_webhook_auth_method}`). A sandbox uses its
  parent's methods: listing in a sandbox lists the parent's, and creating,
  replacing or deleting there is 403 `forbidden`. They are written by people
  only, since each write is audited against a user, so the service account is
  refused.

  Secrets never come back, except the generated key of a new `api` method, in
  its 201 only.

  ## Examples

      GET /api/projects/a1b2c3d4-.../webhook_auth_methods
      PUT /api/projects/a1b2c3d4-.../webhook_auth_methods/e5f6a7b8-...
      {"name": "Partner key", "auth_type": "api"}
      DELETE /api/projects/a1b2c3d4-.../webhook_auth_methods/e5f6a7b8-...
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.WebhookAuthMethods
  alias Lightning.Workflows.WebhookAuthMethod
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  @write {:project_users, :write_webhook_auth_method}

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index]

  plug LightningWeb.Plugs.AuthorizeAction,
       @write when action in [:show, :update, :delete]

  @doc "A page of the project's methods (the parent's, in a sandbox), by name."
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page =
        WebhookAuthMethods.paginate_for_project(
          project.parent_id || project.id,
          Filters.page(params)
        )

      json(conn, %{
        data: Enum.map(page.entries, &method/1),
        meta: Helpers.page_meta(page),
        links: Helpers.pagination_links(conn, page, [])
      })
    end
  end

  @doc "One method, with the triggers using it. Its secret is never shown."
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, method} <- target(conn),
         :ok <- refuse_scheduled(method) do
      json(conn, %{data: method(method)})
    end
  end

  @doc """
  Creates the method at the path's id, or replaces the one there. A replace
  changes only `name`; `auth_type` and `username` can't change. Answers 201
  on create, 200 on replace.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params

    with {:ok, project} <- writable_project(conn),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, user} <- person(conn),
         :ok <- Request.check_object(body),
         :ok <-
           body
           |> Request.unknown_keys([], [
             :id,
             :name,
             :auth_type,
             :username,
             :password
           ])
           |> Errors.refuse() do
      case WebhookAuthMethods.fetch_for_project(project.id, id) do
        {:ok, method} -> replace(conn, method, body, user)
        {:error, :not_found} -> create(conn, project, id, body, user)
      end
    end
  end

  defp replace(conn, method, body, user) do
    with :ok <- refuse_scheduled(method),
         :ok <- refuse_changes(method, body),
         {:ok, method} <-
           WebhookAuthMethods.update_auth_method(
             method,
             Map.take(body, ["name"]),
             actor: user
           ) do
      json(conn, %{data: method(method)})
    end
  end

  defp create(conn, project, id, body, user) do
    if WebhookAuthMethods.id_in_use?(id) do
      {:error, :id_taken}
    else
      attrs =
        body
        |> Map.take(["name", "auth_type", "username", "password"])
        |> Map.put("project_id", project.id)

      with {:ok, method} <-
             WebhookAuthMethods.create_auth_method_at(id, attrs, actor: user) do
        data = method(%{method | triggers: []})

        data =
          if method.auth_type == :api,
            do: Map.put(data, :api_key, method.api_key),
            else: data

        conn
        |> put_status(:created)
        |> json(%{data: data})
      end
    end
  end

  @doc """
  Schedules the method for deletion and detaches it from every trigger and
  channel using it at once. 204; one already scheduled is 409.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, _project} <- writable_project(conn),
         {:ok, method} <- target(conn),
         {:ok, user} <- person(conn),
         :ok <- refuse_scheduled(method),
         {:ok, _method} <-
           WebhookAuthMethods.schedule_for_deletion(method, actor: user) do
      send_resp(conn, :no_content, "")
    end
  end

  defp target(conn) do
    Target.in_project(
      conn.assigns.scope,
      Request.param(conn, "project_id"),
      @write,
      Request.param(conn, "id"),
      &WebhookAuthMethods.fetch_for_project/2
    )
  end

  defp writable_project(conn) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @write
           ) do
      if project.parent_id, do: {:error, :forbidden}, else: {:ok, project}
    end
  end

  defp person(%{assigns: %{current_resource: %User{} = user}}), do: {:ok, user}
  defp person(_conn), do: {:error, :forbidden}

  defp refuse_scheduled(%WebhookAuthMethod{scheduled_deletion: nil}), do: :ok
  defp refuse_scheduled(_method), do: {:error, :scheduled_for_deletion}

  defp refuse_changes(method, body) do
    [
      {"auth_type", method.auth_type && Atom.to_string(method.auth_type)},
      {"username", method.username}
    ]
    |> Enum.filter(fn {key, stored} ->
      Map.has_key?(body, key) and body[key] != stored
    end)
    |> Enum.map(fn {key, _stored} ->
      Errors.entry([key], {"can't be changed", code: :not_allowed})
    end)
    |> then(fn entries ->
      if Map.has_key?(body, "password"),
        do:
          entries ++
            [
              Errors.entry(
                ["password"],
                {"can't be changed", code: :not_allowed}
              )
            ],
        else: entries
    end)
    |> Errors.refuse()
  end

  defp method(method) do
    %{
      id: method.id,
      name: method.name,
      auth_type: method.auth_type,
      username: if(method.auth_type == :basic, do: method.username),
      trigger_ids: Enum.map(method.triggers, & &1.id),
      inserted_at: method.inserted_at,
      updated_at: method.updated_at
    }
  end
end
