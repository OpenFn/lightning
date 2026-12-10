defmodule LightningWeb.ExperimentChecks.Admin.Helpers do
  @moduledoc false
  # Shared setup for the frozen ADMIN checks. Everything here drives Lightning
  # over HTTP or uses factories and helpers that exist at the base commit.

  import Phoenix.ConnTest
  import Plug.Conn

  @endpoint LightningWeb.Endpoint

  alias Lightning.ServiceAccountHelpers

  @doc "A conn that asks for JSON."
  def json(conn), do: put_req_header(conn, "accept", "application/json")

  @doc """
  Registers a fresh service account as the instance's one and returns
  `{account, private_key}`.
  """
  def register_service_account do
    {account, private_key} = ServiceAccountHelpers.service_account_with_key()
    Mox.stub(Lightning.MockConfig, :service_account, fn -> account end)
    {account, private_key}
  end

  @doc "The token endpoint, read from the discovery document over HTTP."
  def token_endpoint do
    build_conn()
    |> get("/.well-known/oauth-authorization-server")
    |> json_response(200)
    |> Map.fetch!("token_endpoint")
  end

  @doc """
  Trades a signed assertion for an access token at `POST /api/oauth/token`,
  asking for `scopes`. Returns the conn of that response.
  """
  def request_token({account, private_key}, scopes) do
    claims = ServiceAccountHelpers.assertion_claims(account, token_endpoint())
    assertion = ServiceAccountHelpers.sign_assertion(private_key, claims)

    build_conn()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(
      "/api/oauth/token",
      URI.encode_query(%{
        "grant_type" => "client_credentials",
        "client_assertion_type" =>
          "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
        "client_assertion" => assertion,
        "scope" => Enum.join(scopes, " ")
      })
    )
  end

  @doc """
  A JSON conn bearing a service account access token for `scopes`, obtained
  over HTTP from the token endpoint. If the endpoint refuses (for instance a
  scope it doesn't issue), the conn carries no token, so the check fails on
  the route it is testing rather than here.
  """
  def service_account_conn(scopes) do
    sa = register_service_account()
    resp = request_token(sa, scopes)

    conn = json(build_conn())

    case resp.status do
      200 ->
        token = resp |> json_response(200) |> Map.fetch!("access_token")
        put_req_header(conn, "authorization", "Bearer " <> token)

      _ ->
        conn
    end
  end

  @doc "A JSON conn bearing a personal access token for `user`."
  def pat_conn(user) do
    token = Lightning.Accounts.generate_api_token(user)

    build_conn()
    |> json()
    |> put_req_header("authorization", "Bearer " <> token)
  end

  @doc "The JSON body of a response, whatever its status."
  def body(conn), do: Jason.decode!(conn.resp_body)

  @doc "The `code` of a problem document."
  def code(conn), do: body(conn)["code"]

  def reload(struct), do: Lightning.Repo.reload!(struct)
end
