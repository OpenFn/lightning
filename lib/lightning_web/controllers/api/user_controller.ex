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

  `POST /api/users` without a token, from Lightning's own pages, is signing
  up. It takes `email`, `password`, `first_name`, `last_name` and
  `terms_accepted`, refusing any other key as above. On an instance with no
  superuser yet whose first setup is allowed (`needs_setup` on
  `GET /api/instance`), the account made is the superuser and
  `terms_accepted` isn't needed. Otherwise the instance must allow sign-up
  (`:allow_signup`), `terms_accepted` must be `true`, the account gets role
  `user` and is emailed a confirmation link. Either way the answer, 201 with
  the user, also signs the person in. Where neither is open, the request is
  refused as any request without credentials is: 401 `unauthenticated`.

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
  alias LightningWeb.UserAuth

  action_fallback FallbackController

  @create_fields ~w(email password first_name last_name role confirmed)a
  @update_fields ~w(first_name last_name role password confirmed)a
  @sign_up_fields ~w(email password first_name last_name terms_accepted)a
  @create_keys Enum.map(@create_fields, &Atom.to_string/1)
  @sign_up_keys Enum.map(@sign_up_fields, &Atom.to_string/1)
  @update_keys Enum.map(@update_fields, &Atom.to_string/1)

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
    body = conn.body_params

    case sign_up_kind() do
      nil ->
        Auth.refuse(conn, :bearer)

      kind ->
        attrs = Map.take(body, @sign_up_keys)

        with :ok <- Request.check_object(body),
             :ok <-
               refuse_unknown_keys(body, @sign_up_fields, fn ->
                 sign_up_changeset(kind, attrs)
               end),
             {:ok, user} <- sign_up(kind, attrs) do
          conn
          |> fetch_session()
          |> UserAuth.log_in_user(user)
          |> put_resp_header("cache-control", "no-store")
          |> put_status(:created)
          |> render("show.json", user: user, conn: conn)
        end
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

  # A service account (or person) creating a user needs the users grant.
  # Nobody at all is signing up, which the action decides.
  defp authorize_create(%{assigns: %{current_resource: nil}} = conn, _opts),
    do: conn

  defp authorize_create(conn, _opts),
    do: AuthorizeAction.call(conn, {:users, :write_users})

  # First setup while the instance has no superuser, then sign-up where the
  # instance allows it.
  defp sign_up_kind do
    cond do
      Lightning.Config.check_flag?(:allow_first_setup) and
          not Accounts.has_one_superuser?() ->
        :first_superuser

      Lightning.Config.check_flag?(:allow_signup) ->
        :user

      true ->
        nil
    end
  end

  defp sign_up_changeset(:first_superuser, attrs),
    do: User.superuser_registration_changeset(attrs)

  defp sign_up_changeset(:user, attrs),
    do:
      attrs
      |> User.user_registration_changeset()
      |> Ecto.Changeset.validate_required([:terms_accepted],
        message: "Please accept the terms and conditions to register."
      )

  defp sign_up(:first_superuser, attrs),
    do: attrs |> Map.delete("terms_accepted") |> Accounts.register_superuser()

  # `register_user/1` doesn't require `terms_accepted`, so the stricter
  # changeset runs first.
  defp sign_up(:user, attrs) do
    with {:ok, _data} <-
           :user
           |> sign_up_changeset(attrs)
           |> Ecto.Changeset.apply_action(:insert) do
      Accounts.register_user(attrs)
    end
  end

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
