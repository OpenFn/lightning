defmodule LightningWeb.API.InstanceAdminController do
  @moduledoc """
  What a superuser does from the instance's own settings, other than managing
  users, projects, collections and the sign-in provider.

      GET  /api/audit_events
      POST /api/adaptor_catalogue/refreshes
      POST /api/adaptor_icons/refreshes
      GET  /api/usage_tracking

  `GET /api/audit_events` is paged, newest first, and takes `item_type`,
  `item_id`, `actor_id`, `event`, `inserted_after` and `inserted_before`
  (ISO 8601). It is open to superusers and to the service account with
  `audit:read`. Credential bodies recorded in an event's metadata are left
  out.

  The other three are for superusers' personal access tokens alone.
  Refreshing the catalogue starts a refresh, or joins one already running,
  and answers 202 at once. Refreshing icons waits for it, up to two minutes,
  and answers 200 with how many adaptors' icons changed. Either answers 503
  `service_unavailable` when the catalogue can't be reached.
  `GET /api/usage_tracking` says whether anonymous usage metrics are sent,
  where to, and whether ids are sent in clear.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Auditing
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Problem
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:users, :read_audit_events}
       when action == :audit_events

  plug AuthorizeAction,
       {:users, :maintain_instance}
       when action in [:refresh_catalogue, :refresh_icons, :usage_tracking]

  @audit_filters %{
    item_type: :string,
    item_id: Ecto.UUID,
    actor_id: Ecto.UUID,
    event: :string,
    inserted_after: :utc_datetime_usec,
    inserted_before: :utc_datetime_usec
  }

  def audit_events(conn, params) do
    with {:ok, filters} <-
           {%{}, @audit_filters}
           |> cast(params, Map.keys(@audit_filters), empty_values: [])
           |> apply_action(:validate)
           |> Errors.refuse_parameters() do
      page = Auditing.paginate_events(filters, Filters.page(params))

      json(conn, %{
        data: Enum.map(page.entries, &audit_event/1),
        links: Helpers.pagination_links(conn, page, filters),
        meta: Helpers.page_meta(page)
      })
    end
  end

  def refresh_catalogue(conn, _params) do
    case Lightning.Adaptors.refresh() do
      :ok -> send_resp(conn, :accepted, "")
      {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
    end
  end

  def refresh_icons(conn, _params) do
    case Lightning.Adaptors.refresh_icons() do
      {:ok, %{updated: updated, unchanged: unchanged}} ->
        json(conn, %{data: %{updated: updated, unchanged: unchanged}})

      {:error, _reason} ->
        {:error, Problem.new(:service_unavailable)}
    end
  end

  def usage_tracking(conn, _params) do
    json(conn, %{
      data: %{
        enabled: Lightning.Config.usage_tracking_enabled?() == true,
        host: Lightning.Config.usage_tracking()[:host],
        cleartext_uuids:
          Lightning.Config.usage_tracking_cleartext_uuids_enabled?() == true
      }
    })
  end

  defp audit_event(audit) do
    %{
      type: "audit_events",
      id: audit.id,
      attributes: %{
        event: audit.event,
        item_type: audit.item_type,
        item_id: audit.item_id,
        actor_type: audit.actor_type,
        actor_id: audit.actor_id,
        actor_display: actor_display(audit.actor_display),
        changes: changes(audit.changes),
        metadata: Map.drop(audit.metadata || %{}, ["credential_bodies"]),
        inserted_at: inserted_at(audit.inserted_at)
      },
      relationships: %{},
      links: %{}
    }
  end

  defp actor_display(%{label: label, identifier: nil}), do: label

  defp actor_display(%{label: label, identifier: identifier}),
    do: "#{label} (#{identifier})"

  defp actor_display(_display), do: nil

  defp changes(nil), do: %{}

  defp changes(changes) do
    %{after: changes.after}
    |> then(fn map ->
      if is_nil(changes.before),
        do: map,
        else: Map.put(map, :before, changes.before)
    end)
  end

  defp inserted_at(%NaiveDateTime{} = at),
    do: at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()

  defp inserted_at(at), do: at
end
