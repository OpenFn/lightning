defmodule Lightning.Channels do
  @moduledoc """
  Context for managing Channels — HTTP proxy configurations that forward
  requests from a client to a destination.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Lightning.Accounts.User
  alias Lightning.Actor
  alias Lightning.Channels.Audit
  alias Lightning.Channels.Channel
  alias Lightning.Channels.ChannelEvent
  alias Lightning.Channels.ChannelRequest
  alias Lightning.Channels.ChannelSnapshot
  alias Lightning.Channels.PersistencePolicy
  alias Lightning.Channels.SearchParams
  alias Lightning.Config
  alias Lightning.Credentials.Scoping
  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.ServiceAccount

  require Logger

  @doc """
  Returns all channels for a project, ordered by name.
  """
  def list_channels_for_project(project_id) do
    from(c in Channel,
      where: c.project_id == ^project_id,
      order_by: [asc: :name]
    )
    |> Repo.all()
  end

  @doc """
  Returns channels for a project with aggregate stats from channel_requests.

  Each entry is a map with keys:
    - all Channel fields (via struct)
    - `:request_count` — total number of requests
    - `:last_activity` — datetime of most recent request, or nil
  """
  def list_channels_for_project_with_stats(project_id) do
    from(c in Channel,
      where: c.project_id == ^project_id,
      left_join: cr in ChannelRequest,
      on: cr.channel_id == c.id,
      group_by: c.id,
      order_by: [asc: c.name],
      select: %{
        channel: c,
        request_count: count(cr.id),
        last_activity: max(cr.started_at)
      }
    )
    |> Repo.all()
  end

  @doc """
  Returns aggregate stats for all channels in a project.

  Returns a map with:
    - `:total_channels` — number of channels in the project
    - `:total_requests` — total channel requests across all channels

  Uses a single query with a LEFT JOIN so both counts are fetched in one
  database round-trip.
  """
  def get_channel_stats_for_project(project_id) do
    from(c in Channel,
      where: c.project_id == ^project_id,
      left_join: cr in ChannelRequest,
      on: cr.channel_id == c.id,
      select: %{
        total_channels: count(c.id, :distinct),
        total_requests: count(cr.id)
      }
    )
    |> Repo.one()
  end

  @doc """
  Returns a paginated page of ChannelRequest records for a project.

  Preloads `:channel` and `:channel_events`.

  ## Parameters
    - `project` — `%Project{}` struct; scopes results to this project
    - `search_params` — `%SearchParams{}`; currently supports `channel_id`
      filter
    - `params` — Scrivener page params map, e.g. `%{"page" => "2"}`
  """
  @spec list_channel_requests(
          Project.t(),
          SearchParams.t(),
          map()
        ) :: Scrivener.Page.t()
  def list_channel_requests(
        %Project{id: project_id},
        %SearchParams{} = search_params,
        params \\ %{}
      ) do
    events_query =
      from(e in ChannelEvent,
        where: e.type in [:destination_response, :error],
        order_by: [e.channel_request_id, e.inserted_at]
      )

    from(cr in ChannelRequest,
      join: c in assoc(cr, :channel),
      on: c.project_id == ^project_id,
      order_by: [desc: cr.started_at],
      preload: [channel: c, channel_events: ^events_query]
    )
    |> filter_by_channel(search_params)
    |> Repo.paginate(params)
  end

  defp filter_by_channel(query, %SearchParams{channel_id: nil}), do: query

  defp filter_by_channel(query, %SearchParams{channel_id: channel_id}) do
    where(query, [cr], cr.channel_id == ^channel_id)
  end

  @doc """
  Gets a single channel by ID. Returns `nil` if not found.

  ## Options

    * `:include` - list of associations to preload (default: `[]`)
  """
  def get_channel(id, opts \\ []) do
    channel_query(id, opts) |> Repo.one()
  end

  @doc """
  Gets a single channel by ID. Raises `Ecto.NoResultsError` if not found.

  Accepts the same options as `get_channel/2`.
  """
  def get_channel!(id, opts \\ []) do
    channel_query(id, opts) |> Repo.one!()
  end

  defp channel_query(id, opts) do
    preloads = Keyword.get(opts, :include, [])

    from(c in Channel, where: c.id == ^id)
    |> preload(^preloads)
  end

  @doc """
  Gets a channel by ID with all auth methods preloaded.

  Preloads client auth methods (with webhook_auth_method) and destination auth
  method (with project_credential → credential). Returns nil if not found.

  Used by ChannelProxyPlug for client authentication and destination credential resolution.
  """
  def get_channel_with_auth(id) do
    from(c in Channel,
      where: c.id == ^id,
      left_join: cli in assoc(c, :client_auth_methods),
      left_join: wam in assoc(cli, :webhook_auth_method),
      left_join: dest in assoc(c, :destination_auth_method),
      left_join: pc in assoc(dest, :project_credential),
      left_join: cred in assoc(pc, :credential),
      preload: [
        client_auth_methods: {cli, webhook_auth_method: wam},
        client_webhook_auth_methods: wam,
        destination_auth_method:
          {dest, project_credential: {pc, credential: cred}}
      ]
    )
    |> Repo.one()
  end

  @doc """
  Gets a channel by ID scoped to a project. Returns `nil` if the channel
  does not exist or belongs to a different project.
  """
  def get_channel_for_project(project_id, channel_id, opts \\ []) do
    channel_query(channel_id, opts)
    |> where([c], c.project_id == ^project_id)
    |> Repo.one()
  end

  @doc """
  Creates a channel.

  Options: `:actor`, required, and `:id`, the id to create the channel under
  instead of a generated one.
  """
  @spec create_channel(map(), actor: Actor.t(), id: Ecto.UUID.t()) ::
          {:ok, Channel.t()} | {:error, Ecto.Changeset.t()}
  def create_channel(attrs, opts) do
    actor = actor!(opts)
    changeset = Channel.changeset(%Channel{id: Keyword.get(opts, :id)}, attrs)

    Multi.new()
    |> Multi.run(:credential_scope_check, fn _repo, _changes ->
      credential_scope_check(changeset)
    end)
    |> Multi.insert(:channel, changeset)
    |> Multi.run(:audit, fn _repo, %{channel: channel} ->
      case Audit.event("created", channel.id, actor, changeset) do
        :no_changes -> {:ok, :no_changes}
        %Ecto.Changeset{} = audit_cs -> Repo.insert(audit_cs)
      end
    end)
    |> Multi.merge(fn %{channel: channel} ->
      Audit.audit_auth_method_changes(Multi.new(), channel, changeset, actor)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{channel: channel}} -> {:ok, channel}
      {:error, :channel, changeset, _} -> {:error, changeset}
      {:error, :credential_scope_check, changeset, _} -> {:error, changeset}
    end
  end

  @doc """
  Updates a channel's config fields, bumping lock_version.
  """
  @spec update_channel(Channel.t(), map(), actor: Actor.t()) ::
          {:ok, Channel.t()} | {:error, Ecto.Changeset.t() | :concurrent_edit}
  def update_channel(%Channel{} = channel, attrs, opts) do
    actor = actor!(opts)
    changeset = Channel.changeset(channel, attrs)

    Multi.new()
    |> Multi.run(:credential_scope_check, fn _repo, _changes ->
      credential_scope_check(changeset)
    end)
    |> Multi.update(:channel, changeset, stale_error_field: :lock_version)
    |> Multi.run(:audit, fn _repo, %{channel: updated} ->
      case Audit.event("updated", updated.id, actor, changeset) do
        :no_changes -> {:ok, :no_changes}
        %Ecto.Changeset{} = audit_cs -> Repo.insert(audit_cs)
      end
    end)
    |> Multi.merge(fn %{channel: channel} ->
      Audit.audit_auth_method_changes(Multi.new(), channel, changeset, actor)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{channel: channel}} ->
        {:ok, channel}

      {:error, :channel,
       %Ecto.Changeset{errors: [lock_version: {_, stale: true}]}, _} ->
        {:error, :concurrent_edit}

      {:error, :channel, changeset, _} ->
        {:error, changeset}

      {:error, :credential_scope_check, changeset, _} ->
        {:error, changeset}
    end
  end

  # A person, or the service account through the API: whoever the audit
  # trail records.
  defp actor!(opts) do
    case Keyword.fetch!(opts, :actor) do
      %User{} = user -> user
      %ServiceAccount{} = account -> account
    end
  end

  defp credential_scope_check(changeset) do
    project_id = Ecto.Changeset.get_field(changeset, :project_id)
    dest = Ecto.Changeset.get_change(changeset, :destination_auth_method)
    clients = Ecto.Changeset.get_change(changeset, :client_auth_methods) || []

    with true <- not is_nil(project_id),
         refs = destination_refs(dest) ++ client_refs(clients),
         [_ | _] = violations <-
           Scoping.out_of_project_references(project_id, refs) do
      {:error, apply_violations(changeset, dest, clients, violations)}
    else
      _ -> {:ok, :ok}
    end
  end

  defp destination_refs(%Ecto.Changeset{} = dest) do
    case Ecto.Changeset.get_field(dest, :project_credential_id) do
      pc_id when is_binary(pc_id) ->
        [%{key: :destination, project_credential_id: pc_id}]

      _ ->
        []
    end
  end

  defp destination_refs(_dest), do: []

  # Rows being removed can't introduce a bad reference, and skipping them keeps
  # a row that is already out of scope deletable rather than wedging the form.
  defp client_refs(clients) do
    Enum.flat_map(clients, fn
      %Ecto.Changeset{action: :delete} ->
        []

      %Ecto.Changeset{} = client ->
        case Ecto.Changeset.get_field(client, :webhook_auth_method_id) do
          wam_id when is_binary(wam_id) ->
            [%{key: {:client, wam_id}, webhook_auth_method_id: wam_id}]

          _ ->
            []
        end
    end)
  end

  defp apply_violations(changeset, dest, clients, violations) do
    {clients, unattached} =
      Scoping.attach_violations(clients, violations, fn client ->
        {:client, Ecto.Changeset.get_field(client, :webhook_auth_method_id)}
      end)

    changeset
    |> put_client_violations(clients)
    |> put_destination_violation(dest, unattached)
    |> Map.put(:valid?, false)
  end

  defp put_client_violations(changeset, []), do: changeset

  defp put_client_violations(changeset, clients) do
    Ecto.Changeset.put_change(changeset, :client_auth_methods, clients)
  end

  defp put_destination_violation(changeset, dest, unattached) do
    if Enum.any?(unattached, &(&1.key == :destination)) do
      apply_destination_violation(changeset, dest)
    else
      changeset
    end
  end

  defp apply_destination_violation(changeset, dest) do
    dest =
      Ecto.Changeset.add_error(
        dest,
        :project_credential_id,
        Scoping.violation_message(:project_credential_id),
        code: :credential_not_allowed
      )

    changeset
    |> Ecto.Changeset.put_change(:destination_auth_method, dest)
    |> Map.put(:valid?, false)
  end

  @doc """
  Deletes a channel.

  Explicitly deletes all channel_requests first (required because
  `channel_requests.channel_id` uses `on_delete: :restrict`). Channel
  events cascade automatically, and channel snapshots cascade via
  `on_delete: :delete_all` on `channel_snapshots.channel_id`.
  """
  @spec delete_channel(Channel.t(), actor: Actor.t()) ::
          {:ok, Channel.t()} | {:error, Ecto.Changeset.t()}
  def delete_channel(%Channel{} = channel, opts) do
    actor = actor!(opts)

    from(cr in ChannelRequest,
      where: cr.channel_id == ^channel.id,
      select: cr.id
    )
    |> batch_delete_requests()

    Multi.new()
    |> Multi.insert(:audit, Audit.event("deleted", channel.id, actor, %{}))
    |> Multi.delete(:channel, channel)
    |> Repo.transaction()
    |> case do
      {:ok, %{channel: channel}} -> {:ok, channel}
      {:error, :channel, changeset, _} -> {:error, changeset}
    end
  rescue
    # A request recorded after the history was cleared holds the channel
    # through a RESTRICT foreign key, so the delete can't go ahead.
    error in [Ecto.ConstraintError, Postgrex.Error] ->
      if restricted_by_request?(error),
        do: {:error, :concurrent_edit},
        else: reraise(error, __STACKTRACE__)
  end

  defp restricted_by_request?(%Postgrex.Error{postgres: postgres})
       when is_map(postgres),
       do: Map.get(postgres, :code) == :foreign_key_violation

  defp restricted_by_request?(%Ecto.ConstraintError{type: :foreign_key}),
    do: true

  defp restricted_by_request?(_error), do: false

  @doc """
  A page of a project's channels, by name. Each entry is
  `%{channel:, request_count:, last_activity:}`, the channel with its client
  and destination auth methods preloaded, and its destination's project
  credential.
  """
  @spec paginate_channels_for_project(Ecto.UUID.t(), keyword() | map()) ::
          Scrivener.Page.t()
  def paginate_channels_for_project(project_id, page_params) do
    page =
      from(c in Channel,
        where: c.project_id == ^project_id,
        order_by: [asc: c.name, asc: c.id]
      )
      |> Repo.paginate(page_params)

    %{page | entries: with_stats(page.entries)}
  end

  @doc """
  The project's channel with `id`, as an entry of
  `paginate_channels_for_project/2`, or `{:error, :not_found}` when the
  project has no channel with that id.
  """
  @spec fetch_channel_for_project(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, map()} | {:error, :not_found}
  def fetch_channel_for_project(project_id, id) do
    case get_channel_for_project(project_id, id) do
      nil -> {:error, :not_found}
      channel -> {:ok, hd(with_stats([channel]))}
    end
  end

  defp with_stats([]), do: []

  defp with_stats(channels) do
    ids = Enum.map(channels, & &1.id)

    stats =
      from(cr in ChannelRequest,
        where: cr.channel_id in ^ids,
        group_by: cr.channel_id,
        select: {cr.channel_id, %{count: count(cr.id), last: max(cr.started_at)}}
      )
      |> Repo.all()
      |> Map.new()

    channels
    |> Repo.preload([
      :client_auth_methods,
      destination_auth_method: :project_credential
    ])
    |> Enum.map(fn channel ->
      stat = Map.get(stats, channel.id, %{count: 0, last: nil})

      %{
        channel: channel,
        request_count: stat.count,
        last_activity: stat.last
      }
    end)
  end

  @doc """
  The project a channel or a channel request belongs to, by the record's id:
  `{:ok, project_id}` or `{:error, :not_found}`.
  """
  @spec channel_request_project_id(Ecto.UUID.t()) ::
          {:ok, Ecto.UUID.t()} | {:error, :not_found}
  def channel_request_project_id(request_id) do
    from(cr in ChannelRequest,
      join: c in Channel,
      on: cr.channel_id == c.id,
      where: cr.id == ^request_id,
      select: c.project_id
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      project_id -> {:ok, project_id}
    end
  end

  @doc """
  `get_channel_request_for_project/2` as `{:ok, request}` or
  `{:error, :not_found}`.
  """
  @spec fetch_channel_request_for_project(Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, ChannelRequest.t()} | {:error, :not_found}
  def fetch_channel_request_for_project(project_id, request_id) do
    case get_channel_request_for_project(project_id, request_id) do
      nil -> {:error, :not_found}
      request -> {:ok, request}
    end
  end

  @doc """
  Which of `webhook_auth_method_ids` are the project's webhook auth methods,
  and the project credential that links `credential_id` to the project.

  Returns `%{webhook_auth_method_ids: MapSet.t(), project_credential_id:
  id | nil}`. A method scheduled for deletion doesn't count.
  """
  @spec resolve_auth_references(
          Ecto.UUID.t(),
          [Ecto.UUID.t()],
          Ecto.UUID.t() | nil
        ) ::
          %{
            webhook_auth_method_ids: MapSet.t(),
            project_credential_id: Ecto.UUID.t() | nil
          }
  def resolve_auth_references(project_id, webhook_auth_method_ids, credential_id) do
    found =
      from(w in Lightning.Workflows.WebhookAuthMethod,
        where:
          w.project_id == ^project_id and w.id in ^webhook_auth_method_ids and
            is_nil(w.scheduled_deletion),
        select: w.id
      )
      |> Repo.all()
      |> MapSet.new()

    project_credential_id =
      if credential_id do
        from(pc in Lightning.Projects.ProjectCredential,
          where:
            pc.project_id == ^project_id and pc.credential_id == ^credential_id,
          select: pc.id
        )
        |> Repo.one()
      end

    %{
      webhook_auth_method_ids: found,
      project_credential_id: project_credential_id
    }
  end

  @doc """
  The attributes for `Channel.changeset/2` that make `channel`'s auth methods
  exactly `webhook_auth_method_ids` for clients and `project_credential_id`
  (or none, for `nil`) for the destination, keeping the rows that stay.

  `channel` has `:client_auth_methods` and `:destination_auth_method`
  preloaded, or is new.
  """
  @spec auth_method_attrs(Channel.t(), [Ecto.UUID.t()], Ecto.UUID.t() | nil) ::
          map()
  def auth_method_attrs(
        %Channel{} = channel,
        webhook_auth_method_ids,
        project_credential_id
      ) do
    existing = loaded(channel.client_auth_methods, [])
    kept = MapSet.new(webhook_auth_method_ids)

    clients =
      Enum.map(existing, fn row ->
        if MapSet.member?(kept, row.webhook_auth_method_id),
          do: %{"id" => row.id},
          else: %{"id" => row.id, "delete" => true}
      end) ++
        for id <- webhook_auth_method_ids,
            not Enum.any?(existing, &(&1.webhook_auth_method_id == id)),
            do: %{"webhook_auth_method_id" => id}

    destination =
      case {loaded(channel.destination_auth_method, nil), project_credential_id} do
        {_row, nil} ->
          nil

        {%{project_credential_id: ^project_credential_id} = row, _id} ->
          %{"id" => row.id}

        {_row, id} ->
          %{"project_credential_id" => id}
      end

    %{"client_auth_methods" => clients, "destination_auth_method" => destination}
  end

  defp loaded(%Ecto.Association.NotLoaded{}, default), do: default
  defp loaded(value, _default), do: value

  @doc """
  Get or create a snapshot for the channel's current lock_version.

  Returns an existing snapshot if one matches, or creates a minimal one from
  the current channel config. Handles concurrent creation race via
  ON CONFLICT DO NOTHING + re-fetch.

  Full snapshot lifecycle management is in #4406.
  """
  def get_or_create_current_snapshot(%Channel{} = channel) do
    case Repo.get_by(ChannelSnapshot,
           channel_id: channel.id,
           lock_version: channel.lock_version
         ) do
      %ChannelSnapshot{} = snapshot ->
        {:ok, snapshot}

      nil ->
        attrs = %{
          channel_id: channel.id,
          lock_version: channel.lock_version,
          name: channel.name,
          destination_url: channel.destination_url,
          enabled: channel.enabled
        }

        %ChannelSnapshot{}
        |> ChannelSnapshot.changeset(attrs)
        |> Repo.insert(
          on_conflict: :nothing,
          conflict_target: [:channel_id, :lock_version]
        )
        |> case do
          {:ok, %ChannelSnapshot{id: nil}} ->
            # ON CONFLICT DO NOTHING returns struct with nil id; re-fetch
            snapshot =
              Repo.get_by!(ChannelSnapshot,
                channel_id: channel.id,
                lock_version: channel.lock_version
              )

            {:ok, snapshot}

          {:ok, snapshot} ->
            {:ok, snapshot}

          {:error, changeset} ->
            {:error, changeset}
        end
    end
  end

  @doc """
  Deletes channel_requests older than `period_days` for channels in the
  given project. Channel events are cascade-deleted by the database FK.

  After deletion, removes orphaned channel_snapshots that are no longer
  referenced by any request and are not the current version.
  """
  @spec delete_expired_requests(Ecto.UUID.t(), pos_integer()) :: :ok
  def delete_expired_requests(project_id, period_days)
      when is_binary(project_id) and is_integer(period_days) do
    request_count =
      expired_requests_query(project_id, period_days)
      |> batch_delete_requests()

    if request_count > 0 do
      Logger.info("Deleted expired channel requests for project #{project_id}")
    end

    {snapshot_count, _} = delete_unused_channel_snapshots(project_id)

    if snapshot_count > 0 do
      Logger.info(
        "Deleted #{snapshot_count} unused channel snapshots for project #{project_id}"
      )
    end

    :ok
  end

  @doc """
  Deletes ALL channel_requests for a project's channels.

  Used during project deletion to satisfy the RESTRICT FK constraint
  on `channel_requests.channel_id` before channels are cascade-deleted.
  """
  @spec delete_channel_requests_for_project(Project.t()) :: :ok
  def delete_channel_requests_for_project(%Project{id: project_id}) do
    from(cr in ChannelRequest,
      join: c in Channel,
      on: cr.channel_id == c.id,
      where: c.project_id == ^project_id,
      select: cr.id
    )
    |> batch_delete_requests()

    :ok
  end

  defp batch_delete_requests(query) do
    batch_size = Config.activity_cleanup_chunk_size()

    total =
      Repo.aggregate(query, :count,
        timeout: Config.default_ecto_database_timeout() * 3
      )

    if total > 0 do
      delete_query =
        ChannelRequest
        |> with_cte("requests_to_delete",
          as: ^limit(query, ^batch_size)
        )
        |> join(:inner, [cr], rtd in "requests_to_delete", on: cr.id == rtd.id)

      Stream.iterate(0, &(&1 + 1))
      |> Stream.take(ceil(total / batch_size))
      |> Enum.each(fn _i ->
        {_count, _} =
          Repo.delete_all(delete_query,
            returning: false,
            timeout: Config.default_ecto_database_timeout() * 3
          )
      end)
    end

    total
  end

  defp expired_requests_query(project_id, period_days) do
    from(cr in ChannelRequest,
      join: c in Channel,
      on: cr.channel_id == c.id,
      where: c.project_id == ^project_id,
      where: cr.started_at < ago(^period_days, "day"),
      select: cr.id
    )
  end

  defp delete_unused_channel_snapshots(project_id) do
    batch_size = Config.activity_cleanup_chunk_size()

    unused_query =
      from(cs in ChannelSnapshot,
        as: :channel_snapshot,
        join: c in Channel,
        on: cs.channel_id == c.id,
        where: c.project_id == ^project_id,
        where: cs.lock_version != c.lock_version,
        where:
          not exists(
            from(cr in ChannelRequest,
              where:
                cr.channel_snapshot_id ==
                  parent_as(:channel_snapshot).id,
              select: 1
            )
          ),
        select: cs.id
      )

    total =
      Repo.aggregate(unused_query, :count,
        timeout: Config.default_ecto_database_timeout() * 3
      )

    if total > 0 do
      delete_query =
        ChannelSnapshot
        |> with_cte("snapshots_to_delete",
          as: ^limit(unused_query, ^batch_size)
        )
        |> join(:inner, [cs], std in "snapshots_to_delete", on: cs.id == std.id)

      Stream.iterate(0, &(&1 + 1))
      |> Stream.take(ceil(total / batch_size))
      |> Enum.each(fn _i ->
        {_count, _} =
          Repo.delete_all(delete_query,
            returning: false,
            timeout: Config.default_ecto_database_timeout() * 3
          )
      end)
    end

    {total, nil}
  end

  @doc """
  Returns a channel request with preloads, scoped to the given project.

  Returns `nil` if the request doesn't exist, belongs to a different project,
  or the ID is not a valid UUID.

  Preloads: `channel_events`, `channel`, `channel_snapshot`,
  `client_webhook_auth_method`, and `destination_credential` (with its
  `credential` for display).
  """
  @spec get_channel_request_for_project(Ecto.UUID.t(), String.t()) ::
          ChannelRequest.t() | nil
  def get_channel_request_for_project(project_id, request_id) do
    case Ecto.UUID.cast(request_id) do
      {:ok, uuid} ->
        from(cr in ChannelRequest,
          join: c in Channel,
          on: cr.channel_id == c.id,
          where: cr.id == ^uuid and c.project_id == ^project_id,
          preload: [
            :channel_events,
            :channel,
            :channel_snapshot,
            :client_webhook_auth_method,
            destination_credential: :credential
          ]
        )
        |> Repo.one()

      :error ->
        nil
    end
  end

  @doc """
  Records a destination credential resolution failure as a `ChannelRequest` +
  `ChannelEvent` pair, atomically.

  The caller provides raw attribute maps for the request and event; this
  function applies the project's zero-persistence policy before insert. When
  the project's `retention_policy` is `:erase_all`, PII fields are dropped
  from both maps and the request is marked `is_wiped: true`.

  The event's `:channel_request_id` is set automatically from the inserted
  request — callers should omit it.

  Returns `:ok` either way: insert failures are logged but never propagate,
  so callers can respond with the same HTTP status regardless of persistence
  outcome.
  """
  @spec record_destination_credential_error(Channel.t(), map(), map()) :: :ok
  def record_destination_credential_error(
        %Channel{} = channel,
        req_attrs,
        event_attrs
      ) do
    persist? = PersistencePolicy.persist_observations?(channel.project_id)

    req_attrs =
      PersistencePolicy.wipe_request_attrs(req_attrs,
        persist_observations: persist?
      )

    Multi.new()
    |> Multi.insert(
      :request,
      ChannelRequest.changeset(%ChannelRequest{}, req_attrs)
    )
    |> Multi.insert(:event, fn %{request: request} ->
      event_attrs =
        event_attrs
        |> Map.put(:channel_request_id, request.id)
        |> PersistencePolicy.wipe_event_attrs(persist_observations: persist?)

      ChannelEvent.changeset(%ChannelEvent{}, event_attrs)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, _} ->
        :ok

      {:error, _step, changeset, _changes} ->
        Logger.warning(
          "Failed to record credential error for channel #{channel.id}: " <>
            "#{inspect(changeset.errors)}"
        )

        :ok
    end
  end
end
