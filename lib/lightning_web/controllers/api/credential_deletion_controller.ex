defmodule LightningWeb.API.CredentialDeletionController do
  @moduledoc """
  Schedules a credential's deletion, and cancels it.

      PUT /api/credentials/:id/scheduled_deletion
      DELETE /api/credentials/:id/scheduled_deletion

  Only the credential's owner may do either, as for deleting it at once, so
  the service account is refused. Anyone else hears 403 `forbidden`, whether
  or not the credential exists.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias LightningWeb.API.CredentialController
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:credentials, :delete_credential}

  @doc """
  Unlinks the credential from every project at once and sets the date it will
  be purged. Scheduling one already scheduled changes nothing and answers the
  credential as it is.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    with {:ok, credential} <- target(conn) do
      case Credentials.schedule_credential_deletion(
             credential,
             conn.assigns.current_resource
           ) do
        {:ok, scheduled} ->
          CredentialController.render_credential(conn, scheduled)

        {:error, :scheduled_for_deletion} ->
          CredentialController.render_credential(conn, credential)

        error ->
          error
      end
    end
  end

  @doc """
  Clears the scheduled deletion. Project links removed when it was scheduled
  are not restored. A credential that isn't scheduled answers 404.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, credential} <- target(conn),
         :ok <- scheduled(credential),
         {:ok, credential} <-
           Credentials.cancel_scheduled_deletion(
             credential.id,
             conn.assigns.current_resource
           ) do
      CredentialController.render_credential(conn, credential)
    end
  end

  defp scheduled(%{scheduled_deletion: nil}), do: {:error, :not_found}
  defp scheduled(_credential), do: :ok

  defp target(conn) do
    Target.record(
      conn.assigns.scope,
      Request.param(conn, "id"),
      {:credentials, :delete_credential},
      &CredentialController.fetch_credential/1
    )
  end
end
