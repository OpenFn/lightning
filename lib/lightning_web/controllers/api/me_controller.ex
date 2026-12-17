defmodule LightningWeb.API.MeController do
  @moduledoc """
  The signed-in person: their account, which they may change in part, their
  own project memberships with what each lets them do, and their personal
  access tokens, which they may revoke. New in `2026-12-01`: an earlier
  version gets 404.

  A caller with no account of its own, the service account or a repo
  connection, gets 403 `forbidden`.

  `GET /api/me/memberships` and `GET /api/me/tokens` are paginated. Each
  takes `page` (default 1) and `page_size` (default 10, at most 100).
  """
  use LightningWeb, :controller

  import LightningWeb.API.Version, only: [sigil_V: 2, require_since: 2]

  alias Lightning.Accounts
  alias Lightning.Projects
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug :require_since, ~V[2026-12-01]

  plug AuthorizeAction,
       {:users, :read_own_account}
       when action in [:show, :memberships, :tokens]

  plug AuthorizeAction, {:users, :update_own_account} when action == :update

  plug AuthorizeAction, {:users, :delete_api_token} when action == :delete_token

  # What `PATCH /api/me` may change: the settings page's basic information.
  # Email, password, MFA and deletion have flows of their own, so a key for
  # any of them is refused as unknown rather than ignored.
  @updatable [:first_name, :last_name, :contact_preference]

  @doc """
  The caller's account: email, names, whether MFA is set up, the instance
  `role`, and what the settings page shows: when they joined, their contact
  preference, a scheduled deletion and whether GitHub is connected.
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params),
    do: render(conn, "show.json", user: conn.assigns.scope.actor, conn: conn)

  @doc """
  Changes the caller's names and contact preference, the settings page's basic
  information, with the same rules, and answers the account as `show/2` does.
  Only the attributes sent change. A refused body answers one 422 with every
  error in it, the document's own and the fields' together. The change is
  audited with the caller as its actor.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    user = conn.assigns.scope.actor

    with {:ok, body} <-
           Request.document(conn, "users", id: user.id, attributes: @updatable),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(
                 Accounts.change_user_info(user, body.attributes),
                 %{},
                 under: body.attributes_under
               )
           ),
         {:ok, user} <- Accounts.update_user_info(user, body.attributes, user) do
      render(conn, "show.json", user: user, conn: conn)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: [:data, :attributes])}

      error ->
        error
    end
  end

  @doc """
  A page of the caller's memberships, each with its role and the abilities the
  project's policy gives it, in the projects `GET /api/projects` lists, by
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
  Revokes one of the caller's own personal access tokens, the one making the
  request included, and answers 204. The token is looked up only among the
  caller's own, so another person's token, or one already revoked, is 404
  like an id no token has.
  """
  @spec delete_token(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete_token(conn, _params) do
    with {:ok, id} <- Request.id(Request.param(conn, "id")),
         :ok <- Accounts.delete_api_token(conn.assigns.scope.actor, id) do
      send_resp(conn, :no_content, "")
    end
  end
end
