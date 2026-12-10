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
  alias LightningWeb.API.StepUp
  alias LightningWeb.UserAuth
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  @create_fields ~w(email password first_name last_name role confirmed)a
  @update_fields ~w(first_name last_name role password confirmed)a
  @create_keys Enum.map(@create_fields, &Atom.to_string/1)
  @update_keys Enum.map(@update_fields, &Atom.to_string/1)

  plug AuthorizeAction,
       {:users, :read_users}
       when action in [:index, :show]

  plug AuthorizeAction,
       {:users, :write_users}
       when action in [:create]

  # A person may update or delete only their own account; anyone else keeps
  # the service account's rule.
  plug :authorize_own_or_operator when action in [:update, :delete]

  @own_keys ~w(first_name last_name contact_preference experimental_features email password current_password)a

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

  def update(%{assigns: %{scope: %{actor: %User{} = me}}} = conn, _params),
    do: update_own(conn, me)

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

  def delete(%{assigns: %{scope: %{actor: %User{} = me}}} = conn, _params) do
    with :ok <- StepUp.require(conn),
         :ok <- deletable(me),
         {:ok, _user} <- Accounts.schedule_user_deletion(me, me.email) do
      conn |> UserAuth.end_session() |> send_resp(204, "")
    end
  end

  def delete(conn, _params) do
    with {:ok, user} <- fetch_user(Request.param(conn, "id")),
         :ok <- deletable(user),
         {:ok, _user} <-
           Accounts.schedule_user_deletion(user, user.email) do
      send_resp(conn, 204, "")
    end
  end

  defp deletable(%User{role: :superuser}),
    do:
      Errors.refuse([
        Errors.entry(
          {:path, "id"},
          {"a superuser can't be deleted", code: :not_allowed}
        )
      ])

  defp deletable(%User{scheduled_deletion: %DateTime{}}),
    do: {:error, :scheduled_for_deletion}

  defp deletable(_user), do: :ok

  # The person's own account. `email` and `password` need a session token
  # stepped up, checked before the body.
  defp update_own(conn, me) do
    body = conn.body_params

    with :ok <- Request.check_object(body),
         :ok <- check_sensitive(conn, body),
         :ok <- validate_own(me, body),
         {:ok, me} <- apply_info(me, body),
         {:ok, me} <- apply_password(conn, me, body),
         :ok <- apply_email(me, body) do
      render(conn, "show.json", user: me, conn: conn)
    end
  end

  defp check_sensitive(conn, body) do
    if Enum.any?(~w(email password current_password), &is_map_key(body, &1)),
      do: StepUp.require(conn),
      else: :ok
  end

  defp validate_own(me, body) do
    unknown = Request.unknown_keys(body, [], @own_keys)

    info =
      User.info_changeset(
        me,
        Map.take(body, ~w(first_name last_name contact_preference))
      )

    experimental =
      case Map.fetch(body, "experimental_features") do
        {:ok, value} when is_boolean(value) ->
          []

        {:ok, _other} ->
          [Errors.entry(["experimental_features"], {"is invalid", code: :type})]

        :error ->
          []
      end

    password =
      case Map.fetch(body, "password") do
        {:ok, _} ->
          changeset =
            User.password_changeset(me, Map.take(body, ["password"]),
              hash_password: false
            )

          current =
            cond do
              is_nil(me.hashed_password) ->
                []

              not is_binary(body["current_password"]) ->
                [
                  Errors.entry(
                    ["current_password"],
                    {"can't be blank", code: :required}
                  )
                ]

              not User.valid_password?(me, body["current_password"]) ->
                [
                  Errors.entry(
                    ["current_password"],
                    {"does not match password", code: :mismatch}
                  )
                ]

              true ->
                []
            end

          Errors.from_changeset(changeset) ++ current

        :error ->
          if is_map_key(body, "current_password"),
            do: [Errors.entry(["password"], {"can't be blank", code: :required})],
            else: []
      end

    email =
      case Map.fetch(body, "email") do
        {:ok, _} ->
          Errors.from_changeset(
            User.email_changeset(me, Map.take(body, ["email"]))
          )

        :error ->
          []
      end

    Errors.refuse(
      unknown ++ Errors.from_changeset(info) ++ experimental ++ password ++ email
    )
  end

  defp apply_info(me, body) do
    attrs =
      Map.take(
        body,
        ~w(first_name last_name contact_preference experimental_features)
      )

    if attrs == %{}, do: {:ok, me}, else: Accounts.update_own_info(me, attrs)
  end

  defp apply_password(conn, me, %{"password" => _} = body),
    do:
      Accounts.change_own_password(
        me,
        Map.take(body, ["password"]),
        body["current_password"],
        conn.assigns[:session_token]
      )

  defp apply_password(_conn, me, _body), do: {:ok, me}

  defp apply_email(me, %{"email" => email}) do
    case Accounts.request_email_update(me, email) do
      {:ok, _email} -> :ok
      {:error, _reason} -> {:error, :service_unavailable}
    end
  end

  defp apply_email(_me, _body), do: :ok

  defp authorize_own_or_operator(conn, _opts) do
    case conn.assigns.current_resource do
      %User{id: my_id} = me ->
        if conn.path_params["id"] == my_id do
          assign(conn, :scope, Lightning.Scope.new(me))
        else
          conn |> FallbackController.call({:error, :forbidden}) |> halt()
        end

      _other ->
        AuthorizeAction.call(conn, {:users, :write_users})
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
