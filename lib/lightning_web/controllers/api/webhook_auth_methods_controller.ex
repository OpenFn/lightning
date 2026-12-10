defmodule LightningWeb.API.WebhookAuthMethodsController do
  @moduledoc """
  A project's webhook auth methods: the usernames and passwords, or API keys,
  its webhook triggers can require.

  Any member may list them. Reading one, creating, replacing and deleting need
  owner or admin (`:write_webhook_auth_method`). A sandbox uses its parent's
  methods: listing in a sandbox lists the parent's, and every write in a
  sandbox answers 403 `forbidden`.

  Secrets never come back, except the whole API key in the 201 that creates
  an `api` method.
  """
  use LightningWeb, :controller

  alias Lightning.WebhookAuthMethods
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback LightningWeb.API.FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @write {:project_users, :write_webhook_auth_method}

  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page =
        project
        |> owner_of_methods()
        |> WebhookAuthMethods.paginate_for_project(Filters.page(params))

      json(conn, %{
        data: Enum.map(page.entries, &method(conn, project, &1)),
        links: LightningWeb.API.Helpers.pagination_links(conn, page, %{})
      })
    end
  end

  def show(conn, _params) do
    with {:ok, project} <- project(conn, @write),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, method} <-
           WebhookAuthMethods.fetch_for_project(owner_of_methods(project), id) do
      json(conn, %{data: method(conn, project, method)})
    end
  end

  def update(conn, _params) do
    body = conn.body_params

    with {:ok, project} <- project(conn, @write),
         :ok <- refuse_in_sandbox(project),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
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
           |> Errors.refuse(),
         {:ok, status, method} <-
           WebhookAuthMethods.put_auth_method(project, id, body,
             actor: conn.assigns.current_resource
           ) do
      data = method(conn, project, method)

      data =
        if status == :created and method.auth_type == :api,
          do: put_in(data, [:attributes, :api_key], method.api_key),
          else: data

      conn
      |> put_status(if status == :created, do: :created, else: :ok)
      |> json(%{data: data})
    end
  end

  def delete(conn, _params) do
    with {:ok, project} <- project(conn, @write),
         :ok <- refuse_in_sandbox(project),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, method} <- WebhookAuthMethods.fetch_for_project(project, id),
         {:ok, _method} <-
           WebhookAuthMethods.schedule_for_deletion(method,
             actor: conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp project(conn, permission),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        permission
      )

  # A sandbox has no methods of its own; it uses its parent's.
  defp owner_of_methods(project), do: WebhookAuthMethods.methods_owner(project)

  defp refuse_in_sandbox(%{parent_id: nil}), do: :ok
  defp refuse_in_sandbox(_sandbox), do: {:error, :forbidden}

  defp method(conn, project, method) do
    %{
      type: "webhook_auth_methods",
      id: method.id,
      attributes: %{
        name: method.name,
        auth_type: method.auth_type,
        username: if(method.auth_type == :basic, do: method.username),
        api_key_last_characters:
          if(method.auth_type == :api and is_binary(method.api_key),
            do: String.slice(method.api_key, -5, 5)
          ),
        triggers:
          Enum.map(method.triggers, &%{id: &1.id, workflow_id: &1.workflow_id}),
        inserted_at: method.inserted_at,
        updated_at: method.updated_at
      },
      relationships: %{},
      links: %{
        self:
          url(
            conn,
            ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}"
          )
      }
    }
  end
end
