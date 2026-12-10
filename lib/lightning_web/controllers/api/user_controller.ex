defmodule LightningWeb.API.UserController do
  @moduledoc """
  The users resource, for service accounts only.

  `POST /api/users` takes a flat object of `email`, `password`, `first_name`,
  `last_name`, `role` (`user` or `superuser`) and `confirmed`, and refuses any
  other key with a 422 `unknown_key` entry at that key, alongside every other
  error in the body. It answers 201 with the new user. An email already taken
  in any case is a `taken` entry at `#/email`, which names nothing about the
  user who holds it.

  `PATCH /api/users/:id` takes any of `first_name`, `last_name`, `role`,
  `password` and `confirmed`, with the same rules as a create, and refuses any
  other key the same way, `email` included, since the email can't be changed.
  It answers 200 with the user rendered as a 201 renders one. `confirmed` only
  ever confirms.

  Either answers 400 `malformed` to a body that isn't a JSON object.

  Without a token, from Lightning's own pages, `POST /api/users` is how a
  visitor makes their own account, and signs them in with the session token
  (`LightningWeb.SessionToken`). On an instance that needs setting up (no
  superuser yet, and first setup allowed) the account is the first superuser.
  Otherwise, where the instance allows sign-up, it is a `user`, the body must
  carry `terms_accepted: true`, and Lightning emails a confirmation link. The
  body takes `email`, `password`, `first_name`, `last_name` and
  `terms_accepted`. Where neither is open, or from anywhere but Lightning's own
  pages, the visitor is refused as any request without a token is, 401
  `unauthenticated`.

  `GET /api/users` is paginated, at most 100 a page, and filters by `?email=`
  without regard to case. An `email` that isn't a string answers 400
  `invalid_parameter`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.Auth
  alias LightningWeb.Plugs.AuthorizeAction
  alias LightningWeb.SessionToken
  alias LightningWeb.UserAuth

  action_fallback FallbackController

  @create_fields ~w(email password first_name last_name role confirmed)a
  @update_fields ~w(first_name last_name role password confirmed)a
  @create_keys Enum.map(@create_fields, &Atom.to_string/1)
  @update_keys Enum.map(@update_fields, &Atom.to_string/1)
  @visitor_fields ~w(email password first_name last_name terms_accepted)a
  @visitor_keys Enum.map(@visitor_fields, &Atom.to_string/1)

  plug AuthorizeAction,
       {:users, :read_users}
       when action in [:index, :show]

  plug AuthorizeAction,
       {:users, :write_users}
       when action == :update

  plug :authorize_create when action == :create

  def index(conn, params) do
    with {:ok, page} <-
           params |> Accounts.paginate_users() |> Errors.refuse_parameters() do
      render(conn, "index.json",
        page: page,
        filters: applied_filters(params),
        conn: conn
      )
    end
  end

  def show(conn, _params) do
    with {:ok, user} <- fetch_user(Request.param(conn, "id")) do
      render(conn, "show.json", user: user, conn: conn)
    end
  end

  def update(conn, _params) do
    body = conn.body_params
    attrs = Map.take(body, @update_keys)

    with {:ok, user} <- fetch_user(Request.param(conn, "id")),
         :ok <- Request.check_object(body),
         :ok <-
           refuse_unknown_keys(body, @update_fields, fn ->
             User.details_changeset(user, attrs)
           end),
         {:ok, user} <-
           Accounts.update_user(user, attrs, conn.assigns.current_resource) do
      render(conn, "show.json", user: user, conn: conn)
    end
  end

  def create(%{assigns: %{current_resource: nil}} = conn, _params) do
    case visitor_signup(conn) do
      nil -> Auth.refuse(conn, :bearer)
      kind -> create_own_account(conn, kind)
    end
  end

  def create(conn, _params) do
    body = conn.body_params
    attrs = Map.take(body, @create_keys)

    with :ok <- Request.check_object(body),
         :ok <-
           refuse_unknown_keys(body, @create_fields, fn ->
             Accounts.change_user(%User{}, attrs)
           end),
         {:ok, user} <-
           Accounts.create_user(attrs, conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> render("show.json", user: user, conn: conn)
    end
  end

  # A visitor has no token, so there is no grant to check; what they may do is
  # decided by the instance in `create/2`.
  defp authorize_create(%{assigns: %{current_resource: nil}} = conn, _opts),
    do: conn

  defp authorize_create(conn, _opts),
    do: AuthorizeAction.call(conn, {:users, :write_users})

  # What a visitor may make here: the first superuser on an instance that
  # needs setting up, otherwise their own account where sign-up is open.
  defp visitor_signup(conn) do
    cond do
      not SessionToken.from_own_page?(conn) -> nil
      Accounts.needs_setup?() -> :first_superuser
      Lightning.Config.check_flag?(:allow_signup) -> :signup
      true -> nil
    end
  end

  defp create_own_account(conn, kind) do
    body = conn.body_params
    attrs = Map.take(body, @visitor_keys)

    with :ok <- Request.check_object(body),
         :ok <- refuse_visitor_body(body, kind, attrs),
         {:ok, user} <- register(kind, attrs) do
      conn
      |> fetch_session()
      |> UserAuth.log_in_user(user)
      |> put_resp_header("cache-control", "no-store")
      |> put_status(:created)
      |> render("show.json", user: user, conn: conn)
    end
  end

  # Every problem with the body together: unknown keys, sign-up's terms, and
  # the registration changeset's own errors.
  defp refuse_visitor_body(body, kind, attrs) do
    changeset =
      case kind do
        :first_superuser ->
          User.superuser_registration_changeset(attrs, hash_password: false)

        :signup ->
          attrs
          |> User.user_registration_changeset(hash_password: false)
          |> Ecto.Changeset.validate_required(:terms_accepted)
      end

    Errors.refuse(
      Request.unknown_keys(body, [], @visitor_fields) ++
        Errors.from_changeset(changeset)
    )
  end

  defp register(:first_superuser, attrs),
    do: Accounts.register_superuser(Map.delete(attrs, "terms_accepted"))

  defp register(:signup, attrs), do: Accounts.register_user(attrs)

  # An unknown key refuses the body together with every error its changeset
  # holds.
  defp refuse_unknown_keys(body, accepted, build_changeset) do
    case Request.unknown_keys(body, [], accepted) do
      [] ->
        :ok

      unknown ->
        Errors.refuse(unknown ++ Errors.from_changeset(build_changeset.()))
    end
  end

  # Reached only once `paginate_users` has accepted the email as a string.
  defp applied_filters(%{"email" => email}), do: %{email: email}
  defp applied_filters(_params), do: %{}

  defp fetch_user(id) do
    with {:ok, id} <- Request.id(id),
         %User{} = user <- Accounts.get_user(id) do
      {:ok, user}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end
end
