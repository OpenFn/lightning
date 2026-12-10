defmodule LightningWeb.API.AccountController do
  @moduledoc """
  A person managing their own account: their names, email, password and
  experimental features, MFA and backup codes, personal access tokens, GitHub
  connection, and deleting the account. Only `/api/v3` routes here.

  A caller with no account of its own, the service account or a repo
  connection, gets 403 `forbidden`. Routes that change how a person proves who
  they are take only a session token (`LightningWeb.SessionToken`), so a
  personal access token gets 403 `forbidden` on them; some also need the
  session stepped up (`LightningWeb.StepUp`), and answer 403
  `step_up_required` without it. Both are checked before the body.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts
  alias Lightning.Accounts.User
  alias Lightning.Accounts.UserTOTP
  alias Lightning.VersionControl
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.Auth
  alias LightningWeb.Plugs.AuthorizeAction
  alias LightningWeb.SessionToken
  alias LightningWeb.StepUp

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.AccountJSON

  plug AuthorizeAction,
       {:users, :manage_own_account}
       when action != :correct_email

  @profile_fields [:first_name, :last_name, :contact_preference]
  @update_attributes @profile_fields ++
                       [
                         :experimental_features,
                         :email,
                         :password,
                         :current_password
                       ]

  @doc """
  `PATCH /api/v3/me`: changes the caller's own account. Takes a `users`
  resource document whose attributes are any of `first_name`, `last_name`,
  `contact_preference` and `experimental_features`, with either token, and
  `email` or `password` with a session token only.

  - `email` needs the session stepped up. It isn't changed until the person
    follows the link sent to the new address; until then it is
    `pending_email`.
  - `password` needs `current_password` alongside it. It ends every other
    session and revokes the person's personal access tokens, keeping the
    session that sent it.
  """
  def update(conn, _params) do
    user = conn.assigns.scope.actor

    with {:ok, body} <-
           Request.document(conn, "users", attributes: @update_attributes),
         attrs = body.attributes,
         :ok <- check_token_for(conn, attrs),
         :ok <- Errors.refuse(body.entries ++ entries_for(user, attrs, body)),
         {:ok, user} <- apply_profile(user, attrs),
         {:ok, user} <- apply_experimental(user, attrs),
         {:ok, conn, user} <- apply_password(conn, user, attrs),
         :ok <- apply_email(user, attrs) do
      render(conn, :me, user: user, conn: conn)
    end
  end

  # Sending `email` or `password` needs a session token, and `email` a
  # stepped-up one, before the body is checked.
  defp check_token_for(conn, attrs) do
    cond do
      Map.has_key?(attrs, "email") -> StepUp.require_step_up(conn)
      Map.has_key?(attrs, "password") -> StepUp.require_session(conn)
      true -> :ok
    end
  end

  defp entries_for(user, attrs, body) do
    under = [under: body.attributes_under]

    profile =
      user
      |> Accounts.change_user_info(Map.take(attrs, strings(@profile_fields)))
      |> Errors.from_changeset(%{}, under)

    email =
      if Map.has_key?(attrs, "email"),
        do:
          user
          |> User.email_changeset(%{email: attrs["email"]})
          |> Errors.from_changeset(%{}, under),
        else: []

    password =
      if Map.has_key?(attrs, "password"),
        do:
          user
          |> User.password_changeset(
            %{password: attrs["password"]},
            hash_password: false
          )
          |> User.validate_current_password(attrs["current_password"])
          |> Errors.from_changeset(%{}, under),
        else: []

    profile ++ email ++ password ++ experimental_entries(attrs, body)
  end

  defp experimental_entries(%{"experimental_features" => value}, _body)
       when is_boolean(value),
       do: []

  defp experimental_entries(%{"experimental_features" => _value}, body),
    do: [
      Errors.entry(
        body.attributes_under ++ [:experimental_features],
        {"must be true or false", code: :type}
      )
    ]

  defp experimental_entries(_attrs, _body), do: []

  defp apply_profile(user, attrs) do
    case Map.take(attrs, strings(@profile_fields)) do
      empty when map_size(empty) == 0 -> {:ok, user}
      changes -> Accounts.update_user_info(user, changes)
    end
  end

  defp apply_experimental(user, %{"experimental_features" => value}),
    do:
      Accounts.update_user_preferences(user, %{"experimental_features" => value})

  defp apply_experimental(user, _attrs), do: {:ok, user}

  defp apply_password(conn, user, %{"password" => password} = attrs) do
    case Accounts.update_user_password(user, attrs["current_password"], %{
           password: password
         }) do
      {:ok, user} -> {:ok, keep_session(conn, user), user}
      {:error, _changeset} = error -> error
    end
  end

  defp apply_password(conn, user, _attrs), do: {:ok, conn, user}

  # Changing the password revokes every token the person has, this session's
  # included, so the session that sent it gets a new one.
  defp keep_session(conn, user) do
    conn
    |> put_session(:user_token, Accounts.generate_user_session_token(user))
    |> delete_session(:sudo_token)
  end

  defp apply_email(user, %{"email" => email}) do
    case Accounts.request_email_update(user, email) do
      {:ok, _email} -> :ok
      {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
    end
  end

  defp apply_email(_user, _attrs), do: :ok

  @doc """
  `DELETE /api/v3/me`: schedules the caller's own account for deletion, with a
  stepped-up session token. The account is disabled, every session and token
  revoked at once, and it is purged later with its credentials. A superuser is
  refused with 403 `forbidden`.
  """
  def delete(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_step_up(conn),
         :ok <- refuse_superuser(user),
         {:ok, _user} <- Accounts.schedule_user_deletion(user, user.email) do
      conn
      |> configure_session(drop: true)
      |> send_resp(204, "")
    end
  end

  defp refuse_superuser(%User{role: :superuser}), do: {:error, :forbidden}
  defp refuse_superuser(_user), do: :ok

  @doc """
  `POST /api/v3/me/tokens`: creates a personal access token, with a stepped-up
  session token. Answers 201 with the whole token, which is never shown again.
  """
  def create_token(conn, _params) do
    with :ok <- StepUp.require_step_up(conn),
         {:ok, token} <-
           Accounts.create_personal_access_token(conn.assigns.scope.actor) do
      conn
      |> put_status(:created)
      |> render(:token, token: token)
    end
  end

  @doc """
  `DELETE /api/v3/me/tokens/:id`: revokes one of the caller's own personal
  access tokens at once, with either token. A token that isn't theirs is 404.
  """
  def delete_token(conn, _params) do
    with {:ok, id} <- Request.id(Request.param(conn, "id")),
         %{} = token <- Accounts.get_own_api_token(conn.assigns.scope.actor, id),
         {:ok, _token} <- Accounts.delete_token(token) do
      send_resp(conn, 204, "")
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  `GET /api/v3/me/mfa`: whether MFA is on, and the backup codes when the
  session is stepped up (`null` otherwise). Session token only.
  """
  def show_mfa(conn, _params) do
    with :ok <- StepUp.require_session(conn) do
      render_mfa(conn, conn.assigns.scope.actor)
    end
  end

  @doc """
  `POST /api/v3/me/mfa`: starts setting up MFA. Answers 201 with a new
  `secret`, Base32, and its `otpauth_uri` to show as a QR code. Nothing is
  saved. Session token only.
  """
  def start_mfa(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn) do
      secret = NimbleTOTP.secret()

      conn
      |> put_status(:created)
      |> render(:mfa_setup,
        secret: Base.encode32(secret, padding: false),
        otpauth_uri:
          NimbleTOTP.otpauth_uri("OpenFn:#{user.email}", secret,
            issuer: "OpenFn"
          )
      )
    end
  end

  @doc """
  `PUT /api/v3/me/mfa`: turns MFA on with the `secret` from starting set-up and
  a `code` from the authenticator. The first time it issues ten backup codes
  and steps the session up, so the app can show them. A code that doesn't
  match is 422 with a `mismatch` entry at the code.
  """
  def enable_mfa(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn),
         {:ok, body} <-
           Request.document(conn, "mfa-settings", attributes: [:secret, :code]),
         {:ok, secret, entries} <- read_secret(body),
         :ok <- Errors.refuse(body.entries ++ entries),
         totp = Accounts.get_user_totp(user) || %UserTOTP{user_id: user.id},
         {:ok, _totp} <-
           Accounts.upsert_user_totp(%{totp | secret: secret}, %{
             code: body.attributes["code"]
           })
           |> under(body) do
      conn = if user.mfa_enabled, do: conn, else: StepUp.put_step_up(conn, user)
      render_mfa(conn, Accounts.get_user!(user.id), true)
    end
  end

  defp read_secret(body) do
    pointer = body.attributes_under ++ [:secret]

    with secret when is_binary(secret) <- body.attributes["secret"],
         {:ok, decoded} <- Base.decode32(secret, padding: false) do
      {:ok, decoded, []}
    else
      nil ->
        {:ok, nil, [Errors.entry(pointer, {"can't be blank", code: :required})]}

      _invalid ->
        {:ok, nil,
         [Errors.entry(pointer, {"is not a Base32 secret", code: :format})]}
    end
  end

  defp under({:error, %Ecto.Changeset{} = changeset}, body),
    do: {:error, Errors.problem(changeset, %{}, under: body.attributes_under)}

  defp under(result, _body), do: result

  @doc """
  `DELETE /api/v3/me/mfa`: turns MFA off, with a stepped-up session token. 404
  when MFA is already off.
  """
  def disable_mfa(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_step_up(conn),
         %UserTOTP{} = totp <- Accounts.get_user_totp(user),
         {:ok, _totp} <- Accounts.delete_user_totp(totp) do
      send_resp(conn, 204, "")
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  @doc """
  `POST /api/v3/me/mfa/backup_codes`: replaces every backup code, with a
  stepped-up session token. The old ones stop working at once. 404 when MFA is
  off.
  """
  def regenerate_backup_codes(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_step_up(conn),
         true <- user.mfa_enabled || {:error, :not_found},
         {:ok, _user} <- Accounts.regenerate_user_backup_codes(user) do
      conn
      |> put_status(:created)
      |> render_mfa(user, true)
    end
  end

  defp render_mfa(conn, user, show_codes? \\ nil) do
    codes =
      if user.mfa_enabled and (show_codes? || StepUp.stepped_up?(conn)),
        do: Accounts.list_user_backup_codes(user)

    render(conn, :mfa, user: user, backup_codes: codes)
  end

  @doc """
  `GET /api/v3/me/github_connection`: whether the caller's GitHub account is
  connected, and `connect_url`, where to send the browser to connect it.
  GitHub returns the browser to Lightning, which stores the connection. 501
  `not_implemented` on an instance without GitHub set up. Session token only.
  """
  def show_github(conn, _params) do
    with :ok <- StepUp.require_session(conn),
         :ok <- github_enabled() do
      render(conn, :github,
        user: conn.assigns.scope.actor,
        connect_url: github_connect_url()
      )
    end
  end

  @doc """
  `DELETE /api/v3/me/github_connection`: forgets the caller's GitHub token and
  asks GitHub to revoke it. 204 even when GitHub can't be reached, or nothing
  was connected. Session token only.
  """
  def delete_github(conn, _params) do
    user = conn.assigns.scope.actor

    with :ok <- StepUp.require_session(conn),
         {:ok, _user} <- disconnect_github(user) do
      send_resp(conn, 204, "")
    end
  end

  defp disconnect_github(%User{github_oauth_token: nil} = user), do: {:ok, user}

  defp disconnect_github(user),
    do: VersionControl.delete_github_oauth_grant(user)

  defp github_enabled do
    if VersionControl.github_enabled?(),
      do: :ok,
      else: {:error, Problem.new(:not_implemented)}
  end

  defp github_connect_url do
    client_id =
      :lightning
      |> Application.fetch_env!(:github_app)
      |> Keyword.fetch!(:client_id)

    query =
      Plug.Conn.Query.encode(%{
        client_id: client_id,
        redirect_uri: url(~p"/oauth/github/callback")
      })

    "https://github.com/login/oauth/authorize?" <> query
  end

  @doc """
  `PUT /api/v3/confirmations/:token`: confirms a new email address from the
  link sent to it, which then replaces the old one. Session token of the
  person the link was sent to. Answers 200 with `{"confirmed": "email"}`; a
  used, expired or someone else's token is 404 `not_found`.
  """
  def confirm(conn, %{"token" => token}) do
    with :ok <- StepUp.require_session(conn) do
      case Accounts.update_user_email(conn.assigns.scope.actor, token) do
        {:ok, _user} -> render(conn, :confirmation, confirmed: "email")
        :error -> {:error, :not_found}
      end
    end
  end

  @doc """
  `POST /api/v3/me/email_corrections`: from the confirmation screen, an
  account that hasn't confirmed its email corrects a mistyped address. Takes
  `{"email": ...}` and sends the confirmation link there, answering 202. It
  takes the session token of an account that hasn't confirmed its email, even
  one shut out until it does; anyone else is 403 `forbidden`, and no session is
  401. Limited to three a quarter hour per account: past that, 429
  `too_many_requests`.
  """
  def correct_email(conn, _params) do
    case SessionToken.read(conn) do
      {%{state: state, user: %User{confirmed_at: nil} = user}, conn}
      when state in [:signed_in, :confirmation_required] ->
        with :ok <- SessionToken.check_csrf(conn),
             :ok <- Request.check_object(conn.body_params),
             changeset =
               User.email_changeset(user, Map.take(conn.body_params, ["email"])),
             :ok <- Errors.refuse(Errors.from_changeset(changeset)) do
          case Accounts.request_email_correction(user, changeset.changes.email) do
            {:ok, _email} -> send_resp(conn, 202, "")
            {:error, :rate_limited} -> {:error, Problem.new(:too_many_requests)}
            {:error, _reason} -> {:error, Problem.new(:service_unavailable)}
          end
        end

      {%{state: :signed_in}, _conn} ->
        {:error, :forbidden}

      {_none, _conn} ->
        {:error, Auth.session_problem(:unauthenticated)}
    end
  end

  defp strings(fields), do: Enum.map(fields, &Atom.to_string/1)
end
