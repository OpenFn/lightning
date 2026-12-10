defmodule LightningWeb.API.MaintenanceController do
  @moduledoc """
  The instance's maintenance actions and the usage metrics it reports, for a
  superuser's own token only, as the maintenance page in the app offers.

      POST /api/adaptors/refreshes       queues a refresh of the adaptor catalogue
      POST /api/adaptors/icon_refreshes  refetches every adaptor's icons
      GET  /api/usage_metrics            whether anonymous usage metrics are sent

  A catalogue refresh is queued on the scheduler, or joins the one already
  running, and answers 202 at once. An icon refresh runs while the request
  waits (up to two minutes) and answers 200 with how many icons it `updated`
  and how many were `unchanged`. Either answers 503 `service_unavailable`
  when the adaptor service can't do it now.
  """
  use LightningWeb, :controller

  alias Lightning.UsageTracking
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:instance, :refresh_adaptors}
       when action in [:refresh_adaptors, :refresh_icons]

  plug AuthorizeAction,
       {:instance, :read_instance_settings}
       when action == :usage_metrics

  @spec refresh_adaptors(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def refresh_adaptors(conn, _params) do
    case Lightning.Adaptors.refresh() do
      :ok ->
        conn |> put_status(:accepted) |> json(%{data: %{state: "queued"}})

      {:error, _reason} ->
        {:error, Problem.new(:service_unavailable)}
    end
  end

  @spec refresh_icons(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def refresh_icons(conn, _params) do
    case Lightning.Adaptors.refresh_icons() do
      {:ok, %{updated: updated, unchanged: unchanged}} ->
        json(conn, %{data: %{updated: updated, unchanged: unchanged}})

      {:error, _reason} ->
        {:error, Problem.new(:service_unavailable)}
    end
  end

  @doc """
  Whether this instance sends anonymous usage metrics, where to, and how it
  identifies itself: `instance_id` and `hashed_id` (SHA-256) are `null` until
  the instance has a report configuration, and `cleartext_uuids` says
  whether the UUID itself is sent rather than only its hash.
  """
  @spec usage_metrics(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def usage_metrics(conn, _params) do
    identity = UsageTracking.instance_identity() || %{}

    json(conn, %{
      data: %{
        enabled: Lightning.Config.usage_tracking_enabled?(),
        cleartext_uuids:
          Lightning.Config.usage_tracking_cleartext_uuids_enabled?(),
        host: Lightning.Config.usage_tracking_host(),
        instance_id: Map.get(identity, :instance_id),
        hashed_id: Map.get(identity, :hashed_id)
      }
    })
  end
end
