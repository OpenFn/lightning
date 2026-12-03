defmodule LightningWeb.API.Version do
  @moduledoc """
  Which version of the API a request is for: `/api` is v2, `/api/v3` is v3.

  The router decides, once, by the scope a route sits in: the `/api/v3` scope
  sets `private: %{api_version: :v3}`. A version differs only in how it reads
  a request body, which `LightningWeb.API.Request.document/3` does for each,
  and in the view that formats the response, which a controller names with
  this plug:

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
