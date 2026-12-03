defmodule Lightning.XRoadHelpers do
  @moduledoc """
  A pretend X-Road Security Server on Bypass, and the setting that points
  Lightning at it.
  """
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn

  @client_id "MG-TEST/GOV/OPENFN-PROVIDER/subsystem-test"

  @doc "OpenFn's client id in every test setting."
  def client_id, do: @client_id

  @doc "The instance's X-Road setting, pointed at `bypass`."
  def insert_xroad_settings(bypass, attrs \\ %{}) do
    {:ok, settings, :created} =
      %{
        "security_server_url" => "http://localhost:#{bypass.port}",
        "client_id" => @client_id,
        "member_name" => "OpenFn"
      }
      |> Map.merge(attrs)
      |> Lightning.XRoad.save_settings()

    settings
  end

  @doc "A fresh self-signed certificate and its key, as PEM."
  def pem_pair do
    %{cert: der, key: key} = :public_key.pkix_test_root_cert(~c"X-Road test", [])

    cert = :public_key.pem_encode([{:Certificate, der, :not_encrypted}])

    key =
      :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])

    {cert, key}
  end

  @doc "A JSON conn bearing `token` as a bearer token."
  def bearer(token) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  @doc "A JSON conn bearing `user`'s personal access token."
  def as_user(user), do: bearer(Lightning.Accounts.generate_api_token(user))

  @doc """
  Answers `GET path` on `bypass` with `body` (encoded as JSON unless it's a
  binary) and `status`, checking the call carries OpenFn's `X-Road-Client`.
  """
  def answer(bypass, path, body, status \\ 200) do
    Bypass.stub(bypass, "GET", path, fn conn ->
      assert get_req_header(conn, "x-road-client") == [@client_id]
      reply(conn, status, body)
    end)
  end

  @doc "An X-Road refusal body for `type`."
  def refusal(type),
    do: %{
      "type" => type,
      "message" => "Refused",
      "detail" => "3f8a0c4e-detail"
    }

  @doc "A `listClients` JSON entry for a member or, with `subsystem`, a subsystem."
  def client_entry(class, code, name, subsystem \\ nil) do
    id =
      %{
        "xroad_instance" => "MG-TEST",
        "member_class" => class,
        "member_code" => code,
        "object_type" => if(subsystem, do: "SUBSYSTEM", else: "MEMBER")
      }
      |> then(
        &if subsystem, do: Map.put(&1, "subsystem_code", subsystem), else: &1
      )

    %{"id" => id, "name" => name}
  end

  @doc "A `listMethods`/`allowedMethods` service entry on `subsystem`."
  def service(member_code, subsystem, code, endpoints, type \\ "REST") do
    %{
      "xroad_instance" => "MG-TEST",
      "member_class" => "GOV",
      "member_code" => member_code,
      "subsystem_code" => subsystem,
      "service_code" => code,
      "service_type" => type,
      "object_type" => "SERVICE",
      "endpoint_list" =>
        Enum.map(endpoints, fn {method, path} ->
          %{"method" => method, "path" => path}
        end)
    }
  end

  defp reply(conn, status, body) when is_binary(body),
    do: resp(conn, status, body)

  defp reply(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> resp(status, Jason.encode!(body))
  end
end
