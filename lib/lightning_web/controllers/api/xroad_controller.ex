defmodule LightningWeb.API.XRoadController do
  @moduledoc """
  The instance's X-Road setting, its directory and connection tests. Anyone
  signed in may read the setting, read the directory and test a connection;
  only a superuser or the service account may change the setting. The
  service account needs `organizations:write` for any of them.

  `GET /api/organization/xroad` reads the setting, or answers 404
  `not_found` when none is made. `tls_key` is never returned; `has_tls_key`
  says whether one is stored.

  `PUT /api/organization/xroad` makes the setting (201) or replaces it (200).
  It takes `security_server_url`, `client_id` (`INSTANCE/CLASS/MEMBER/SUBSYSTEM`)
  and `member_name`, all required, and `tls_cert` and `tls_key`, a PEM
  certificate and its key. A replace that leaves out `tls_key` keeps the
  stored one.

  `GET /api/organization/xroad/directory` lists everyone on the X-Road
  instance and their services, cached five minutes; `refresh=true` asks the
  Security Server again. 502 `security_server_unreachable` when it doesn't
  answer `listClients`.

  `POST /api/organization/xroad/connection_tests` takes `service_id`
  (`INSTANCE/CLASS/MEMBER/SUBSYSTEM/SERVICE`) and answers 200 with whether
  the service could be reached, whatever the far side says.
  """
  use LightningWeb, :controller

  alias Lightning.Policies.Permissions
  alias Lightning.Policies.XRoad, as: Policy
  alias Lightning.XRoad
  alias Lightning.XRoad.Id
  alias Lightning.XRoad.Settings
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  @fields [:security_server_url, :client_id, :member_name, :tls_cert, :tls_key]

  plug AuthorizeAction, {Policy, :read_xroad} when action in [:show, :directory]
  plug AuthorizeAction, {Policy, :write_xroad} when action == :update
  plug AuthorizeAction, {Policy, :test_xroad} when action == :connection_test

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show(conn, _params) do
    case XRoad.get_settings() do
      nil -> {:error, :not_found}
      settings -> json(conn, %{data: identity(settings)})
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params

    with :ok <- Permissions.permit(Policy, :write_xroad, conn.assigns.scope, nil),
         :ok <- Request.check_object(body),
         :ok <- Errors.refuse(Request.unknown_keys(body, [], @fields)),
         {:ok, settings, outcome} <-
           XRoad.save_settings(Map.take(body, Enum.map(@fields, &to_string/1))) do
      conn
      |> put_status(if(outcome == :created, do: :created, else: :ok))
      |> json(%{data: identity(settings)})
    end
  end

  @spec directory(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def directory(conn, params) do
    case XRoad.directory(refresh: params["refresh"] == "true") do
      {:ok, directory} ->
        json(conn, %{data: directory_data(directory)})

      {:error, :security_server_unreachable} ->
        {:error, Problem.new(:security_server_unreachable)}

      {:error, :not_found} = error ->
        error
    end
  end

  @spec connection_test(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def connection_test(conn, _params) do
    body = conn.body_params

    with :ok <- Request.check_object(body),
         {:ok, service} <- service_id(body),
         {:ok, result} <- XRoad.test_connection(service) do
      json(conn, %{data: %{type: "connection_tests", attributes: result}})
    end
  end

  defp service_id(body) do
    unknown = Request.unknown_keys(body, [], [:service_id])

    problem =
      case body["service_id"] do
        nil ->
          [Errors.entry(["service_id"], {"can't be blank", code: :required})]

        value ->
          case Id.parse_service(value) do
            {:ok, _id} ->
              []

            :error ->
              [
                Errors.entry(
                  ["service_id"],
                  {"is not INSTANCE/CLASS/MEMBER/SUBSYSTEM/SERVICE",
                   code: :format}
                )
              ]
          end
      end

    with :ok <- Errors.refuse(unknown ++ problem) do
      Id.parse_service(body["service_id"])
    end
  end

  defp identity(%Settings{} = settings) do
    %{
      type: "xroad_identities",
      id: settings.id,
      attributes: %{
        instance: settings.instance,
        member_class: settings.member_class,
        member_code: settings.member_code,
        member_name: settings.member_name,
        client_id: Settings.client_id(settings),
        subsystems: [
          %{code: settings.subsystem_code, description: nil, openfn: true}
        ],
        certificates: [],
        security_servers: [
          %{
            id: settings.id,
            code: URI.parse(settings.security_server_url).host,
            address: settings.security_server_url,
            version: nil,
            enabled: true,
            last_seen_at: settings.last_seen_at
          }
        ],
        tls_cert: settings.tls_cert,
        has_tls_key: settings.tls_key != nil,
        updated_at: settings.updated_at
      }
    }
  end

  defp directory_data(directory) do
    %{
      type: "xroad_directories",
      id: directory.id,
      attributes: %{
        instance: directory.instance,
        synced_at: directory.synced_at,
        members: directory.members
      }
    }
  end
end
