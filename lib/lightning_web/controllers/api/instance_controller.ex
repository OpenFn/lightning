defmodule LightningWeb.API.InstanceController do
  @moduledoc """
  `GET /api/instance`: what Lightning's own app needs to know about the
  instance before anyone signs in. It takes no token; with a signed-in session
  it adds the instance's support address.

  `needs_setup` is `true` while the instance has no superuser and allows first
  setup, and `allow_signup` whether anyone may sign up. Each entry in
  `sign_in_providers` is the instance's single sign-on provider, with the
  `start_url` to send the browser to; it is empty when none is set up.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.AuthProviders
  alias LightningWeb.SessionToken

  def show(conn, _params) do
    {session, conn} = SessionToken.read(conn)

    instance = %{
      needs_setup: Accounts.needs_setup?(),
      allow_signup: Lightning.Config.check_flag?(:allow_signup) == true,
      url: LightningWeb.Endpoint.url(),
      release: Lightning.release(),
      admin_email: admin_email(session),
      purge_deleted_after_days: Lightning.Config.purge_deleted_after_days(),
      sign_in_providers: sign_in_providers(),
      ai_assistant: Lightning.AiAssistant.enabled?(),
      github_sync: Lightning.VersionControl.github_enabled?()
    }

    render(conn, :show, instance: instance)
  end

  defp admin_email(%{state: :signed_in}),
    do: Lightning.Config.instance_admin_email()

  defp admin_email(_no_session), do: nil

  defp sign_in_providers do
    case AuthProviders.get_existing() do
      nil ->
        []

      config ->
        [
          %{
            name: config.name,
            kind: "external",
            start_url: url(~p"/authenticate/#{config.name}")
          }
        ]
    end
  end
end
