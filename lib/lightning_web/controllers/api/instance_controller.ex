defmodule LightningWeb.API.InstanceController do
  @moduledoc """
  `GET /api/instance`: what Lightning's own app needs to know before anyone
  signs in. Takes no token. `admin_email` is `null` without a signed-in
  session token.

  `github_sync` says whether the instance has a GitHub App set up, and
  `github_connect_url` is where to send the browser to connect, or reconnect,
  the person's GitHub account; it is `null` when `github_sync` is `false`, so
  an instance without GitHub doesn't offer connecting one.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.AuthProviders
  alias Lightning.VersionControl
  alias LightningWeb.SessionToken

  def show(conn, _params) do
    {session, conn} = SessionToken.read(conn)
    github? = !!VersionControl.github_enabled?()

    json(conn, %{
      data: %{
        needs_setup:
          Lightning.Config.check_flag?(:allow_first_setup) and
            not Accounts.has_one_superuser?(),
        allow_signup: Lightning.Config.check_flag?(:allow_signup) == true,
        url: LightningWeb.Endpoint.url(),
        release: release(),
        admin_email:
          if(match?(%{state: :signed_in}, session),
            do: Lightning.Config.instance_admin_email()
          ),
        purge_deleted_after_days: Lightning.Config.purge_deleted_after_days(),
        sign_in_providers: sign_in_providers(),
        ai_assistant: Lightning.AiAssistant.enabled?(),
        github_sync: github?,
        github_connect_url: if(github?, do: github_connect_url())
      }
    })
  end

  defp release do
    release = Lightning.release()

    %{
      label: release[:label] || release[:vsn],
      commit: release[:commit],
      image_tag: release[:image_tag],
      branch: release[:branch]
    }
  end

  defp sign_in_providers do
    case AuthProviders.get_handlers() do
      {:ok, handlers} ->
        Enum.map(handlers, fn handler ->
          %{
            name: handler.name,
            kind: "external",
            start_url:
              LightningWeb.Endpoint.url() <> "/authenticate/#{handler.name}"
          }
        end)

      _error ->
        []
    end
  end

  defp github_connect_url do
    client_id =
      :lightning
      |> Application.fetch_env!(:github_app)
      |> Keyword.fetch!(:client_id)

    "https://github.com/login/oauth/authorize?" <>
      Plug.Conn.Query.encode(%{
        client_id: client_id,
        redirect_uri: url(LightningWeb.Endpoint, ~p"/oauth/github/callback")
      })
  end
end
