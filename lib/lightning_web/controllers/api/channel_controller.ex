defmodule LightningWeb.API.ChannelController do
  @moduledoc """
  A project's channels: the proxies that forward requests sent to
  `/channels/:id` on to a destination.

      GET    /api/projects/:project_id/channels
      GET    /api/projects/:project_id/channels/:id
      PUT    /api/projects/:project_id/channels/:id
      DELETE /api/projects/:project_id/channels/:id

  Reading needs standing on the project; writing needs the editor role or
  above (`Lightning.Policies.Channels`).
  """
  use LightningWeb, :controller

  alias Lightning.Channels
  alias Lightning.Channels.Channel
  alias Lightning.Projects.Project
  alias LightningWeb.API.ChannelJSON
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:channels, :access_channels} when action in [:index, :show]

  plug AuthorizeAction,
       {:channels, :write_channel} when action in [:update, :delete]

  @access {:channels, :access_channels}
  @write {:channels, :write_channel}

  @accepted [
    :id,
    :name,
    :destination_url,
    :enabled,
    :client_auth_method_ids,
    :destination_credential_id,
    :lock_version
  ]

  @not_found {"names nothing in this project", code: :not_found}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access
           ) do
      page =
        Channels.paginate_channels_for_project(project.id, Filters.page(params))

      totals = Channels.get_channel_stats_for_project(project.id)

      json(conn, ChannelJSON.index(conn, page, totals))
    end
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, entry} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @access,
             Request.param(conn, "id"),
             &Channels.fetch_channel_with_stats/2
           ) do
      json(conn, %{data: ChannelJSON.channel(conn, entry)})
    end
  end

  @doc """
  Creates the channel under the path's id in the project, or replaces the
  project's channel that has it. The body is the channel's whole
  configuration: an optional field left out takes its default (`enabled`
  true, no client auth methods, no destination credential).
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @write
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, target} <- update_target(project, id),
         {:ok, entries} <- Request.check(conn, id, @accepted) do
      {refs, ref_entries} = read_refs(project, conn.body_params)
      write(conn, project, id, target, refs, entries ++ ref_entries)
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, channel} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @write,
             Request.param(conn, "id"),
             &Channels.fetch_channel_for_update/2
           ),
         {:ok, _channel} <-
           Channels.delete_channel(channel,
             actor: conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp update_target(%Project{id: project_id}, id) do
    case Channels.get_channel(id,
           include: [:client_auth_methods, :destination_auth_method]
         ) do
      nil -> {:ok, :new}
      %Channel{project_id: ^project_id} = channel -> {:ok, channel}
      %Channel{} -> {:error, :id_taken}
    end
  end

  defp write(conn, project, id, target, refs, entries) do
    body = conn.body_params

    attrs = %{
      "project_id" => project.id,
      "name" => body["name"],
      "destination_url" => body["destination_url"],
      "enabled" => Map.get(body, "enabled", true)
    }

    {lock_version, lock_entries} = read_lock_version(body)
    entries = entries ++ lock_entries

    case target do
      :new -> create(conn, project, id, attrs, refs, entries)
      channel -> replace(conn, channel, attrs, refs, lock_version, entries)
    end
  end

  defp create(conn, _project, id, attrs, refs, entries) do
    attrs = Map.merge(attrs, nested_attrs(%Channel{}, refs))
    changeset = Channel.changeset(%Channel{id: id}, attrs)

    with :ok <- Errors.refuse(entries ++ top_level_entries(changeset)) do
      case Channels.create_channel(attrs,
             actor: conn.assigns.current_resource,
             id: id
           ) do
        {:ok, channel} ->
          conn |> put_status(:created) |> render_channel(channel)

        # Someone else created it since the lookup. Rerun the request so it
        # meets that channel.
        {:error, %Ecto.Changeset{} = changeset} ->
          if Request.id_taken?(changeset),
            do: update(conn, conn.params),
            else: {:error, changeset}
      end
    end
  end

  defp replace(conn, channel, attrs, refs, lock_version, entries) do
    attrs = Map.merge(attrs, nested_attrs(channel, refs))
    changeset = Channel.changeset(channel, attrs)

    with :ok <- Errors.refuse(entries ++ top_level_entries(changeset)) do
      cond do
        lock_version not in [nil, channel.lock_version] ->
          {:error, :concurrent_edit}

        unchanged?(changeset) ->
          render_channel(conn, channel)

        true ->
          channel = %{
            channel
            | lock_version: lock_version || channel.lock_version
          }

          with {:ok, channel} <-
                 Channels.update_channel(channel, attrs,
                   actor: conn.assigns.current_resource
                 ) do
            render_channel(conn, channel)
          end
      end
    end
  end

  defp unchanged?(changeset),
    do: changeset.changes |> Map.delete(:lock_version) |> map_size() == 0

  defp render_channel(conn, %Channel{project_id: project_id, id: id}) do
    with {:ok, entry} <- Channels.fetch_channel_with_stats(project_id, id) do
      json(conn, %{data: ChannelJSON.channel(conn, entry)})
    end
  end

  # Only the channel's own fields are reported from the changeset. The auth
  # method rows are built from ids `read_refs/2` has already checked.
  defp top_level_entries(changeset) do
    %{
      changeset
      | changes:
          Map.drop(changeset.changes, [
            :client_auth_methods,
            :destination_auth_method
          ])
    }
    |> Errors.from_changeset()
  end

  defp read_lock_version(body) do
    case Map.fetch(body, "lock_version") do
      :error ->
        {nil, []}

      {:ok, nil} ->
        {nil, []}

      {:ok, v} when is_integer(v) ->
        {v, []}

      {:ok, _} ->
        {nil,
         [Errors.entry([:lock_version], {"is not an integer", code: :type})]}
    end
  end

  # Reads the auth method ids, checking each is a UUID naming a webhook auth
  # method or a credential of the project.
  defp read_refs(project, body) do
    {client_ids, client_entries} = read_client_ids(project, body)
    {pc_id, dest_entries} = read_destination(project, body)

    {%{client_ids: client_ids, project_credential_id: pc_id},
     client_entries ++ dest_entries}
  end

  defp read_client_ids(project, body) do
    case Map.get(body, "client_auth_method_ids", []) do
      nil ->
        {[], []}

      ids when is_list(ids) ->
        uuids = for id <- ids, {:ok, uuid} <- [Ecto.UUID.cast(id)], do: uuid
        known = Channels.project_webhook_auth_method_ids(project.id, uuids)

        entries =
          ids
          |> Enum.with_index()
          |> Enum.flat_map(fn {id, index} ->
            client_id_entries(id, index, known)
          end)

        {ids |> Enum.filter(&MapSet.member?(known, &1)) |> Enum.uniq(), entries}

      _other ->
        {[],
         [
           Errors.entry(
             [:client_auth_method_ids],
             {"is not a list", code: :type}
           )
         ]}
    end
  end

  defp client_id_entries(id, index, known) do
    cond do
      not is_binary(id) or Ecto.UUID.cast(id) == :error ->
        [
          Errors.entry(
            [:client_auth_method_ids, index],
            {"is not a UUID", code: :type}
          )
        ]

      MapSet.member?(known, id) ->
        []

      true ->
        [Errors.entry([:client_auth_method_ids, index], @not_found)]
    end
  end

  defp read_destination(project, body) do
    case Map.get(body, "destination_credential_id") do
      nil ->
        {nil, []}

      id when is_binary(id) ->
        with {:ok, uuid} <- Ecto.UUID.cast(id),
             pc_id when is_binary(pc_id) <-
               Channels.project_credential_id(project.id, uuid) do
          {pc_id, []}
        else
          :error ->
            {nil,
             [
               Errors.entry(
                 [:destination_credential_id],
                 {"is not a UUID", code: :type}
               )
             ]}

          nil ->
            {nil, [Errors.entry([:destination_credential_id], @not_found)]}
        end

      _other ->
        {nil,
         [
           Errors.entry(
             [:destination_credential_id],
             {"is not a UUID", code: :type}
           )
         ]}
    end
  end

  # The nested join rows Channel.changeset/2 casts, diffed against what the
  # channel has so a kept row stays and a dropped one is deleted.
  defp nested_attrs(channel, %{
         client_ids: client_ids,
         project_credential_id: pc_id
       }) do
    existing = List.wrap(loaded(channel.client_auth_methods))
    existing_by_wam = Map.new(existing, &{&1.webhook_auth_method_id, &1})

    kept_or_new =
      Enum.map(client_ids, fn wam_id ->
        case existing_by_wam do
          %{^wam_id => row} -> %{"id" => row.id}
          _ -> %{"webhook_auth_method_id" => wam_id}
        end
      end)

    dropped =
      for row <- existing,
          row.webhook_auth_method_id not in client_ids,
          do: %{"id" => row.id, "delete" => true}

    destination =
      case {loaded(channel.destination_auth_method), pc_id} do
        {_any, nil} -> nil
        {%{project_credential_id: ^pc_id} = row, _} -> %{"id" => row.id}
        {_other, pc_id} -> %{"project_credential_id" => pc_id}
      end

    %{
      "client_auth_methods" => kept_or_new ++ dropped,
      "destination_auth_method" => destination
    }
  end

  defp loaded(%Ecto.Association.NotLoaded{}), do: nil
  defp loaded(value), do: value
end
