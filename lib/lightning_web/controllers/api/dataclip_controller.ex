defmodule LightningWeb.API.DataclipController do
  @moduledoc """
  Shows a dataclip, the input or output of a step, with its body.

      GET /api/dataclips/:id

  Any member of the dataclip's project may read it, viewers included. The
  values of the credentials the dataclip's steps used are masked in its body,
  as on the History page. A wiped dataclip, as every one is in a project that
  keeps no inputs or outputs, has `wiped_at` set and a `null` body.

  Only people: the service account is refused, as the spec gives this route
  personal access tokens alone.
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.People
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    with :ok <- People.only(conn.assigns.scope),
         {:ok, dataclip} <-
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
