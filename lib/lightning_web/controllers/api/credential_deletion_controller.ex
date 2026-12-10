defmodule LightningWeb.API.CredentialDeletionController do
  @moduledoc """
  Schedules a credential's deletion, and cancels it.

      PUT    /api/credentials/:id/scheduled_deletion
      DELETE /api/credentials/:id/scheduled_deletion

  Only the credential's owner may do either (`:delete_credential`), so the
  service account hears 403 `forbidden`. Scheduling unlinks the credential
  from every project at once, so jobs stop getting it, and Lightning deletes
  it after the instance's retention period. Scheduling one that is already
  scheduled changes nothing. Cancelling one that isn't scheduled answers 404.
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

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    with {:ok, credential} <- target(conn) do
      case Credentials.schedule_credential_deletion(
             credential,
             conn.assigns.current_resource
           ) do
        {:ok, credential} ->
          CredentialController.render_credential(conn, credential)

        {:error, :scheduled_for_deletion} ->
          CredentialController.render_credential(conn, credential)

        error ->
          error
      end
    end
  end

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
      fn id ->
        case Credentials.get_credential(id) do
          nil -> {:error, :not_found}
          credential -> {:ok, credential}
        end
      end
    )
  end
end
