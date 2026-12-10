defmodule LightningWeb.API.AuditEventController do
  @moduledoc """
  The instance's audit trail, for a superuser or the service account with
  `audit:read`.

  `GET /api/audit_events` is paged, newest first, and filters by `item_type`,
  `item_id`, `actor_id`, `event`, `inserted_after` and `inserted_before`. A
  filter that can't be read, such as an `item_id` that isn't a UUID or a date
  that isn't ISO 8601, answers 400 `invalid_parameter` naming it.

  Each event says who changed what, and when: its `actor_type`, `actor_id` and
  `actor_display`, its `item_type` and `item_id`, the fields it `changes`
  (`before` and `after`), and `inserted_at`. Credential bodies recorded in an
  event's metadata are left out.
  """
  use LightningWeb, :controller

  alias Lightning.Auditing
  alias Lightning.Policies.Permissions
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:instance, :read_audit_events}

  @filters ~w(item_type item_id actor_id event inserted_after inserted_before)

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with :ok <-
           Permissions.permit(
             :instance,
             :read_audit_events,
             conn.assigns.scope,
             nil
           ),
         filters = Map.take(params, @filters),
         {:ok, page} <-
           filters
           |> Auditing.paginate_events(Filters.page(params))
           |> Errors.refuse_parameters() do
      json(conn, %{
        data: Enum.map(page.entries, &event/1),
        links:
          LightningWeb.API.Helpers.pagination_links(
            conn,
            page,
            Map.new(filters, fn {k, v} -> {String.to_existing_atom(k), v} end)
          )
      })
    end
  end

  defp event(audit) do
    %{
      type: "audit_events",
      id: audit.id,
      attributes: %{
        event: audit.event,
        item_type: audit.item_type,
        item_id: audit.item_id,
        actor_type: audit.actor_type,
        actor_id: audit.actor_id,
        actor_display: display(audit.actor_display),
        changes: changes(audit.changes),
        metadata: Map.delete(audit.metadata || %{}, "credential_bodies"),
        inserted_at: audit.inserted_at
      }
    }
  end

  defp display(%{identifier: nil, label: label}), do: label
  defp display(%{identifier: id, label: label}), do: "#{label} (#{id})"

  defp changes(nil), do: %{}

  defp changes(changes) do
    %{before: changes.before, after: changes.after}
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end
end
