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

  `POST /api/users` without a token, from Lightning's own pages and with no
  signed-in session, is a visitor signing up. It takes `email`, `password`,
  `first_name`, `last_name` and `terms_accepted`, which must be `true`, and
  refuses any other key, `role` and `confirmed` included, with an
  `unknown_key` entry. While the instance needs setup
  (`Lightning.Accounts.needs_setup?/0`) the account is the first superuser;
  otherwise, where sign-up is allowed, it is an ordinary user and Lightning
  emails it a confirmation link. Either way the answer signs the person in,
  setting the session cookie, and is 201 with the user. An instance that
  offers neither answers 501 `not_implemented` before it reads the body.

  `GET /api/users` is paginated, at most 100 a page, and filters by `?email=`
  without regard to case. An `email` that isn't a string answers 400
  `invalid_parameter`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.Plugs.AuthorizeAction
  alias LightningWeb.UserAuth

  action_fallback FallbackController

  @create_fields ~w(email password first_name last_name role confirmed)a
  @update_fields ~w(first_name last_name role password confirmed)a
  @create_keys Enum.map(@create_fields, &Atom.to_string/1)
  @update_keys Enum.map(@update_fields, &Atom.to_string/1)
  @sign_up_fields ~w(email password first_name last_name terms_accepted)a
  @sign_up_keys Enum.map(@sign_up_fields, &Atom.to_string/1)

  plug AuthorizeAction,
       {:users, :read_users}
       when action in [:index, :show]

  plug AuthorizeAction,
       {:users, :write_users}
       when action in [:update]

  plug :authorize_create when action in [:create]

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

  def create(%Plug.Conn{assigns: %{visitor: true}} = conn, _params) do
    body = conn.body_params
    attrs = Map.take(body, @sign_up_keys)

    with {:ok, kind} <- open_for_sign_up(),
         :ok <- Request.check_object(body),
         :ok <- check_sign_up(body, attrs),
         {:ok, user} <- sign_up(kind, Map.delete(attrs, "terms_accepted")) do
      conn
      |> fetch_session()
      |> UserAuth.log_in_user(user)
      |> put_resp_header("cache-control", "no-store")
      |> put_status(:created)
      |> render("show.json", user: user, conn: conn)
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

  # A visitor signing up has no grant to check.
  defp authorize_create(%Plug.Conn{assigns: %{visitor: true}} = conn, _opts),
    do: conn

  defp authorize_create(conn, _opts),
    do: AuthorizeAction.call(conn, {:users, :write_users})

  defp open_for_sign_up do
    case Accounts.sign_up_kind() do
      :closed -> {:error, Problem.new(:not_implemented)}
      kind -> {:ok, kind}
    end
  end

  # Both kinds check the body as Lightning's sign-up form does, terms included.
  defp check_sign_up(body, attrs) do
    changeset =
      attrs
      |> Accounts.change_user_registration()
      |> Ecto.Changeset.validate_required([:terms_accepted])

    Errors.refuse(
      Request.unknown_keys(body, [], @sign_up_fields) ++
        Errors.from_changeset(changeset)
    )
  end

  defp sign_up(:first_superuser, attrs), do: Accounts.register_superuser(attrs)
  defp sign_up(:user, attrs), do: Accounts.register_user(attrs)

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
