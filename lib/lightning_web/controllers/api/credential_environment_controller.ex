defmodule LightningWeb.API.CredentialEnvironmentController do
  @moduledoc """
  A credential's environments: one body each, such as `main` and `staging`,
  so a project and its sandboxes can use different secrets.

      GET /api/credentials/:id/environments
      PUT /api/credentials/:id/environments/:name
      DELETE /api/credentials/:id/environments/:name

  Bodies are never returned. Only whoever may edit the credential (its owner
  or the service account) may reach these routes; anyone else hears 403
  `forbidden`, whether or not the credential exists. A credential scheduled
  for deletion answers 409 `scheduled_for_deletion`.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias LightningWeb.API.CredentialController
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:credentials, :edit_credential}

  @max_environments 5
  @name_format ~r/^[a-z0-9][a-z0-9_-]{0,31}$/

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, _params) do
    with {:ok, credential} <- target(conn) do
      json(conn, %{
        data:
          Enum.map(
            Credentials.list_credential_environments(credential),
            &environment_data/1
          )
      })
    end
  end

  @doc """
  Creates the environment or replaces its body. Answers 201 when it creates
  and 200 when it replaces, with the environment.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, %{"name" => name}) do
    with {:ok, credential} <- target(conn),
         {:ok, key_entries} <- Request.check(conn, nil, [:body]),
         environments = Credentials.list_credential_environments(credential),
         exists? = Enum.any?(environments, &(&1.name == name)),
         :ok <-
           Errors.refuse(
             key_entries ++
               name_entries(name, exists?, length(environments)) ++
               body_entries(conn.body_params)
           ),
         {:ok, credential} <-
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
        |> Credentials.list_credential_environments()
        |> Enum.find(&(&1.name == name))

      conn
      |> put_status(if exists?, do: :ok, else: :created)
      |> json(%{data: environment_data(environment)})
    end
  end

  @doc """
  Deletes the environment. Deleting the last one is refused, and a name the
  credential doesn't have answers 404.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, %{"name" => name}) do
    with {:ok, credential} <- target(conn),
         environments = Credentials.list_credential_environments(credential),
         :ok <- present(environments, name),
         :ok <- not_last(environments),
         {:ok, _credential} <-
           Credentials.update_credential(
             credential,
             %{"delete_environments" => [name]},
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp target(conn) do
    with {:ok, credential} <-
           Target.record(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:credentials, :edit_credential},
             &CredentialController.fetch_credential/1
           ) do
      if credential.scheduled_deletion,
        do: {:error, :scheduled_for_deletion},
        else: {:ok, credential}
    end
  end

  defp name_entries(name, exists?, count) do
    cond do
      not Regex.match?(@name_format, name) ->
        [
          Errors.entry(
            {:path, "name"},
            {"must be lowercase letters, digits, - and _, starting with a letter or digit, at most 32 characters",
             code: :format}
          )
        ]

      not exists? and count >= @max_environments ->
        [
          Errors.entry(
            {:path, "name"},
            {"a credential has at most %{count} environments",
             code: :exceeds_limit, count: @max_environments}
          )
        ]

      true ->
        []
    end
  end

  defp body_entries(%{"body" => %{}}), do: []

  defp body_entries(%{"body" => _not_an_object}),
    do: [Errors.entry([:body], {"is invalid", code: :type})]

  defp body_entries(_params),
    do: [Errors.entry([:body], {"can't be blank", code: :required})]

  defp present(environments, name) do
    if Enum.any?(environments, &(&1.name == name)),
      do: :ok,
      else: {:error, :not_found}
  end

  defp not_last([_only]),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, "name"},
          {"a credential keeps at least one environment", code: :required}
        )
      ])

  defp not_last(_environments), do: :ok

  defp environment_data(environment) do
    %{
      name: environment.name,
      inserted_at: environment.inserted_at,
      updated_at: environment.updated_at
    }
  end
end
