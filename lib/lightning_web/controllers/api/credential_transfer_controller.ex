defmodule LightningWeb.API.CredentialTransferController do
  @moduledoc """
  Starts and cancels the transfer of a credential to another user.

      PUT /api/credentials/:id/transfer
      DELETE /api/credentials/:id/transfer

  Only the credential's owner may, with a personal access token. Lightning
  emails the owner a link to confirm; ownership moves only once they follow
  it, and the recipient is emailed then. Until then the owner may cancel.
  An instance that doesn't allow transfers answers 501 `not_implemented`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Credentials
  alias LightningWeb.API.CredentialController
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # Ownership without the service account: the same rule as deleting.
  plug AuthorizeAction, {:credentials, :delete_credential}

  @doc """
  Starts a transfer to the user whose email is `recipient`. A credential whose
  transfer is already pending answers 200 unchanged and sends no second email;
  cancel it first to send it to someone else.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    owner = conn.assigns.current_resource

    with {:ok, credential} <- target(conn),
         :ok <- transfers_allowed(),
         {:ok, key_entries} <- Request.check(conn, nil, [:recipient]),
         :ok <- Errors.refuse(key_entries) do
      if credential.transfer_status == :pending do
        CredentialController.render_credential(conn, credential)
      else
        start(conn, owner, credential, conn.body_params["recipient"])
      end
    end
  end

  defp start(conn, owner, credential, recipient) when is_binary(recipient) do
    changeset =
      recipient
      |> Credentials.credential_transfer_changeset()
      |> Credentials.validate_credential_transfer(owner, credential)

    with :ok <- refuse_changeset(changeset),
         receiver = Accounts.get_user_by_email(recipient),
         :ok <-
           Credentials.initiate_credential_transfer(owner, receiver, credential) do
      CredentialController.render_credential(
        conn,
        Credentials.get_credential(credential.id)
      )
    end
  end

  defp start(_conn, _owner, _credential, nil),
    do:
      Errors.refuse([
        Errors.entry([:recipient], {"can't be blank", code: :required})
      ])

  defp start(_conn, _owner, _credential, _recipient),
    do: Errors.refuse([Errors.entry([:recipient], {"is invalid", code: :type})])

  defp refuse_changeset(%Ecto.Changeset{valid?: true}), do: :ok

  defp refuse_changeset(changeset),
    do: {:error, Errors.problem(changeset, %{email: :recipient})}

  @doc """
  Cancels a pending transfer. A credential with none pending answers 404.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, credential} <- target(conn),
         {:ok, credential} <-
           revoke(credential, conn.assigns.current_resource) do
      CredentialController.render_credential(conn, credential)
    end
  end

  defp revoke(credential, owner) do
    case Credentials.revoke_transfer(credential.id, owner) do
      {:ok, credential} -> {:ok, credential}
      {:error, :not_pending} -> {:error, :not_found}
      {:error, :not_found} -> {:error, :not_found}
      {:error, %Ecto.Changeset{}} = error -> error
    end
  end

  defp target(conn) do
    with {:ok, credential} <-
           Target.record(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:credentials, :delete_credential},
             &CredentialController.fetch_credential/1
           ) do
      if credential.scheduled_deletion,
        do: {:error, :scheduled_for_deletion},
        else: {:ok, credential}
    end
  end

  defp transfers_allowed do
    if Application.get_env(:lightning, LightningWeb)[:allow_credential_transfer],
      do: :ok,
      else: {:error, Problem.new(:not_implemented)}
  end
end
