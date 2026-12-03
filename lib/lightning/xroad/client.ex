defmodule Lightning.XRoad.Client do
  @moduledoc """
  The calls Lightning makes to its X-Road Security Server, and no others:
  `listClients`, `listMethods`, `allowedMethods`, `getOpenAPI`, and one `GET`
  to a service. Every path is built from a checked `Lightning.XRoad.Id`, so a
  request can't steer Lightning to any other URL.

  Each call sends `X-Road-Client` with OpenFn's client id and
  `Accept: application/json`, presents the stored client certificate if
  there is one, and gives up after 10 seconds.

  An X-Road refusal is a JSON body `{"type", "message", "detail"}`.
  It comes back as `{:error, {:xroad, type, message, status}}`, and is logged
  here, with X-Road's `detail` id, at the warning level: it's the far side's
  configuration, not a fault in Lightning.
  """
  alias Lightning.XRoad.Id
  alias Lightning.XRoad.Settings

  require Logger

  @timeout 10_000

  @type refusal ::
          {:xroad, type :: String.t(), message :: String.t() | nil,
           status :: pos_integer()}
          | {:http, status :: pos_integer()}
          | :timeout
          | {:transport, term()}
          | :unreadable

  @type member :: %{
          object_type: String.t(),
          instance: String.t(),
          member_class: String.t(),
          member_code: String.t(),
          subsystem_code: String.t() | nil,
          name: String.t() | nil
        }

  @doc """
  Every member and subsystem on the instance. Reads JSON, or the XML an older
  Security Server answers with.
  """
  @spec list_clients(Settings.t()) :: {:ok, [member()]} | {:error, refusal()}
  def list_clients(%Settings{} = settings) do
    with {:ok, %{body: body}} <- request(settings, "/listClients") do
      Lightning.XRoad.ClientList.parse(body)
    end
  end

  @doc "Every service the subsystem offers, as X-Road's JSON lists them."
  @spec list_methods(Settings.t(), Id.t()) ::
          {:ok, [map()]} | {:error, refusal()}
  def list_methods(%Settings{} = settings, %Id{} = id),
    do: services(settings, "/r1/#{Id.subsystem_path(id)}/listMethods")

  @doc "The subsystem's services OpenFn's subsystem is granted."
  @spec allowed_methods(Settings.t(), Id.t()) ::
          {:ok, [map()]} | {:error, refusal()}
  def allowed_methods(%Settings{} = settings, %Id{} = id),
    do: services(settings, "/r1/#{Id.subsystem_path(id)}/allowedMethods")

  @doc """
  The `info.title` and `info.description` of a service's OpenAPI
  description, which may be JSON or YAML.
  """
  @spec open_api_info(Settings.t(), Id.t()) ::
          {:ok, %{title: String.t() | nil, description: String.t() | nil}}
          | {:error, refusal()}
  def open_api_info(%Settings{} = settings, %Id{service_code: code} = id)
      when is_binary(code) do
    query = URI.encode_query(%{"serviceCode" => code})
    path = "/r1/#{Id.subsystem_path(id)}/getOpenAPI?#{query}"

    with {:ok, %{body: body}} <- request(settings, path) do
      case decode_any(body) do
        {:ok, %{"info" => %{} = info}} ->
          {:ok,
           %{title: text(info["title"]), description: text(info["description"])}}

        _other ->
          {:error, :unreadable}
      end
    end
  end

  @doc """
  One `GET` to `endpoint_path` on the service. `endpoint_path` comes from the
  service's own `endpoint_list` and must already be a plain path
  (`plain_path?/1`).

  Answers `{:ok, status}` for any answer that isn't an X-Road refusal, the
  service's own errors included.
  """
  @spec get(Settings.t(), Id.t(), String.t()) ::
          {:ok, pos_integer()} | {:error, refusal()}
  def get(%Settings{} = settings, %Id{} = id, endpoint_path) do
    true = plain_path?(endpoint_path)

    case request(settings, "/r1/#{Id.service_path(id)}#{endpoint_path}",
           accept_any_status: true
         ) do
      {:ok, %{status: status}} -> {:ok, status}
      {:error, _refusal} = error -> error
    end
  end

  @doc """
  Whether an endpoint path from X-Road can be called as it is: it starts with
  `/` and holds only unreserved characters and `/`, so no placeholder, `*`,
  query or `..` segment.
  """
  @spec plain_path?(term()) :: boolean()
  def plain_path?(path) when is_binary(path) do
    Regex.match?(~r{\A(/[A-Za-z0-9._~\-]*)+\z}, path) and
      not Enum.any?(String.split(path, "/"), &(&1 in [".", ".."]))
  end

  def plain_path?(_path), do: false

  defp services(settings, path) do
    with {:ok, %{body: body}} <- request(settings, path) do
      case Jason.decode(body) do
        {:ok, %{"service" => services}} when is_list(services) ->
          {:ok, Enum.filter(services, &is_map/1)}

        _other ->
          {:error, :unreadable}
      end
    end
  end

  defp request(settings, path, opts \\ []) do
    url = String.trim_trailing(settings.security_server_url, "/") <> path

    settings
    |> client()
    |> Tesla.get(url,
      headers: [
        {"x-road-client", Settings.client_id(settings)},
        {"accept", "application/json"}
      ]
    )
    |> classify(path, opts)
  end

  defp classify({:ok, %Tesla.Env{status: status, body: body} = env}, path, opts) do
    case xroad_refusal(env) do
      {type, message, detail} ->
        Logger.warning(
          "X-Road refused #{path}: #{type} (#{status}) #{message} detail=#{detail}"
        )

        {:error, {:xroad, type, message, status}}

      nil when status in 200..299 ->
        {:ok, %{status: status, body: body}}

      nil ->
        if opts[:accept_any_status],
          do: {:ok, %{status: status, body: body}},
          else: failed(path, {:http, status})
    end
  end

  defp classify({:error, reason}, path, _opts) do
    case reason do
      :timeout -> failed(path, :timeout)
      %Mint.TransportError{reason: :timeout} -> failed(path, :timeout)
      other -> failed(path, {:transport, other})
    end
  end

  defp failed(path, reason) do
    Logger.info("X-Road call #{path} failed: #{inspect(reason)}")
    {:error, reason}
  end

  # X-Road answers a refusal with a JSON body naming its error type, such as
  # `server.serverproxy.access_denied`, and a `detail` id to look up in the
  # Security Server's logs.
  defp xroad_refusal(%Tesla.Env{body: body} = env) when is_binary(body) do
    with {:ok, %{"type" => type} = error} when is_binary(type) <-
           Jason.decode(body),
         true <-
           xroad_type?(type) or Tesla.get_header(env, "x-road-error") != nil do
      {type, text(error["message"]), error["detail"]}
    else
      _not_a_refusal -> nil
    end
  end

  defp xroad_refusal(_env), do: nil

  defp xroad_type?(type),
    do: String.starts_with?(String.downcase(type), ["server.", "client."])

  defp client(settings) do
    Tesla.client([], adapter(settings))
  end

  defp adapter(settings) do
    case Application.get_env(:lightning, __MODULE__, [])[:adapter] do
      nil ->
        {Tesla.Adapter.Mint,
         timeout: @timeout,
         body_as: :plain,
         transport_opts: [timeout: @timeout] ++ certificate_opts(settings)}

      adapter ->
        adapter
    end
  end

  defp certificate_opts(%Settings{tls_cert: cert, tls_key: key})
       when is_binary(cert) and is_binary(key) do
    [{:Certificate, cert_der, _} | _] = :public_key.pem_decode(cert)
    [{key_type, key_der, _} | _] = :public_key.pem_decode(key)
    [cert: cert_der, key: {key_type, key_der}]
  end

  defp certificate_opts(_settings), do: []

  defp decode_any(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _not_json} -> YamlElixir.read_from_string(body)
    end
  rescue
    _unreadable -> {:error, :unreadable}
  end

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(_value), do: nil
end
