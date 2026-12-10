defmodule LightningWeb.API.CredentialEnvironmentController do
  @moduledoc """
  A credential's environments: one body per environment, such as `main` and
  `staging`, so a project and its sandboxes can use different secrets.

      GET    /api/credentials/:id/environments
      PUT    /api/credentials/:id/environments/:name
      DELETE /api/credentials/:id/environments/:name

  Only whoever may edit the credential (`:edit_credential`: its owner, or the
  service account) may use these, and a credential scheduled for deletion
  answers 409. Bodies are never returned. A credential has between one and
  five environments.
  """
  use LightningWeb, :controller

  alias Lightning.Credentials
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:credentials, :edit_credential}

  @max_environments 5
  @name_format ~r/\A[a-z0-9][a-z0-9_-]{0,31}\z/

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, _params) do
    with {:ok, credential} <- target(conn) do
      json(conn, %{
        data:
          Enum.map(
            Credentials.list_credential_environments(credential),
            &environment/1
          )
      })
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params
    name = conn.path_params["name"]

    with {:ok, credential} <- target(conn),
         :ok <- Request.check_object(body),
         existing = Credentials.list_credential_environments(credential),
         new? = not Enum.any?(existing, &(&1.name == name)),
         :ok <- Errors.refuse(body_entries(body, name, new?, existing)),
         {:ok, _credential} <-
           Credentials.update_credential(
             credential,
             %{
               "credential_bodies" => [%{"name" => name, "body" => body["body"]}]
             },
             conn.assigns.current_resource
           ) do
      environment =
        credential
        |> Credentials.list_credential_environments()
        |> Enum.find(&(&1.name == name))

      conn
      |> put_status(if new?, do: :created, else: :ok)
      |> json(%{data: environment(environment)})
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    name = conn.path_params["name"]

    with {:ok, credential} <- target(conn),
         existing = Credentials.list_credential_environments(credential),
         :ok <- held(existing, name),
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

  defp body_entries(body, name, new?, existing) do
    Request.unknown_keys(body, [], [:body]) ++
      name_entries(name) ++
      limit_entries(new?, existing) ++
      value_entries(body)
  end

  defp name_entries(name) do
    if Regex.match?(@name_format, name),
      do: [],
      else: [
        Errors.entry(
          {:path, :name},
          {"must be lowercase letters, digits, - and _, at most 32 characters",
           code: :format}
        )
      ]
  end

  defp limit_entries(true, existing) when length(existing) >= @max_environments,
    do: [
      Errors.entry(
        {:path, :name},
        {"a credential has at most 5 environments", code: :exceeds_limit}
      )
    ]

  defp limit_entries(_new?, _existing), do: []

  defp value_entries(%{"body" => %{}}), do: []

  defp value_entries(%{"body" => _other}),
    do: [Errors.entry([:body], {"is invalid", code: :type})]

  defp value_entries(_body),
    do: [Errors.entry([:body], {"can't be blank", code: :required})]

  defp held(existing, name) do
    if Enum.any?(existing, &(&1.name == name)),
      do: :ok,
      else: {:error, :not_found}
  end

  defp not_last([_only]),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, :name},
          {"a credential keeps at least one environment", code: :required}
        )
      ])

  defp not_last(_existing), do: :ok

  defp environment(environment),
    do: Map.take(environment, [:name, :inserted_at, :updated_at])

  defp target(conn) do
    Target.record(
      conn.assigns.scope,
      Request.param(conn, "id"),
      {:credentials, :edit_credential},
      fn id ->
        case Credentials.get_credential(id) do
          nil -> {:error, :not_found}
          credential -> {:ok, credential}
        end
      end
    )
  end
end
