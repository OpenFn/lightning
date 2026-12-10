defmodule LightningWeb.API.ChannelController do
  @moduledoc """
  A project's channels, the proxies `LightningWeb.ChannelProxyPlug` serves at
  `/channels/:id`.

      GET    /api/projects/:project_id/channels
      GET    /api/projects/:project_id/channels/:id
      PUT    /api/projects/:project_id/channels/:id
      DELETE /api/projects/:project_id/channels/:id

  Reads are open to any member of the project, viewers included. Writes need
  an owner, admin or editor (`:create_channel`, `:update_channel` and
  `:delete_channel` in `Lightning.Policies.ProjectUsers`). Every route takes a
  person's token only: the service account is refused with 403, as the
  channel's audit trail records a user.

  `PUT` takes a flat object, as v2's other `PUT` routes do: `name`,
  `destination_url`, `enabled`, `client_auth_method_ids`,
  `destination_credential_id` and `lock_version`, plus an optional `id` that
  must match the path. It replaces the whole configuration, so a key left out
  takes its default: `enabled` is `true`, `client_auth_method_ids` is empty
  and `destination_credential_id` is `null`. It answers 201 when it creates
  the channel and 200 when it replaces it.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Channels
  alias Lightning.Validators
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :access_project} when action in [:index, :show]

  plug AuthorizeAction,
       {:project_users, :update_channel} when action in [:update]

  plug AuthorizeAction,
       {:project_users, :delete_channel} when action in [:delete]

  @read {:project_users, :access_project}
  @write {:project_users, :create_channel}
  @delete {:project_users, :delete_channel}

  @accepted [
    :id,
    :name,
    :destination_url,
    :enabled,
    :client_auth_method_ids,
    :destination_credential_id,
    :lock_version
  ]

  @types %{
    name: :string,
    destination_url: :string,
    enabled: :boolean,
    client_auth_method_ids: {:array, :binary_id},
    destination_credential_id: :binary_id,
    lock_version: :integer
  }

  def index(conn, params) do
    with :ok <- person(conn),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @read
           ) do
      page =
        Channels.paginate_channels_for_project(project.id, Filters.page(params))

      stats = Channels.get_channel_stats_for_project(project.id)

      render(conn, "index.json",
        page: page,
        stats: stats,
        filters: %{},
        conn: conn
      )
    end
  end

  def show(conn, _params) do
    with :ok <- person(conn),
         {:ok, entry} <- in_project(conn, @read) do
      render(conn, "show.json", entry: entry, conn: conn)
    end
  end

  def update(conn, _params) do
    with :ok <- person(conn),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @write
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, holder} <- holder(project.id, id),
         {:ok, entries} <- Request.check(conn, id, @accepted),
         {:ok, attrs} <- cast_body(conn.body_params, entries),
         {:ok, project_credential_id} <- references(project.id, attrs) do
      attrs = Map.put(attrs, :project_credential_id, project_credential_id)
      actor = conn.assigns.current_resource

      case holder do
        :free -> create(conn, project.id, id, attrs, actor)
        {:held, channel} -> replace(conn, project.id, channel, attrs, actor)
      end
    end
  end

  def delete(conn, _params) do
    with :ok <- person(conn),
         {:ok, %{channel: channel}} <- in_project(conn, @delete),
         {:ok, _channel} <-
           Channels.delete_channel_from_api(
             channel,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp create(conn, project_id, id, attrs, actor) do
    case Channels.create_channel_from_api(project_id, id, attrs, actor) do
      {:ok, _channel} ->
        {:ok, entry} = Channels.fetch_channel_for_project(project_id, id)

        conn
        |> put_status(:created)
        |> render("show.json", entry: entry, conn: conn)

      # Another request created it since the lookup: rerun so it meets it.
      {:error, %Ecto.Changeset{} = changeset} ->
        if Request.id_taken?(changeset),
          do: update(conn, conn.params),
          else: {:error, changeset}
    end
  end

  defp replace(conn, project_id, channel, attrs, actor) do
    with {:ok, _channel} <-
           Channels.replace_channel_from_api(channel, attrs, actor) do
      {:ok, entry} = Channels.fetch_channel_for_project(project_id, channel.id)
      render(conn, "show.json", entry: entry, conn: conn)
    end
  end

  # The channel API records a user in the audit trail, and the spec opens it
  # to personal access tokens only.
  defp person(%{assigns: %{current_resource: %User{}}}), do: :ok
  defp person(_conn), do: {:error, :forbidden}

  defp in_project(conn, permission) do
    Target.in_project(
      conn.assigns.scope,
      Request.param(conn, "project_id"),
      permission,
      Request.param(conn, "id"),
      &Channels.fetch_channel_for_project/2
    )
  end

  defp holder(project_id, id) do
    case Channels.channel_id_holder(project_id, id) do
      :taken -> {:error, :id_taken}
      holder -> {:ok, holder}
    end
  end

  defp cast_body(body, entries) do
    changeset =
      {%{}, @types}
      |> cast(body, Map.keys(@types))
      |> validate_required([:name, :destination_url])
      |> Validators.validate_name(:name)
      |> Validators.validate_url(:destination_url)
      |> validate_not_null(body, [:enabled, :client_auth_method_ids])

    with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)) do
      attrs = apply_changes(changeset)
      {:ok, Map.put_new(attrs, :client_auth_method_ids, [])}
    end
  end

  # `cast/3` takes an explicit null as "no value" for these, which would
  # quietly mean the default. Refuse it instead.
  defp validate_not_null(changeset, body, keys) do
    Enum.reduce(keys, changeset, fn key, changeset ->
      name = Atom.to_string(key)

      if is_map_key(body, name) and is_nil(body[name]),
        do: add_error(changeset, key, "can't be null", code: :type),
        else: changeset
    end)
  end

  defp references(project_id, attrs) do
    case Channels.resolve_api_references(
           project_id,
           attrs.client_auth_method_ids,
           attrs[:destination_credential_id]
         ) do
      {:ok, project_credential_id} ->
        {:ok, project_credential_id}

      {:error, refused} ->
        refused
        |> Enum.map(fn
          {key, index} -> Errors.entry([key, index], Errors.not_visible())
          key -> Errors.entry([key], Errors.not_visible())
        end)
        |> Errors.refuse()
    end
  end
end
