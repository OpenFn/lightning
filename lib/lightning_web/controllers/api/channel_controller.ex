defmodule LightningWeb.API.ChannelController do
  @moduledoc """
  A project's channels, on `/api/v3` only, since the bodies are resource
  documents.

      GET    /api/v3/projects/:project_id/channels
      GET    /api/v3/projects/:project_id/channels/:id
      PUT    /api/v3/projects/:project_id/channels/:id
      DELETE /api/v3/projects/:project_id/channels/:id

  Any member reads. Owners, admins and editors (and support users with no
  membership, where the project allows support access) create, replace and
  delete, as `Lightning.Policies.ProjectUsers` decides `:create_channel`,
  `:update_channel` and `:delete_channel`.

  The proxy itself, `/channels/:id`, is `LightningWeb.ChannelProxyPlug`.
  """
  use LightningWeb, :controller

  alias Lightning.Channels
  alias Lightning.Channels.Channel
  alias Lightning.Projects.Project
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug Version, v3: LightningWeb.API.V3.ChannelJSON

  plug AuthorizeAction,
       {:project_users, :access_project} when action in [:index, :show]

  plug AuthorizeAction,
       {:project_users, :update_channel} when action in [:update]

  plug AuthorizeAction,
       {:project_users, :delete_channel} when action in [:delete]

  @access_project {:project_users, :access_project}

  @attributes [
    :name,
    :destination_url,
    :enabled,
    :client_auth_method_ids,
    :destination_credential_id,
    :lock_version
  ]

  @doc "Lists a page of the project's channels, by name, with its totals."
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project
           ) do
      render(conn, "index.json",
        page:
          Channels.paginate_channels_for_project(
            project.id,
            Filters.page(params)
          ),
        totals: Channels.get_channel_stats_for_project(project.id),
        conn: conn
      )
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, entry} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access_project,
             Request.param(conn, "id"),
             &Channels.fetch_channel_for_project/2
           ) do
      render(conn, "show.json", entry: entry, conn: conn)
    end
  end

  @doc """
  Creates the channel under the path's id, or replaces the project's channel
  with that id. An id held by another project's channel answers 409
  `id_taken`. The body is the whole channel: a field left out takes its
  default (`enabled` true, no client auth methods, no destination credential).
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, project} <- target_project(conn),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- update_target(project, id),
         {:ok, body} <-
           Request.document(conn, "channels", attributes: @attributes, id: id),
         {:ok, attrs, refs} <- read_attributes(project, body) do
      case target do
        :new -> create(conn, project, id, attrs, refs)
        channel -> replace(conn, channel, attrs, refs)
      end
    end
  end

  # Creating and replacing both need the same role, so one permission decides
  # the route whether or not the channel exists.
  defp target_project(conn),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        {:project_users, :update_channel}
      )

  defp update_target(%Project{id: project_id}, id) do
    case Channels.get_channel(id,
           include: [:client_auth_methods, :destination_auth_method]
         ) do
      nil -> {:ok, :new}
      %Channel{project_id: ^project_id} = channel -> {:ok, channel}
      %Channel{} -> {:error, :id_taken}
    end
  end

  defp read_attributes(project, body) do
    attributes = body.attributes
    under = body.attributes_under

    {client_ids, client_entries} =
      uuid_list(attributes, "client_auth_method_ids", under)

    {credential_id, credential_entries} =
      optional_uuid(attributes, "destination_credential_id", under)

    {lock_version, lock_entries} = lock_version(attributes, under)

    refs =
      Channels.resolve_auth_references(project.id, client_ids, credential_id)

    reference_entries =
      for {id, index} <- Enum.with_index(client_ids),
          not MapSet.member?(refs.webhook_auth_method_ids, id),
          do:
            Errors.entry(
              under ++ [:client_auth_method_ids, index],
              Errors.not_visible()
            )

    reference_entries =
      if credential_id && is_nil(refs.project_credential_id),
        do:
          reference_entries ++
            [
              Errors.entry(
                under ++ [:destination_credential_id],
                Errors.not_visible()
              )
            ],
        else: reference_entries

    attrs = %{
      "name" => attributes["name"],
      "destination_url" => attributes["destination_url"],
      "enabled" => Map.get(attributes, "enabled", true),
      "project_id" => project.id
    }

    {:ok, attrs,
     %{
       client_ids: Enum.uniq(client_ids),
       project_credential_id: refs.project_credential_id,
       lock_version: lock_version,
       entries:
         body.entries ++
           client_entries ++
           credential_entries ++ lock_entries ++ reference_entries,
       under: under
     }}
  end

  defp uuid_list(attributes, key, under) do
    case Map.get(attributes, key, []) do
      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reduce({[], []}, fn {value, index}, {ids, entries} ->
          case Request.id({[], value}) do
            {:ok, id} ->
              {ids ++ [id], entries}

            {:error, _invalid} ->
              {ids,
               entries ++
                 [
                   Errors.entry(
                     under ++ [String.to_existing_atom(key), index],
                     {"is not a UUID", code: :type}
                   )
                 ]}
          end
        end)

      _other ->
        {[],
         [
           Errors.entry(
             under ++ [String.to_existing_atom(key)],
             {"is invalid", code: :type}
           )
         ]}
    end
  end

  defp optional_uuid(attributes, key, under) do
    case Map.get(attributes, key) do
      nil ->
        {nil, []}

      value ->
        case Request.id({[], value}) do
          {:ok, id} ->
            {id, []}

          {:error, _invalid} ->
            {nil,
             [
               Errors.entry(
                 under ++ [String.to_existing_atom(key)],
                 {"is not a UUID", code: :type}
               )
             ]}
        end
    end
  end

  defp lock_version(attributes, under) do
    case Map.get(attributes, "lock_version") do
      nil ->
        {nil, []}

      version when is_integer(version) ->
        {version, []}

      _other ->
        {nil,
         [Errors.entry(under ++ [:lock_version], {"is invalid", code: :type})]}
    end
  end

  defp create(conn, project, id, attrs, refs) do
    attrs =
      Map.merge(
        attrs,
        Channels.auth_method_attrs(
          %Channel{},
          refs.client_ids,
          refs.project_credential_id
        )
      )

    changeset = Channel.changeset(%Channel{id: id}, attrs)

    with :ok <- refuse(refs, changeset) do
      case Channels.create_channel(attrs,
             actor: conn.assigns.current_resource,
             id: id
           ) do
        {:ok, channel} ->
          {:ok, entry} =
            Channels.fetch_channel_for_project(project.id, channel.id)

          conn
          |> put_status(:created)
          |> render("show.json", entry: entry, conn: conn)

        {:error, %Ecto.Changeset{} = changeset} ->
          if Request.id_taken?(changeset),
            do: update(conn, conn.params),
            else: {:error, Errors.problem(changeset, %{}, under: refs.under)}
      end
    end
  end

  defp replace(conn, channel, attrs, refs) do
    attrs =
      Map.merge(
        attrs,
        Channels.auth_method_attrs(
          channel,
          refs.client_ids,
          refs.project_credential_id
        )
      )

    changeset = Channel.changeset(channel, attrs)

    with :ok <- refuse(refs, changeset),
         :ok <- check_lock_version(channel, refs.lock_version) do
      if unchanged?(changeset) do
        render_channel(conn, channel)
      else
        channel = put_lock_version(channel, refs.lock_version)

        case Channels.update_channel(channel, attrs,
               actor: conn.assigns.current_resource
             ) do
          {:ok, channel} ->
            render_channel(conn, channel)

          {:error, %Ecto.Changeset{} = changeset} ->
            {:error, Errors.problem(changeset, %{}, under: refs.under)}

          {:error, :concurrent_edit} ->
            {:error, :concurrent_edit}
        end
      end
    end
  end

  defp refuse(refs, changeset) do
    entries =
      if refs.entries == [],
        do: Errors.from_changeset(changeset, %{}, under: refs.under),
        else:
          refs.entries ++
            Errors.from_changeset(
              changeset_without_auth(changeset),
              %{},
              under: refs.under
            )

    Errors.refuse(entries)
  end

  # Once the auth ids themselves are refused, the join rows built from them
  # say nothing more, and their errors couldn't be placed in the request.
  defp changeset_without_auth(changeset) do
    %{
      changeset
      | changes:
          Map.drop(changeset.changes, [
            :client_auth_methods,
            :destination_auth_method
          ])
    }
  end

  defp check_lock_version(_channel, nil), do: :ok

  defp check_lock_version(%Channel{lock_version: version}, version), do: :ok

  defp check_lock_version(_channel, _version), do: {:error, :concurrent_edit}

  defp put_lock_version(channel, nil), do: channel
  defp put_lock_version(channel, version), do: %{channel | lock_version: version}

  defp unchanged?(changeset),
    do: Map.keys(changeset.changes) -- [:lock_version] == []

  defp render_channel(conn, channel) do
    with {:ok, entry} <-
           Channels.fetch_channel_for_project(channel.project_id, channel.id) do
      render(conn, "show.json", entry: entry, conn: conn)
    end
  end

  @doc """
  Deletes the channel and its whole request log at once. A request recorded
  while it deletes answers 409 `concurrent_edit`.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, %{channel: channel}} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :delete_channel},
             Request.param(conn, "id"),
             &Channels.fetch_channel_for_project/2
           ),
         {:ok, _channel} <-
           Channels.delete_channel(channel, actor: conn.assigns.current_resource) do
      send_resp(conn, :no_content, "")
    end
  end
end
