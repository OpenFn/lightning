defmodule LightningWeb.API.AccountController do
  @moduledoc """
  A person changing and deleting their own account, on `/api/v3`.

  `PATCH /api/v3/users/:id` and `DELETE /api/v3/users/:id` act only on the
  caller's own id. Any other id, or one that isn't a UUID, is 403 `forbidden`
  before anything is looked up, and so is the service account.

  `PATCH` takes, in a `users` resource document:

    * `first_name`, `last_name`, `contact_preference` and
      `experimental_features`, with a personal access token or a session
      token. None of these signs anyone out.
    * `email`, with a session token that has stepped up. Nothing changes until
      the person follows the link sent to the new address; meanwhile it is
      `pending_email`. The old address is told.
    * `password` with `current_password`, with a session token that has
      stepped up. It ends every other session and revokes every personal
      access token and password reset link, keeping the session that sent it.

  `email` or `password` on a personal access token is 403 `forbidden`, and on
  a session that hasn't stepped up 403 `step_up_required`, before the rest of
  the body is checked. Every problem with the body is one 422 `invalid`.

  `DELETE`, with a session token that has stepped up, schedules the account
  for deletion: it is disabled, every session and token is revoked and the
  session cookie cleared at once, and it is purged with its credentials after
  the retention period. A superuser is 422 `invalid` with a `not_allowed`
  entry at `path` `id`.

  `PUT /api/v3/confirmations/:token`, with a session token, confirms what an
  emailed link sent to the caller is for: a new email address, or the account
  itself. 404 for a used, expired or someone else's token.

  `POST /api/v3/email_corrections` is for the confirmation screen: a session
  whose email isn't confirmed yet sends the confirmation link to a corrected
  address instead. It is rate limited per account, three in 15 minutes, then
  429 `too_many_requests`. It takes the session token itself, even one shut
  out until it confirms, which the other routes refuse.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.StepUp
  alias LightningWeb.Auth
  alias LightningWeb.SessionToken

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.MeJSON

  plug LightningWeb.Plugs.AuthorizeAction,
       {:users, :manage_own_account}
       when action in [:update, :delete, :confirm]

  @attributes [
    :first_name,
    :last_name,
    :contact_preference,
    :experimental_features,
    :email,
    :password,
    :current_password
  ]

  def update(conn, %{"id" => id}) do
    user = conn.assigns.scope.actor

    with :ok <- own_id(user, id),
         {:ok, body} <-
           Request.document(conn, "users", attributes: @attributes, id: id),
         :ok <- check_token_for(conn, body.attributes),
         {:ok, changes} <- validate(user, body),
         {:ok, conn} <- apply_changes(conn, user, changes) do
      render(conn, "show.json", user: Accounts.get_user!(user.id), conn: conn)
    end
  end

  def delete(conn, %{"id" => id}) do
    user = conn.assigns.scope.actor

    with :ok <- own_id(user, id),
         :ok <- StepUp.require_step_up(conn),
         :ok <- not_superuser(user),
         {:ok, _user} <- Accounts.schedule_user_deletion(user, user.email) do
      conn
      |> configure_session(drop: true)
      |> send_resp(204, "")
    end
  end

  def confirm(conn, %{"token" => token}) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn) do
      cond do
        match?({:ok, _}, Accounts.update_user_email(user, token)) ->
          render(conn, "confirmation.json", confirmed: "email")

        match?({:ok, _}, Accounts.confirm_own_account(user, token)) ->
          render(conn, "confirmation.json", confirmed: "account")

        true ->
          {:error, :not_found}
      end
    end
  end

  def correct_email(conn, _params) do
    with {:ok, user, conn} <- unconfirmed_session(conn),
         {:ok, body} <-
           Request.document(conn, "email-corrections", attributes: [:email]),
         {:ok, email} <- validate_correction(user, body) do
      case Accounts.request_email_correction(user, email) do
        {:ok, _email} -> send_resp(conn, 202, "")
        {:error, :rate_limited} -> {:error, Problem.new(:too_many_requests)}
        {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
      end
    end
  end

  defp unconfirmed_session(conn) do
    case SessionToken.read(conn) do
      {%{state: state, user: %User{confirmed_at: nil} = user}, conn}
      when state in [:signed_in, :confirmation_required] ->
        with :ok <- SessionToken.check_csrf(conn), do: {:ok, user, conn}

      {%{state: state}, _conn}
      when state in [:signed_in, :confirmation_required] ->
        {:error, :forbidden}

      {_none, _conn} ->
        {:error, Auth.session_problem(:unauthenticated)}
    end
  end

  defp validate_correction(user, body) do
    changeset =
      user
      |> Accounts.change_user_email(Map.take(body.attributes, ["email"]))
      |> Ecto.Changeset.validate_required([:email])

    entries =
      body.entries ++
        Errors.from_changeset(changeset, %{}, under: body.attributes_under)

    with :ok <- Errors.refuse(entries),
         do: {:ok, Ecto.Changeset.get_change(changeset, :email)}
  end

  defp own_id(%User{id: id}, id), do: :ok
  defp own_id(_user, _id), do: {:error, :forbidden}

  defp not_superuser(%User{role: :superuser}) do
    Errors.refuse([
      Errors.entry(
        {:path, "id"},
        {"a superuser can't delete their own account", code: :not_allowed}
      )
    ])
  end

  defp not_superuser(_user), do: :ok

  defp check_token_for(conn, attributes) do
    if Map.has_key?(attributes, "email") or Map.has_key?(attributes, "password"),
      do: StepUp.require_step_up(conn),
      else: :ok
  end

  # Every change is checked before any is written, so a body with one problem
  # changes nothing.
  defp validate(user, body) do
    attrs = body.attributes
    under = body.attributes_under

    info_attrs =
      Map.take(attrs, ["first_name", "last_name", "contact_preference"])

    info = Accounts.change_user_info(user, info_attrs)

    email =
      if Map.has_key?(attrs, "email"),
        do: Accounts.change_user_email(user, Map.take(attrs, ["email"]))

    password =
      if Map.has_key?(attrs, "password") or
           Map.has_key?(attrs, "current_password"),
         do: password_changeset(user, attrs)

    entries =
      body.entries ++
        Enum.flat_map(
          Enum.reject([info, email, password], &is_nil/1),
          &Errors.from_changeset(&1, %{}, under: under)
        ) ++ experimental_entries(attrs, under)

    with :ok <- Errors.refuse(entries) do
      {:ok,
       %{
         info: info_attrs,
         email: email && Ecto.Changeset.get_change(email, :email),
         password: password && attrs,
         experimental_features: Map.fetch(attrs, "experimental_features")
       }}
    end
  end

  defp password_changeset(user, attrs) do
    changeset =
      user
      |> Accounts.change_user_password(Map.take(attrs, ["password"]))
      |> Ecto.Changeset.validate_required([:password])

    case attrs["current_password"] do
      current when is_binary(current) ->
        if User.valid_password?(user, current),
          do: changeset,
          else:
            Ecto.Changeset.add_error(
              changeset,
              :current_password,
              "is not valid",
              code: :mismatch
            )

      _missing ->
        Ecto.Changeset.add_error(
          changeset,
          :current_password,
          "can't be blank",
          code: :required
        )
    end
  end

  defp experimental_entries(%{"experimental_features" => value}, _under)
       when is_boolean(value),
       do: []

  defp experimental_entries(%{"experimental_features" => _value}, under),
    do: [
      Errors.entry(
        under ++ [:experimental_features],
        {"is invalid", code: :type}
      )
    ]

  defp experimental_entries(_attrs, _under), do: []

  defp apply_changes(conn, user, changes) do
    with {:ok, user} <- update_info(user, changes.info),
         {:ok, user} <- update_experimental(user, changes.experimental_features),
         {:ok, conn} <- update_password(conn, user, changes.password),
         :ok <- request_email(user, changes.email) do
      {:ok, conn}
    end
  end

  defp update_info(user, attrs) when attrs == %{}, do: {:ok, user}
  defp update_info(user, attrs), do: Accounts.update_user_info(user, attrs)

  defp update_experimental(user, {:ok, value}),
    do:
      Accounts.update_user_preferences(user, %{"experimental_features" => value})

  defp update_experimental(user, :error), do: {:ok, user}

  defp update_password(conn, _user, nil), do: {:ok, conn}

  # Changing the password revokes every token the person has. The session
  # that changed it is kept, with a new session token.
  defp update_password(conn, user, attrs) do
    with {:ok, user} <-
           Accounts.update_user_password(user, attrs["current_password"], %{
             "password" => attrs["password"]
           }) do
      {:ok,
       put_session(conn, :user_token, Accounts.generate_user_session_token(user))}
    end
  end

  defp request_email(_user, nil), do: :ok

  defp request_email(user, email) do
    case Accounts.request_email_update(user, email) do
      {:ok, _email} -> :ok
      {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
    end
  end
end
