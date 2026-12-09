defmodule LightningWeb.API.Version do
  @moduledoc """
  Which version of the API a request is for: `/api` is v2, `/api/v3` is v3.

  The router decides, once, by the scope a route sits in: the `/api/v3` scope
  sets `private: %{api_version: :v3}`. A version differs only in how a request
  is read, its body, query parameters and their defaults, and in the view that
  formats the response. A reader picks the version with `of/1`, as
  `LightningWeb.API.Request.document/3` does for a body and
  `LightningWeb.API.Filters.workflows/1` for a list's query, so the action
  never does. A controller names its views with this plug:

      plug LightningWeb.API.Version, v3: LightningWeb.API.V3.ProjectJSON

  A version the plug doesn't name keeps the controller's own view.
  """
  @behaviour Plug

  @type t :: :v2 | :v3

  @spec of(Plug.Conn.t()) :: t()
  def of(conn), do: Map.get(conn.private, :api_version, :v2)

  @impl true
  def init(views), do: views

  @impl true
  def call(conn, views) do
    case Keyword.fetch(views, of(conn)) do
      {:ok, view} -> Phoenix.Controller.put_view(conn, json: view)
      :error -> conn
    end
  end
end
