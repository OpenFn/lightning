defmodule LightningWeb.Plugs.PersonOrServiceAccountAuth do
  @moduledoc """
  Authenticates a request by a service account's access token, the bearer
  tokens `LightningWeb.UserAuth` accepts (a personal access token or a repo
  connection token), or, when there is no `Authorization` header, the session
  token of Lightning's own app (`LightningWeb.SessionToken`).

  A token that declares itself an access token is checked only as one, and the
  service account it speaks for becomes `:current_resource`. Any other bearer
  token gets the answer `UserAuth.authenticate_bearer/2` and
  `UserAuth.require_authenticated_api_resource/2` give it.

  A session token counts only on a request from Lightning's own pages, only
  once its person is fully signed in (MFA done, account not shut out pending
  confirmation), and on a write only with the session's `x-csrf-token`. One
  that fails the first two is no token at all, so the request is refused as if
  it sent nothing. A write without the CSRF token is 400 `invalid_header`.
  It then acts as the person, as a personal access token does.

  It only authenticates. The policies decide what the caller may do, including
  whether its token holds the grant an action needs.

  With `visitors: true` a request that carries no `Authorization` header and no
  usable session isn't refused here: it goes on with `:current_resource` set
  to `nil`, for the action to decide what a visitor may do. Only
  `POST /api/users` takes visitors, for first setup and sign-up.
  """
  import Plug.Conn, only: [assign: 3, get_req_header: 2]

  alias Lightning.ServiceAccount.AccessToken
  alias LightningWeb.API.Problem
  alias LightningWeb.Auth
  alias LightningWeb.SessionToken
  alias LightningWeb.UserAuth

  def init(opts), do: Keyword.get(opts, :visitors, false)

  def call(conn, visitors?) do
    with {:ok, token} <- Auth.bearer_token(conn),
         true <- AccessToken.access_token?(token) do
      authenticate_service_account(conn, token)
    else
      {:error, :missing} ->
        if get_req_header(conn, "authorization") == [],
          do: authenticate_session(conn, visitors?),
          else: authenticate_person(conn)

      _person ->
        authenticate_person(conn)
    end
  end

  defp authenticate_service_account(conn, token) do
    case AccessToken.verify(token) do
      {:ok, service_account} -> assign(conn, :current_resource, service_account)
      {:error, :expired} -> Auth.refuse(conn, :bearer, :expired)
      {:error, :invalid} -> Auth.refuse(conn, :bearer)
    end
  end

  defp authenticate_person(conn) do
    conn
    |> UserAuth.authenticate_bearer([])
    |> UserAuth.require_authenticated_api_resource([])
  end

  defp authenticate_session(conn, visitors?) do
    case SessionToken.read(conn) do
      {%{state: :signed_in, user: user}, conn} ->
        case SessionToken.check_csrf(conn) do
          :ok -> assign(conn, :current_resource, user)
          {:error, problem} -> Problem.halt(conn, problem)
        end

      {_no_session, conn} ->
        if visitors?,
          do: assign(conn, :current_resource, nil),
          else: Auth.refuse(conn, :bearer)
    end
  end
end
