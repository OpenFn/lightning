defmodule LightningWeb.API.GithubSyncHelpers do
  @moduledoc """
  Helpers for the repo connection routes: a GitHub that answers every call
  Lightning makes, people with and without a GitHub account, and the
  resource document the routes take.
  """
  import Lightning.Factories

  @repo_url "https://api.github.com/repos/"

  @public_key """
  -----BEGIN PUBLIC KEY-----
  MIIBITANBgkqhkiG9w0BAQEFAAOCAQ4AMIIBCQKCAQB1ZtDWukVcNcnMLXUsi8Mw
  6WK5pri2sXuNZpT8lMf2fXcEmsJdvEhP3DASDykLyusJp9fV17BzM8JmzC9zNMIc
  OdLhwsl8rKoVrwYjFXXRvPn+5QzpwT/JprymE54lbFJ/lMefkfkJcaSl5khyHNpl
  rGH5g7+zGiMfs+kXItjhW41xEsy552kff3Wq/33R2sdizIDDJjEC/6J942jLpMJe
  HgYaZXZRKsc9b6CSjZS/nVh0OA/bE4deNrSDesyytcMmN3/+l9XYbQqJOgVs/sWl
  TNPEVQabXsPxzIwVGcH+iDRhV31nqe6YoQ/gvNTRnESnC1KRrTB7eCwZP0kHLshX
  AgMBAAE=
  -----END PUBLIC KEY-----
  """

  @doc """
  Stubs GitHub so every call succeeds, and sends `{:github, method, path}` and
  `{:github_body, path, body}` to the test for each, `path` being the URL after
  `https://api.github.com/` and `body` the request body as sent.

  Options:

    * `:missing` - repo paths whose contents GitHub says don't exist.
    * `:secret_missing` - GitHub says the repo secret isn't set.
    * `:down` - every call gets a 500.
  """
  def stub_github(opts \\ []) do
    test = self()
    missing = Keyword.get(opts, :missing, [])

    Mox.stub(Lightning.Tesla.Mock, :call, fn env, _opts ->
      path = String.replace_prefix(env.url, "https://api.github.com/", "")
      send(test, {:github, env.method, path})
      send(test, {:github_body, path, env.body})

      if opts[:down] do
        {:ok, %Tesla.Env{status: 500, body: %{"message" => "down"}}}
      else
        answer(env.method, env.url, missing, opts[:secret_missing])
      end
    end)
  end

  defp answer(:post, "https://api.github.com/app/installations/" <> _, _, _),
    do: ok(201, %{"token" => "installation-token"})

  defp answer(method, @repo_url <> rest, missing, secret_missing),
    do:
      repo_answer(
        method,
        String.split(rest, "/", parts: 3),
        missing,
        secret_missing
      )

  defp repo_answer(:get, [owner, name], _missing, _secret),
    do: ok(200, %{"full_name" => "#{owner}/#{name}", "default_branch" => "main"})

  defp repo_answer(:get, [_owner, _name, "contents/" <> file], missing, _secret) do
    file = file |> String.split("?") |> hd()

    if file in missing,
      do: ok(404, %{"message" => "Not Found"}),
      else: ok(200, %{"sha" => "somesha"})
  end

  defp repo_answer(
         :get,
         [_, _, "actions/secrets/public-key"],
         _missing,
         _secret
       ),
       do: ok(200, %{"key" => Base.encode64(@public_key), "key_id" => "0123"})

  defp repo_answer(:get, [_, _, "actions/secrets/" <> _], _missing, true),
    do: ok(404, %{"message" => "Not Found"})

  defp repo_answer(:get, [_, _, "actions/secrets/" <> _], _missing, _secret),
    do: ok(200, %{"name" => "secret"})

  defp repo_answer(:get, [_, _, "commits/" <> _], _missing, _secret),
    do: ok(200, %{"sha" => "6dc", "commit" => %{"tree" => %{"sha" => "7ec"}}})

  defp repo_answer(:post, [_, _, "actions/workflows/" <> _], _missing, _secret),
    do: ok(204, "")

  defp repo_answer(:post, [_, _, "git/refs/" <> _], _missing, _secret),
    do: ok(200, %{"ref" => "ref"})

  defp repo_answer(:post, [_, _, "git/" <> _], _missing, _secret),
    do: ok(201, %{"sha" => "newsha"})

  defp repo_answer(:patch, [_, _, "git/refs/" <> _], _missing, _secret),
    do: ok(200, %{"ref" => "ref"})

  defp repo_answer(:put, [_, _, "actions/secrets/" <> _], _missing, _secret),
    do: ok(201, "")

  defp repo_answer(:delete, _parts, _missing, _secret), do: ok(204, "")

  defp ok(status, body), do: {:ok, %Tesla.Env{status: status, body: body}}

  @doc "A person with a GitHub account connected, in `project` as `role`."
  def github_member(project, role) do
    user =
      insert(:user)
      |> Lightning.GithubHelpers.set_valid_github_oauth_token!()
      |> Lightning.Repo.reload!()

    if role, do: insert(:project_user, project: project, user: user, role: role)

    user
  end

  @doc "`conn` carrying a personal access token for `user`."
  def as_person(conn, user),
    do:
      Plug.Conn.put_req_header(
        conn,
        "authorization",
        "Bearer " <> Lightning.Accounts.generate_api_token(user)
      )

  @doc "A `repo_connections` resource document with `attributes`."
  def connection_document(attributes \\ %{}) do
    %{
      "data" => %{
        "type" => "repo_connections",
        "attributes" =>
          Map.merge(
            %{
              "github_installation_id" => "1234",
              "repo" => "someaccount/somerepo",
              "branch" => "main"
            },
            attributes
          )
      }
    }
  end

  @doc "Sends `body` as JSON."
  def json_body(conn, method, path, body) do
    conn
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Phoenix.ConnTest.dispatch(
      LightningWeb.Endpoint,
      method,
      path,
      Jason.encode!(body)
    )
  end
end
