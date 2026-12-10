defmodule LightningWeb.API.DataclipController do
  @moduledoc """
  Reads a dataclip, the input or output of a step or a saved input, with its
  body. Values from the credentials and webhook auth methods of the step or
  request that made it are masked, as the app masks them.

      GET /api/dataclips/:id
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
  Shows a dataclip to a person who may access its project. A dataclip that
  has been wiped, under the project's retention policy or because the project
  keeps no input or output data, has `wiped_at` set and no body to show.
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- Target.person(scope),
         {:ok, dataclip} <-
           Target.in_project_of(
             scope,
             Request.param(conn, "id"),
             {:project_users, :access_project},
             &Invocation.get_dataclip_project_id/1,
             &Invocation.get_scrubbed_dataclip_for_project/2
           ) do
      render(conn, "show.json", dataclip: dataclip, conn: conn)
    end
  end
end
