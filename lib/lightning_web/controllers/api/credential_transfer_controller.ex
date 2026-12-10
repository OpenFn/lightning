defmodule LightningWeb.API.CredentialTransferController do
  @moduledoc """
  Starts and cancels the transfer of a credential to another user.

      PUT    /api/credentials/:id/transfer   {"recipient": "grace@example.com"}
      DELETE /api/credentials/:id/transfer

  Only the owner may (`:delete_credential`, which is owner-only), so the
  service account hears 403 `forbidden`. The recipient must be a member of
  every project the credential is linked to. Starting a transfer emails the
  owner a link to confirm; ownership moves once they follow it, and the
  recipient is emailed then. A pending transfer can be cancelled until then.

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

  plug AuthorizeAction, {:credentials, :delete_credential}

  @details %{
    not_found: "names no user",
    no_access: "is not a member of every project the credential is linked to",
    not_allowed: "can't be you",
    format: "must be an email address",
    required: "can't be blank"
  }

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    owner = conn.assigns.current_resource
    body = conn.body_params

    with :ok <- transfers_allowed(),
         {:ok, credential} <- target(conn),
         :ok <- not_scheduled(credential),
         :ok <- Request.check_object(body),
         :ok <- Errors.refuse(Request.unknown_keys(body, [], [:recipient])),
         {:ok, receiver} <- recipient(body["recipient"], owner, credential) do
      if credential.transfer_status == :pending do
        CredentialController.render_credential(conn, credential)
      else
        with :ok <-
               Credentials.initiate_credential_transfer(
                 owner,
                 receiver,
                 credential
               ) do
          CredentialController.render_credential(
            conn,
            Credentials.get_credential(credential.id)
          )
        end
      end
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with :ok <- transfers_allowed(),
         {:ok, credential} <- target(conn) do
      case Credentials.revoke_transfer(
             credential.id,
             conn.assigns.current_resource
           ) do
        {:ok, credential} ->
          CredentialController.render_credential(conn, credential)

        {:error, :not_pending} ->
          {:error, :not_found}

        {:error, :not_owner} ->
          {:error, :forbidden}

        error ->
          error
      end
    end
  end

  defp transfers_allowed do
    allowed? =
      :lightning
      |> Application.fetch_env!(LightningWeb)
      |> Keyword.get(:allow_credential_transfer, false)

    if allowed?, do: :ok, else: {:error, Problem.new(:not_implemented)}
  end

  defp not_scheduled(%{scheduled_deletion: nil}), do: :ok
  defp not_scheduled(_credential), do: {:error, :scheduled_for_deletion}

  defp recipient(email, owner, credential) when is_binary(email) do
    changeset =
      email
      |> Credentials.credential_transfer_changeset()
      |> Credentials.validate_credential_transfer(owner, credential)

    if changeset.valid? do
      {:ok, Accounts.get_user_by_email(email)}
    else
      changeset.errors
      |> Enum.map(fn {_field, {_message, opts}} -> code(opts) end)
      |> Enum.uniq()
      |> Enum.map(&Errors.entry([:recipient], {@details[&1], code: &1}))
      |> Errors.refuse()
    end
  end

  defp recipient(nil, _owner, _credential),
    do:
      Errors.refuse([
        Errors.entry([:recipient], {@details.required, code: :required})
      ])

  defp recipient(_other, _owner, _credential),
    do: Errors.refuse([Errors.entry([:recipient], {"is invalid", code: :type})])

  defp code(opts) do
    cond do
      opts[:code] in Map.keys(@details) -> opts[:code]
      opts[:validation] == :required -> :required
      true -> :format
    end
  end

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
