defmodule LightningWeb.API.CredentialLifecycleController do
  @moduledoc """
  The routes under one credential that its owner uses to look after it:
  scheduling and cancelling its deletion, its environments, and transferring
  it to another user.

      PUT    /api/credentials/:id/scheduled_deletion
      DELETE /api/credentials/:id/scheduled_deletion
      GET    /api/credentials/:id/environments
      PUT    /api/credentials/:id/environments/:name
      DELETE /api/credentials/:id/environments/:name
      PUT    /api/credentials/:id/transfer
      DELETE /api/credentials/:id/transfer

  Scheduling a deletion and transfers are for the owner alone, as deleting
  is, so anyone else, the service account included, hears 403 `forbidden`
  whether or not the credential exists. Environments follow editing: the owner
  or the service account. The service account, who may see every credential,
  hears 404 for an unknown id there.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias Lightning.Policies.Permissions
  alias LightningWeb.API.CredentialController
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:credentials, :delete_credential}
       when action in [:schedule_deletion, :cancel_deletion]

  plug AuthorizeAction,
       {:credentials, :edit_credential}
       when action in [:environments, :put_environment, :delete_environment]

  plug AuthorizeAction,
       {:credentials, :transfer_credential}
       when action in [:start_transfer, :cancel_transfer]

  @max_environments 5
  @environment_name ~r/\A[a-z0-9][a-z0-9_-]{0,31}\z/

  ## Scheduled deletion

  @doc """
  Schedules the credential's deletion. It is unlinked from every project at
  once, so jobs stop getting it. Scheduling one that is already scheduled
  changes nothing.
  """
  def schedule_deletion(conn, _params) do
    with {:ok, credential} <- owned(conn, :delete_credential) do
      if credential.scheduled_deletion do
        CredentialController.render_credential(conn, credential)
      else
        with {:ok, credential} <-
               Credentials.schedule_credential_deletion(
                 credential,
                 conn.assigns.current_resource
               ),
             do: CredentialController.render_credential(conn, credential)
      end
    end
  end

  @doc """
  Cancels a scheduled deletion. Links removed when it was scheduled are not
  restored. A credential that isn't scheduled answers 404.
  """
  def cancel_deletion(conn, _params) do
    with {:ok, credential} <- owned(conn, :delete_credential),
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

  ## Environments

  @doc "Lists the names of the credential's environments, never their bodies."
  def environments(conn, _params) do
    with {:ok, credential} <- editable(conn) do
      json(conn, %{data: Credentials.list_environments(credential)})
    end
  end

  @doc """
  Creates the environment or replaces its body, checked against the
  credential's schema. A credential holds at most five.
  """
  def put_environment(conn, %{"name" => name}) do
    with {:ok, credential} <- editable(conn),
         {:ok, key_entries} <- Request.check(conn, nil, [:body]),
         existing = Credentials.list_environments(credential),
         exists? = Enum.any?(existing, &(&1.name == name)),
         :ok <-
           Errors.refuse(
             key_entries ++
               name_entries(name, exists?, length(existing)) ++
               body_entries(conn.body_params)
           ),
         :ok <- Credentials.check_catalogue(credential.schema),
         {:ok, _credential} <-
           Credentials.update_credential(
             credential,
             %{
               "credential_bodies" => [
                 %{"name" => name, "body" => conn.body_params["body"]}
               ]
             },
             conn.assigns.current_resource
           ) do
      environment =
        credential
        |> Credentials.list_environments()
        |> Enum.find(&(&1.name == name))

      conn
      |> put_status(if exists?, do: :ok, else: :created)
      |> json(%{data: environment})
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error,
         Errors.problem(changeset, %{}, path: [])
         |> repoint_body()}

      other ->
        other
    end
  end

  # A body refused by the schema is placed by the context at
  # `credential_bodies/0/body/<key>`. This route takes the body at `#/body`.
  defp repoint_body(%Problem{} = problem) do
    Map.update(problem, :errors, nil, fn
      nil ->
        nil

      entries ->
        Enum.map(entries, fn
          %{pointer: "#/credential_bodies/0/body" <> rest} = entry ->
            %{entry | pointer: "#/body" <> rest}

          %{pointer: "#/credential_bodies/0/name"} = entry ->
            entry |> Map.delete(:pointer) |> Map.put(:path, "name")

          entry ->
            entry
        end)
    end)
  end

  defp name_entries(name, exists?, count) do
    cond do
      not Regex.match?(@environment_name, name) ->
        [
          Errors.entry(
            {:path, :name},
            {"must be lowercase letters, digits, - and _, starting with a " <>
               "letter or digit, at most 32 characters", code: :format}
          )
        ]

      not exists? and count >= @max_environments ->
        [
          Errors.entry(
            {:path, :name},
            {"a credential has at most %{count} environments",
             code: :exceeds_limit, count: @max_environments}
          )
        ]

      true ->
        []
    end
  end

  defp body_entries(%{"body" => %{}}), do: []

  defp body_entries(%{"body" => _}),
    do: [Errors.entry([:body], {"must be an object", code: :type})]

  defp body_entries(_body),
    do: [Errors.entry([:body], {"can't be blank", code: :required})]

  @doc """
  Deletes the environment. The last one can't be deleted.
  """
  def delete_environment(conn, %{"name" => name}) do
    with {:ok, credential} <- editable(conn),
         existing = Credentials.list_environments(credential),
         :ok <- environment_exists(existing, name),
         :ok <- not_last(existing),
         {:ok, _credential} <-
           Credentials.update_credential(
             credential,
             %{"delete_environments" => [name]},
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp environment_exists(existing, name) do
    if Enum.any?(existing, &(&1.name == name)),
      do: :ok,
      else: {:error, :not_found}
  end

  defp not_last([_only]),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, :name},
          {"a credential must keep one environment", code: :required}
        )
      ])

  defp not_last(_existing), do: :ok

  ## Transfer

  @doc """
  Starts a transfer to the user with the `recipient` email. The owner is
  emailed a link to confirm it; ownership moves only when they follow it.
  """
  def start_transfer(conn, _params) do
    with {:ok, credential} <- owned(conn, :transfer_credential),
         :ok <- transfers_allowed(),
         {:ok, key_entries} <- Request.check(conn, nil, [:recipient]),
         :ok <- Errors.refuse(key_entries ++ recipient_entries(conn.body_params)),
         {:ok, receiver} <- recipient(conn, credential),
         :ok <-
           Credentials.initiate_credential_transfer(
             conn.assigns.current_resource,
             receiver,
             credential
           ) do
      CredentialController.render_credential(
        conn,
        Credentials.get_credential(credential.id)
      )
    end
  end

  defp transfers_allowed do
    allowed? =
      :lightning
      |> Application.get_env(LightningWeb, [])
      |> Keyword.get(:allow_credential_transfer, false)

    if allowed?, do: :ok, else: {:error, Problem.new(:not_implemented)}
  end

  defp recipient_entries(%{"recipient" => email}) when is_binary(email), do: []

  defp recipient_entries(%{"recipient" => _}),
    do: [Errors.entry([:recipient], {"is invalid", code: :type})]

  defp recipient_entries(_body),
    do: [Errors.entry([:recipient], {"can't be blank", code: :required})]

  defp recipient(conn, credential) do
    changeset =
      conn.body_params["recipient"]
      |> Credentials.credential_transfer_changeset()
      |> Credentials.validate_credential_transfer(
        conn.assigns.current_resource,
        credential
      )

    if changeset.valid? do
      {:ok,
       Lightning.Accounts.get_user_by_email(
         Ecto.Changeset.get_field(changeset, :email)
       )}
    else
      {:error, Errors.problem(changeset, %{email: :recipient})}
    end
  end

  @doc """
  Cancels a pending transfer. One that isn't pending answers 404.
  """
  def cancel_transfer(conn, _params) do
    with {:ok, credential} <- owned(conn, :transfer_credential) do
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

  ## Targets

  # Owner-only routes: nobody but the owner learns whether the credential
  # exists, as on DELETE /api/credentials/:id.
  defp owned(conn, action) do
    Target.record(
      conn.assigns.scope,
      Request.param(conn, "id"),
      {:credentials, action},
      &fetch/1
    )
  end

  # Whoever may see every credential (the service account) hears 404 for an
  # unknown id; a caller who can see the credential but may not edit it hears
  # 403.
  defp editable(conn) do
    scope = conn.assigns.scope

    with {:ok, credential} <-
           Target.record(
             scope,
             Request.param(conn, "id"),
             {:credentials, :see_credential},
             &fetch/1
           ),
         :ok <-
           Permissions.permit(:credentials, :edit_credential, scope, credential),
         do: {:ok, credential}
  end

  defp fetch(id) do
    case Credentials.get_credential(id) do
      nil -> {:error, :not_found}
      credential -> {:ok, Credentials.preload_links(credential)}
    end
  end
end
