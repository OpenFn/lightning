defmodule LightningWeb.API.MaintenanceController do
  @moduledoc """
  The instance's maintenance actions and its usage metrics setting, for
  superusers.

      POST /api/adaptor_refreshes        queues a refresh of the adaptor catalogue (202)
      POST /api/adaptor_icon_refreshes   refetches every adaptor's icons (200, with counts)
      GET  /api/instance/usage_metrics   whether anonymous usage metrics are sent

  A refresh Lightning can't start or finish in time answers 503
  `service_unavailable`.
  """
  use LightningWeb, :controller

  alias Lightning.Adaptors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:users, :maintain_instance}

  def refresh_adaptors(conn, _params) do
    case Adaptors.refresh() do
      :ok ->
        conn |> put_status(:accepted) |> json(%{data: %{status: "queued"}})

      {:error, _reason} ->
        {:error, Problem.new(:service_unavailable)}
    end
  end

  def refresh_icons(conn, _params) do
    case Adaptors.refresh_icons() do
      {:ok, %{updated: updated, unchanged: unchanged}} ->
        json(conn, %{data: %{updated: updated, unchanged: unchanged}})

      {:error, _reason} ->
        {:error, Problem.new(:service_unavailable)}
    end
  end

  def usage_metrics(conn, _params) do
    json(conn, %{data: Lightning.UsageTracking.settings()})
  end
end
