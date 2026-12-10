defmodule LightningWeb.API.GithubHelpers do
  @moduledoc """
  A stand-in GitHub for the repo connection routes. `stub_github/1` answers
  every GitHub call the way a working repo would, and tells the test process
  about each one as `{:github, method, path}`, the path after
  `https://api.github.com`.

  Options:

    * `:missing` - repo file paths and secret names GitHub answers 404 for.
    * `:down` - every call fails as if GitHub can't be reached.
    * `:installations` - the installation ids the user's GitHub account can
      reach. Defaults to `["1234"]`.
  """
  import ExUnit.Assertions

  @api "https://api.github.com"

  def stub_github(opts \\ []) do
    test = self()
    missing = Keyword.get(opts, :missing, [])
    installations = Keyword.get(opts, :installations, ["1234"])

    Mox.stub(Lightning.Tesla.Mock, :call, fn %{method: method, url: url},
                                             _opts ->
      "https://api.github.com" <> path = url
      send(test, {:github, method, path})

      if opts[:down],
        do: {:error, :econnrefused},
        else: answer(method, path, missing, installations)
    end)
  end

  defp answer(:get, "/user/installations", _missing, installations),
    do:
      ok(200, %{
        "installations" =>
          Enum.map(installations, &%{"id" => &1, "account" => %{}})
      })

  defp answer(:post, "/app/installations/" <> _rest, _missing, _installations),
    do: ok(201, %{"token" => "installation-token"})

  defp answer(method, "/repos/" <> rest, missing, _installations) do
    [owner, name | tail] = String.split(rest, "/")
    repo_answer(method, tail, "#{owner}/#{name}", missing)
  end

  defp repo_answer(:get, [], repo, _missing),
    do: ok(200, %{"full_name" => repo, "default_branch" => "main"})

  defp repo_answer(:get, ["contents" | path], _repo, missing) do
    if Enum.join(path, "/") in missing,
      do: ok(404, %{"message" => "Not Found"}),
      else: ok(200, %{"sha" => "somesha"})
  end

  defp repo_answer(:get, ["actions", "secrets", "public-key"], _repo, _missing),
    do:
      ok(200, %{
        "key" => Base.encode64(:crypto.strong_rand_bytes(32)),
        "key_id" => "012345678912345678"
      })

  defp repo_answer(:get, ["actions", "secrets", name], _repo, missing) do
    if name in missing,
      do: ok(404, %{"message" => "Not Found"}),
      else: ok(200, %{"name" => name})
  end

  defp repo_answer(:put, ["actions", "secrets", _name], _repo, _missing),
    do: ok(201, "")

  defp repo_answer(:delete, ["actions", "secrets", _name], _repo, _missing),
    do: ok(204, "")

  defp repo_answer(:delete, ["contents" | _path], _repo, _missing),
    do: ok(200, %{"sha" => "somesha"})

  defp repo_answer(:get, ["commits", "heads" | _branch], _repo, _missing),
    do: ok(200, %{"sha" => "6dc", "commit" => %{"tree" => %{"sha" => "7ec"}}})

  defp repo_answer(:post, ["git", kind], _repo, _missing)
       when kind in ["blobs", "trees", "commits"],
       do: ok(201, %{"sha" => "7abcd"})

  defp repo_answer(method, ["git", "refs" | _ref], _repo, _missing)
       when method in [:post, :patch],
       do: ok(200, %{"ref" => "refs/heads/main"})

  defp repo_answer(:post, ["actions", "workflows", _file, "dispatches"], _, _),
    do: ok(204, "")

  defp ok(status, body), do: {:ok, %Tesla.Env{status: status, body: body}}

  @doc "Asserts GitHub was asked `method` on `path` during the test."
  def assert_github_called(method, path) do
    assert_received {:github, ^method, ^path}
  end

  @doc "Every GitHub call the test made, in order."
  def github_calls do
    receive do
      {:github, method, path} -> [{method, path} | github_calls()]
    after
      0 -> []
    end
  end

  def api_secret_name(project_id),
    do: "OPENFN_#{String.replace(project_id, "-", "_")}_API_KEY"

  def repo_connection_url(project_id),
    do: "/api/v3/projects/#{project_id}/repo_connection"

  def endpoint_url(path), do: LightningWeb.Endpoint.url() <> path

  def connection_document(attributes),
    do: %{"data" => %{"type" => "repo-connections", "attributes" => attributes}}

  @doc false
  def api, do: @api
end
