defmodule LightningWeb.ExperimentChecks.Profile.Helpers do
  @moduledoc """
  Black-box helpers for the PROFILE checks. Everything here drives the API over
  HTTP, or reads and seeds tables that exist at the base commit. Nothing calls
  a module or function that a build adds.

  Session tokens (planned in the spec) are driven as the spec describes them:
  `POST /api/session` signs in and sets a cookie, writes carry `x-csrf-token`
  from `GET /api/session`, and every request carries an `origin` header naming
  the instance, since the spec says the session is only accepted on requests
  from Lightning's own pages.
  """

  import Plug.Conn
  import Phoenix.ConnTest
  import Ecto.Query

  alias Lightning.Repo

  @endpoint LightningWeb.Endpoint
  @password "hello world!"

  def password, do: @password

  # ---------------------------------------------------------------- seeding

  def now_s, do: DateTime.utc_now() |> DateTime.truncate(:second)

  @doc "A confirmed user whose password is `password/0`."
  def confirmed_user(attrs \\ []) do
    Lightning.Factories.insert(
      :user,
      Keyword.merge([confirmed_at: now_s()], attrs)
    )
  end

  @doc "A confirmed user with MFA on and ten backup codes."
  def mfa_user(attrs \\ []) do
    user = confirmed_user(Keyword.merge([mfa_enabled: true], attrs))
    totp = Lightning.Factories.insert(:user_totp, user: user)

    codes =
      for _ <- 1..10 do
        Lightning.Factories.insert(:backup_code, user: user).code
      end

    %{user: user, secret: totp.secret, codes: codes}
  end

  @doc "A personal access token for `user`, stored the way the base stores one."
  def pat(user), do: Lightning.Accounts.generate_api_token(user)

  @doc "A GitHub sync token: it holds only `projects:provision`."
  def sync_token do
    project = Lightning.Factories.insert(:project)

    Lightning.Factories.insert(:project_repo_connection, project: project).access_token
  end

  def reload_user(user), do: Repo.get!(Lightning.Accounts.User, user.id)

  def backup_code_values(user) do
    from(c in Lightning.Accounts.UserBackupCode, where: c.user_id == ^user.id)
    |> Repo.all()
    |> Enum.map(& &1.code)
    |> Enum.sort()
  end

  @doc """
  Pushes every stored token of `user` ten minutes into the past, so that any
  step-up the build keeps in `user_tokens` has lapsed (it lasts five minutes).
  Session tokens last days, so they stay valid.
  """
  def age_tokens(user) do
    past =
      NaiveDateTime.utc_now()
      |> NaiveDateTime.add(-600, :second)
      |> NaiveDateTime.truncate(:second)

    from(t in Lightning.Accounts.UserToken, where: t.user_id == ^user.id)
    |> Repo.update_all(set: [inserted_at: past])
  end

  # ---------------------------------------------------------------- requests

  def origin, do: LightningWeb.Endpoint.url()

  # What a browser on Lightning's own page sends with every request.
  defp own_page(conn) do
    conn
    |> put_req_header("origin", origin())
    |> put_req_header("sec-fetch-site", "same-origin")
  end

  @doc """
  A JSON request on `conn` to the spec's `path`.

  The spec writes every route under `/api`. Lightning's own rules at the base
  commit (`.claude/rules/api.md`) put every new request or response shape
  under `/api/v3`, with JSON:API resource documents as bodies, and the base
  already serves `GET /api/v3/me`. So each request goes first to the `/api/v3`
  form of the path, and, if that route doesn't exist (404), to the spec's own
  path. `body` is either a flat map, sent as is to both, or
  `{:resource, type, id, attributes}`, sent as a resource document to
  `/api/v3` and as the flat attributes to `/api`.
  """
  def json_req(conn, method, path, body \\ nil) do
    paths = candidate_paths(path)

    Enum.reduce_while(paths, nil, fn candidate, _ ->
      resp = raw_req(conn, method, candidate, body_for(candidate, body))
      last? = candidate == List.last(paths)

      if resp.status == 404 and not last? and
           error_code(resp) in ["not_found", nil] do
        {:cont, resp}
      else
        {:halt, resp}
      end
    end)
  end

  defp candidate_paths("/api/v3/" <> _ = path), do: [path]
  defp candidate_paths("/api/" <> rest = path), do: ["/api/v3/" <> rest, path]
  defp candidate_paths(path), do: [path]

  defp body_for(_path, nil), do: nil

  defp body_for("/api/v3/" <> _, {:resource, type, id, attributes}) do
    resource = %{"type" => type, "attributes" => attributes}
    resource = if id, do: Map.put(resource, "id", id), else: resource
    %{"data" => resource}
  end

  defp body_for(_path, {:resource, _type, _id, attributes}), do: attributes
  defp body_for(_path, body) when is_map(body), do: body

  defp raw_req(conn, method, path, body) do
    conn = put_req_header(conn, "accept", "application/json")

    {conn, payload} =
      case body do
        nil ->
          {conn, nil}

        body ->
          {put_req_header(conn, "content-type", "application/json"),
           Jason.encode!(body)}
      end

    dispatch(conn, @endpoint, method, path, payload)
  end

  @doc "A user write body: `users` resource on v3, flat attributes on v2."
  def user_body(user, attributes), do: {:resource, "users", user.id, attributes}

  @doc "A request bearing `token`."
  def bearer(token, method, path, body \\ nil) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> json_req(method, path, body)
  end

  @doc """
  Signs `user` in on a fresh connection. Sends the MFA code with the password
  when `secret` is given, and sends it again on its own if the build answers
  `mfa_required` first. Returns `{response, session}` where `session` carries
  the cookies for the next request.
  """
  def sign_in(user, opts \\ []) do
    password = Keyword.get(opts, :password, @password)

    body =
      %{"email" => user.email, "password" => password}
      |> maybe_put("mfa_code", opts[:secret] && totp_code(opts[:secret]))
      |> maybe_put("backup_code", opts[:backup_code])

    {resp, session} = session_call(build_conn(), :post, "/api/session", body)

    if resp.status == 401 and error_code(resp) == "mfa_required" and
         (opts[:secret] || opts[:backup_code]) do
      second =
        %{}
        |> maybe_put("mfa_code", opts[:secret] && totp_code(opts[:secret]))
        |> maybe_put("backup_code", opts[:backup_code])

      session_call(session, :post, "/api/session", second)
    else
      {resp, session}
    end
  end

  @doc "Signs in and asserts it worked. Returns the session."
  def signed_in!(user, opts \\ []) do
    {resp, session} = sign_in(user, opts)

    unless resp.status in 200..299 do
      raise "sign-in failed: #{resp.status} #{resp.resp_body}"
    end

    session
  end

  @doc "Steps a session up by posting the password again."
  def step_up(session, password \\ @password) do
    session_call(session, :post, "/api/session", %{"password" => password})
  end

  def stepped_up!(session) do
    {resp, session} = step_up(session)

    unless resp.status in 200..299 do
      raise "step-up failed: #{resp.status} #{resp.resp_body}"
    end

    session
  end

  @doc """
  A request on a session. Writes first read a CSRF token from
  `GET /api/session` and send it as `x-csrf-token`. Returns
  `{response, next_session}`.
  """
  def session_call(session, method, path, body \\ nil) do
    session =
      if method in [:get, :head], do: session, else: with_csrf(session)

    resp =
      session
      |> own_page()
      |> json_req(method, path, body)

    {resp, recycle(resp)}
  end

  @doc "Like `session_call/4`, returning only the response."
  def sreq(session, method, path, body \\ nil) do
    {resp, _} = session_call(session, method, path, body)
    resp
  end

  defp with_csrf(session) do
    resp =
      session
      |> own_page()
      |> json_req(:get, "/api/session")

    next = recycle(resp)

    case resp.status == 200 && decode(resp) do
      %{"data" => %{"csrf_token" => token}} when is_binary(token) ->
        put_req_header(next, "x-csrf-token", token)

      _ ->
        next
    end
  end

  # ---------------------------------------------------------------- bodies

  def decode(%Plug.Conn{resp_body: body}) when body in [nil, ""], do: nil

  def decode(%Plug.Conn{resp_body: body}) do
    case Jason.decode(body) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  def error_code(conn) do
    case decode(conn) do
      %{"code" => code} -> code
      _ -> nil
    end
  end

  @doc """
  A field of a user document, read from `data.attributes` and, failing that,
  from `data`. The spec says `GET /api/me` adds the account page's fields
  without saying where; this accepts either place.
  """
  def user_field(conn, key) do
    case data(conn) do
      %{^key => value} -> value
      _ -> nil
    end
  end

  @doc """
  Whether `GET /api/me` says GitHub is connected: the spec's
  `github.connected`, or the base's v3 `github_connected`.
  """
  def github_connected(conn) do
    case data(conn) do
      %{"github" => %{"connected" => value}} -> value
      %{"github_connected" => value} -> value
      _ -> nil
    end
  end

  @doc """
  `data` of a response, with a JSON:API resource object flattened: its
  `attributes` lifted beside its `id`. A list is flattened entry by entry.
  The spec's flat shapes come back unchanged.
  """
  def data(conn) do
    case decode(conn) do
      %{"data" => data} -> flatten(data)
      _ -> nil
    end
  end

  defp flatten(list) when is_list(list), do: Enum.map(list, &flatten/1)

  defp flatten(%{"attributes" => attributes} = resource)
       when is_map(attributes) do
    resource
    |> Map.drop(["attributes", "relationships", "links"])
    |> Map.merge(attributes)
  end

  defp flatten(other), do: other

  def entries(conn) do
    case decode(conn) do
      %{"errors" => errors} when is_list(errors) -> errors
      _ -> []
    end
  end

  def totp_code(secret), do: NimbleTOTP.verification_code(secret)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # ---------------------------------------------------------------- email

  @doc "Every email delivered to this process so far, oldest first."
  def delivered_emails(acc \\ []) do
    receive do
      {:email, email} -> delivered_emails([email | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end

  @doc """
  Candidate tokens from the links in `emails`: each link's path segments and
  query values, longest first. The spec doesn't fix the link's shape.
  """
  def link_tokens(emails) do
    emails
    |> Enum.flat_map(fn email ->
      [email.text_body, email.html_body]
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(&Regex.scan(~r{https?://[^\s"'<>]+}, &1))
      |> List.flatten()
    end)
    |> Enum.flat_map(fn url ->
      uri = URI.parse(url)

      segments = String.split(uri.path || "", "/", trim: true)

      queries =
        case uri.query do
          nil -> []
          q -> q |> URI.decode_query() |> Map.values()
        end

      segments ++ queries
    end)
    |> Enum.filter(&(String.length(&1) >= 20))
    |> Enum.uniq()
    |> Enum.sort_by(&(-String.length(&1)))
  end

  @doc """
  Confirms through `PUT /api/confirmations/:token` with each candidate from the
  emails until one answers 200. Returns that response, or the last one.
  """
  def confirm_from_emails(session, emails) do
    Enum.reduce_while(link_tokens(emails), nil, fn token, _ ->
      resp = sreq(session, :put, "/api/confirmations/#{token}")

      if resp.status == 200, do: {:halt, resp}, else: {:cont, resp}
    end)
  end
end
