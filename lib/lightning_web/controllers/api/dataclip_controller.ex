defmodule LightningWeb.API.DataclipController do
  @moduledoc """
  Reads a dataclip: the input or output of a step, or a saved input.

  The body comes back as JSON with the values of the credentials and webhook
  auth methods that touched it masked. A dataclip wiped under the project's
  retention policy, or in a project that saves no inputs or outputs, answers
  with `wiped_at` set and a `null` body.
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @doc """
  Shows a dataclip to a caller who may access its project.

  `LightningWeb.API.Target.in_project_of/5` decides who learns that an id
  names no dataclip: only the service account hears 404 or 400, anyone else
  403.

  ## Examples

      GET /api/dataclips/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with {:ok, dataclip} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :access_project},
             &Invocation.get_dataclip_project_id/1,
             &Invocation.get_scrubbed_dataclip_for_project/2
           ) do
      render(conn, "show.json", dataclip: dataclip, conn: conn)
    end
  end
end
