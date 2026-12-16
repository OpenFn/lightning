defmodule LightningWeb.API.OpenApiController do
  @moduledoc """
  Serves the hand-written OpenAPI spec, the contract with API clients.
  """
  use LightningWeb, :controller

  @doc """
  Where the spec sits in the built application.
  """
  def path, do: Application.app_dir(:lightning, "priv/openapi/lightning.yaml")

  # sobelow_skip ["Traversal.SendFile"]
  def show(conn, _params) do
    conn
    |> put_resp_content_type("application/yaml")
    |> send_file(200, path())
  end
end
