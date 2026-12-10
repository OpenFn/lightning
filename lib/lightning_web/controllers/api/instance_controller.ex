defmodule LightningWeb.API.InstanceController do
  @moduledoc """
  `GET /api/v3/instance`: what Lightning's own app needs to know about the
  instance before anyone signs in. No token needed.

  `github_sync` says whether the instance has GitHub set up, and
  `github_connect_url` is where to send the browser to connect, or reconnect,
  the person's GitHub account. GitHub returns them to Lightning's
  `/oauth/github/callback`, which stores the connection. It is `null` when
  `github_sync` is `false`, so the app doesn't offer it.
  """
  use LightningWeb, :controller

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.InstanceJSON

  def show(conn, _params) do
    # `github_enabled?/0` answers the last setting it checked, not a boolean.
    github? = Lightning.VersionControl.github_enabled?() not in [nil, false]

    render(conn, "show.json",
      instance: %{
        allow_signup: Lightning.Config.check_flag?(:allow_signup) == true,
        url: LightningWeb.Endpoint.url(),
        ai_assistant: Lightning.AiAssistant.enabled?(),
        github_sync: github?,
        github_connect_url: if(github?, do: github_connect_url()),
        purge_deleted_after_days: Lightning.Config.purge_deleted_after_days()
      }
    )
  end

  defp github_connect_url do
    client_id =
      :lightning
      |> Application.fetch_env!(:github_app)
      |> Keyword.fetch!(:client_id)

    query =
      Plug.Conn.Query.encode(%{
        client_id: client_id,
        redirect_uri: url(LightningWeb.Endpoint, ~p"/oauth/github/callback")
      })

    "https://github.com/login/oauth/authorize?" <> query
  end
end
