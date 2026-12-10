defmodule LightningWeb.API.AuditEventController do
  @moduledoc """
  The instance's audit trail, for superusers and the service account with
  `audit:read`.

      GET /api/audit_events

  Paged, newest first. Filters by `item_type`, `item_id`, `actor_id`, `event`,
  `inserted_after` and `inserted_before` (ISO 8601). A filter that can't be
  read answers 400 `invalid_parameter` naming it.
  """
  use LightningWeb, :controller

  alias Lightning.Auditing
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:users, :read_audit_events}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with :ok <-
           Lightning.Policies.Permissions.permit(
             :users,
             :read_audit_events,
             conn.assigns.scope,
             nil
           ),
         {:ok, {page, filters}} <-
           params
           |> Map.drop(["page", "page_size"])
           |> Map.merge(page_params(params))
           |> Auditing.paginate_events()
           |> Errors.refuse_parameters() do
      json(conn, %{
        data: Enum.map(page.entries, &event/1),
        links: Helpers.pagination_links(conn, page, filters)
      })
    end
  end

  defp page_params(params),
    do:
      Map.new(Filters.page(params), fn {key, value} ->
        {to_string(key), value}
      end)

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
        actor_display: actor_display(audit.actor_display),
        changes: changes(audit.changes),
        metadata: Map.drop(audit.metadata || %{}, ["credential_bodies"]),
        inserted_at: audit.inserted_at
      },
      relationships: %{},
      links: %{}
    }
  end

  defp actor_display(%{label: label, identifier: nil}), do: label

  defp actor_display(%{label: label, identifier: identifier}),
    do: "#{label} (#{identifier})"

  defp changes(nil), do: %{}

  defp changes(changes) do
    %{before: changes.before, after: changes.after}
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end
end
