defmodule LightningWeb.API.InstanceController do
  @moduledoc """
  `GET /api/instance`: what Lightning's own app needs to know about the
  instance before anyone signs in. It takes no token.

  - `needs_setup` is `true` while the instance has no superuser and first
    setup is allowed (`:allow_first_setup`, off when a service account is
    configured). While it is, the first account made with `POST /api/users`
    without a token becomes the superuser.
  - `allow_signup` is the `:allow_signup` flag: whether `POST /api/users`
    without a token makes an account once setup is done.
  - `sign_in_providers` lists the instance's OpenID Connect handlers, each with
    the `start_url` to send the browser to. It is empty when none is set up.
  - `admin_email` is `null` unless the request carries a signed-in session.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.AuthProviders
  alias LightningWeb.SessionToken

  def show(conn, _params) do
    {session, conn} = SessionToken.read(conn)

    conn
    |> put_resp_header("cache-control", "no-store")
    |> json(%{data: instance(session)})
  end

  defp instance(session) do
    github_sync = Lightning.VersionControl.github_enabled?() && true

    %{
      needs_setup: needs_setup?(),
      allow_signup: Lightning.Config.check_flag?(:allow_signup) == true,
      url: LightningWeb.Endpoint.url(),
      release: release(),
      admin_email: admin_email(session),
      purge_deleted_after_days: Lightning.Config.purge_deleted_after_days(),
      sign_in_providers: sign_in_providers(),
      ai_assistant: Lightning.AiAssistant.enabled?() == true,
      github_sync: github_sync == true,
      github_connect_url: github_sync && github_connect_url()
    }
  end

  @doc false
  def needs_setup? do
    Lightning.Config.check_flag?(:allow_first_setup) == true and
      not Accounts.has_one_superuser?()
  end

  defp release do
    release = Lightning.release()

    %{
      label: release[:label],
      commit: release[:commit],
      image_tag: release[:image_tag],
      branch: release[:branch]
    }
  end

  defp admin_email(%{state: :signed_in}),
    do: Lightning.Config.instance_admin_email()

  defp admin_email(_no_session), do: nil

  defp sign_in_providers do
    case AuthProviders.get_handlers() do
      {:ok, handlers} when is_list(handlers) -> Enum.map(handlers, &provider/1)
      handlers when is_list(handlers) -> Enum.map(handlers, &provider/1)
      _none -> []
    end
  end

  defp provider(handler) do
    %{
      name: handler.name,
      kind: "external",
      start_url: LightningWeb.Endpoint.url() <> "/authenticate/#{handler.name}"
    }
  end

  defp github_connect_url do
    config = Application.get_env(:lightning, :github_app, [])

    query =
      URI.encode_query(%{
        client_id: Keyword.get(config, :client_id),
        redirect_uri: LightningWeb.Endpoint.url() <> "/oauth/github/callback"
      })

    "https://github.com/login/oauth/authorize?" <> query
  end
end
