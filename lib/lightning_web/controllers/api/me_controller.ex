defmodule LightningWeb.API.MeController do
  @moduledoc """
  The signed-in person: their account, their own project memberships with
  what each lets them do, and their personal access tokens. Only `/api/v3`
  routes here.

  A caller with no account of its own, the service account or a repo
  connection, gets 403 `forbidden`.

  `GET /api/v3/me/memberships` and `GET /api/v3/me/tokens` are paginated. Each
  takes `page` (default 1) and `page_size` (default 10, at most 100).
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Projects
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.StepUp
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MeJSON

  plug AuthorizeAction,
       {:users, :read_own_account}
       when action in [:show, :memberships, :tokens]

  plug AuthorizeAction,
       {:users, :manage_own_account}
       when action in [:create_token, :delete_token, :delete_github_connection]

  @doc """
  The caller's account: email, names, whether MFA is set up, the instance
  `role`, and what the settings page shows: when they joined, their contact
  preference, a scheduled deletion and whether GitHub is connected.
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params),
    do: render(conn, "show.json", user: conn.assigns.scope.actor, conn: conn)

  @doc """
  A page of the caller's memberships, each with its role and the abilities the
  project's policy gives it, in the projects `GET /api/v3/projects` lists, by
  project name.
  """
  @spec memberships(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def memberships(conn, params) do
    page =
      Projects.paginate_memberships_for(
        conn.assigns.scope,
        Filters.page(params)
      )

    render(conn, "memberships.json", page: page, conn: conn)
  end

  @doc """
  A page of the caller's own personal access tokens, newest first, none of
  them whole.
  """
  @spec tokens(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def tokens(conn, params) do
    page =
      Accounts.paginate_api_tokens(
        conn.assigns.scope.actor,
        Filters.page(params)
      )

    render(conn, "tokens.json", page: page, conn: conn)
  end

  @doc """
  Creates a personal access token, on a session token that has stepped up,
  and answers 201 with the whole token. It is never shown again. Any other
  token is 403 `forbidden`, and a session that hasn't stepped up 403
  `step_up_required`.
  """
  @spec create_token(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def create_token(conn, _params) do
    with :ok <- StepUp.require_step_up(conn) do
      {token, entry} = Accounts.create_api_token(conn.assigns.scope.actor)

      conn
      |> put_status(201)
      |> put_resp_header("cache-control", "no-store")
      |> render("token_created.json", token: token, entry: entry, conn: conn)
    end
  end

  @doc """
  Revokes one of the caller's own personal access tokens at once, on every
  route; a token can revoke itself. 204. An id that isn't a UUID is 400
  `invalid_parameter`, and one that names no token of the caller's 404.
  """
  @spec delete_token(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def delete_token(conn, _params) do
    user = conn.assigns.scope.actor

    with {:ok, id} <- Request.id(Request.param(conn, "id")),
         %{} = token <-
           Accounts.get_own_api_token(user, id) || {:error, :not_found},
         {:ok, _deleted} <- Accounts.delete_token(token) do
      send_resp(conn, 204, "")
    end
  end

  @doc """
  Forgets the caller's GitHub connection and asks GitHub to revoke it, on a
  session token. 204 even when nothing was connected or GitHub can't be
  reached; any other token is 403 `forbidden`.
  """
  @spec delete_github_connection(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def delete_github_connection(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn),
         {:ok, _user} <- forget_github(user) do
      send_resp(conn, 204, "")
    end
  end

  # Nothing stored, nothing to ask GitHub to revoke.
  defp forget_github(%{github_oauth_token: nil} = user), do: {:ok, user}

  defp forget_github(user),
    do: Lightning.VersionControl.delete_github_oauth_grant(user)
end
