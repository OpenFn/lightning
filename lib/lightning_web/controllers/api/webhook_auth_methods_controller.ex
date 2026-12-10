defmodule LightningWeb.API.WebhookAuthMethodsController do
  @moduledoc """
  A project's webhook auth methods, and which of them a webhook trigger
  requires.

  Any project member may list them. Reading one, creating, replacing,
  deleting and attaching them to a trigger need owner or admin
  (`:write_webhook_auth_method`). A sandbox uses its parent's methods: its
  list shows the parent's, and writes in a sandbox answer 403 `forbidden`.
  Only a person may write, since every change is audited against a user.

      GET    /api/projects/:project_id/webhook_auth_methods
      GET    /api/projects/:project_id/webhook_auth_methods/:id
      PUT    /api/projects/:project_id/webhook_auth_methods/:id
      DELETE /api/projects/:project_id/webhook_auth_methods/:id
      PUT    /api/projects/:project_id/triggers/:id/webhook_auth_methods
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Projects.Project
  alias Lightning.WebhookAuthMethods
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @write {:project_users, :write_webhook_auth_method}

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
        data: Enum.map(page.entries, &resource(conn, project, &1)),
        links: Helpers.pagination_links(conn, page, %{})
      })
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, method} <- find(conn, @write) do
      json(conn, %{data: resource(conn, method.project_id, method)})
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params

    with {:ok, user} <- person(conn),
         {:ok, project} <- writable_project(conn),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         :ok <- Request.check_object(body),
         :ok <-
           refuse_unknown_keys(body, [
             "name",
             "auth_type",
             "username",
             "password"
           ]),
         {:ok, outcome, method} <-
           WebhookAuthMethods.put_auth_method(project.id, id, body, actor: user) do
      data =
        conn
        |> resource(project, method)
        |> maybe_put_key(outcome, method)

      conn
      |> put_status(if outcome == :created, do: :created, else: :ok)
      |> json(%{data: data})
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, user} <- person(conn),
         {:ok, _project} <- writable_project(conn),
         {:ok, method} <- find(conn, @write),
         {:ok, _deleted} <-
           WebhookAuthMethods.schedule_for_deletion(method, actor: user) do
      send_resp(conn, :no_content, "")
    end
  end

  @doc """
  Replaces the set of auth methods a webhook trigger requires. Body:
  `{"webhook_auth_method_ids": [...]}`, each an auth method of the project.
  Answers 200 with the trigger's id and its methods' ids.
  """
  @spec put_trigger_methods(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def put_trigger_methods(conn, _params) do
    body = conn.body_params

    with {:ok, user} <- person(conn),
         {:ok, project} <- writable_project(conn),
         {:ok, trigger_id} <- Request.id(Request.param(conn, "id")),
         {:ok, trigger} <-
           WebhookAuthMethods.fetch_trigger_for_project(project.id, trigger_id),
         :ok <- Request.check_object(body),
         :ok <- refuse_unknown_keys(body, ["webhook_auth_method_ids"]),
         {:ok, methods} <- methods_for(project.id, body),
         {:ok, trigger} <-
           WebhookAuthMethods.update_trigger_auth_methods(trigger, methods,
             actor: user
           ) do
      json(conn, %{
        data: %{
          trigger_id: trigger.id,
          webhook_auth_method_ids:
            trigger.webhook_auth_methods |> Enum.map(& &1.id) |> Enum.sort()
        }
      })
    end
  end

  defp methods_for(project_id, %{"webhook_auth_method_ids" => ids})
       when is_list(ids) do
    {uuids, bad} =
      ids
      |> Enum.with_index()
      |> Enum.split_with(fn {id, _i} ->
        is_binary(id) and Lightning.Validators.valid_uuid?(id)
      end)

    found =
      WebhookAuthMethods.list_by_ids(project_id, Enum.map(uuids, &elem(&1, 0)))

    found_ids = MapSet.new(found, & &1.id)

    missing =
      Enum.reject(uuids, fn {id, _i} -> MapSet.member?(found_ids, id) end)

    case bad ++ missing do
      [] ->
        {:ok, found}

      refused ->
        refused
        |> Enum.sort_by(&elem(&1, 1))
        |> Enum.map(fn {_id, index} ->
          Errors.entry(["webhook_auth_method_ids", index], Errors.not_visible())
        end)
        |> Errors.refuse()
    end
  end

  defp methods_for(_project_id, %{"webhook_auth_method_ids" => _not_a_list}),
    do:
      Errors.refuse([
        Errors.entry(
          ["webhook_auth_method_ids"],
          {"must be a list", code: :type}
        )
      ])

  defp methods_for(_project_id, _body),
    do:
      Errors.refuse([
        Errors.entry(
          ["webhook_auth_method_ids"],
          {"can't be blank", code: :required}
        )
      ])

  defp find(conn, permission) do
    Target.in_project(
      conn.assigns.scope,
      Request.param(conn, "project_id"),
      permission,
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
      if Project.sandbox?(project),
        do: {:error, :forbidden},
        else: {:ok, project}
    end
  end

  defp person(%{assigns: %{current_resource: %User{} = user}}), do: {:ok, user}
  defp person(_conn), do: {:error, :forbidden}

  defp refuse_unknown_keys(body, accepted) do
    body
    |> Map.keys()
    |> Enum.reject(&(&1 in accepted))
    |> Enum.map(
      &Errors.entry(
        [&1],
        {"is not a key this route accepts", code: :unknown_key}
      )
    )
    |> Errors.refuse()
  end

  defp maybe_put_key(data, :created, %{auth_type: :api, api_key: key}),
    do: put_in(data, [:attributes, :api_key], key)

  defp maybe_put_key(data, _outcome, _method), do: data

  defp resource(conn, %Project{id: project_id}, method),
    do: resource(conn, project_id, method)

  defp resource(_conn, project_id, method) do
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
          LightningWeb.Endpoint.url() <>
            "/api/projects/#{project_id}/webhook_auth_methods/#{method.id}"
      }
    }
  end
end
