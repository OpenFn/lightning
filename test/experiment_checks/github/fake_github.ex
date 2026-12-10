defmodule LightningWeb.ExperimentChecks.Github.FakeGithub do
  @moduledoc """
  Shared set-up for the frozen GitHub checks.

  A fake GitHub that answers every request a build might make, so the checks
  don't depend on which GitHub calls a build makes or in which order. Every
  request is reported to the test process as
  `{:github_request, method, path, body}`, so a check can ask what was written
  to the repo. It only uses modules that exist at the base commit: the
  `Lightning.Tesla.Mock` Mox mock, the factories and `Lightning.Repo`.
  """

  import Plug.Conn, only: [put_req_header: 3]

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
  Stubs `Lightning.Tesla.Mock` with a GitHub where every file, secret and
  branch exists and every write succeeds. `mode` `:down` answers every GitHub
  request 500 instead.
  """
  def stub_github(mode \\ :up) do
    test_pid = self()

    Mox.stub(Lightning.Tesla.Mock, :call, fn env, _opts ->
      path = URI.parse(env.url).path || ""
      send(test_pid, {:github_request, env.method, path, env.body})

      if mode == :down do
        {:ok, %{env | status: 500, body: %{"message" => "down"}}}
      else
        {status, body} = answer(env.method, path)
        {:ok, %{env | status: status, body: body}}
      end
    end)

    :ok
  end

  defp answer(:post, "/app/installations/" <> _),
    do: {201, %{"token" => "installation-token"}}

  defp answer(:post, "/login/oauth/access_token"),
    do:
      {200,
       %{
         "access_token" => "access-token",
         "refresh_token" => "refresh-token",
         "expires_in" => 28_800,
         "refresh_token_expires_in" => 15_897_600,
         "token_type" => "bearer"
       }}

  defp answer(:get, "/user/installations"),
    do:
      {200,
       %{
         "installations" => [
           %{"id" => 1234, "account" => %{"type" => "User", "login" => "u"}}
         ]
       }}

  defp answer(:get, "/installation/repositories"),
    do:
      {200,
       %{
         "repositories" => [
           %{"full_name" => "someaccount/somerepo", "default_branch" => "main"}
         ]
       }}

  defp answer(method, "/repos/" <> rest) do
    segments = String.split(rest, "/")
    repo_answer(method, Enum.drop(segments, 2), Enum.take(segments, 2))
  end

  defp answer(:delete, _path), do: {204, ""}
  defp answer(:get, _path), do: {200, %{}}
  defp answer(_method, _path), do: {201, %{}}

  defp repo_answer(:get, [], [owner, name]),
    do: {200, %{"full_name" => "#{owner}/#{name}", "default_branch" => "main"}}

  defp repo_answer(:get, ["branches"], _repo),
    do: {200, [%{"name" => "main"}, %{"name" => "branch"}]}

  defp repo_answer(:get, ["contents" | file], _repo) do
    {200,
     %{
       "sha" => "somesha",
       "path" => Enum.join(file, "/"),
       "content" => Base.encode64(template_for(file))
     }}
  end

  defp repo_answer(:delete, ["contents" | _], _repo),
    do: {200, %{"commit" => %{"sha" => "deletesha"}}}

  defp repo_answer(:get, ["actions", "secrets", "public-key"], _repo),
    do:
      {200,
       %{"key" => Base.encode64(@public_key), "key_id" => "012345678912345678"}}

  defp repo_answer(:get, ["actions", "secrets", name], _repo),
    do: {200, %{"name" => name}}

  defp repo_answer(:put, ["actions", "secrets", _name], _repo), do: {201, ""}
  defp repo_answer(:delete, ["actions", "secrets", _name], _repo), do: {204, ""}

  defp repo_answer(:get, ["actions", "workflows", _wf, "runs"], _repo),
    do: {200, %{"total_count" => 0, "workflow_runs" => []}}

  defp repo_answer(:post, ["actions", "workflows", _wf, "dispatches"], _repo),
    do: {204, ""}

  defp repo_answer(:post, ["dispatches"], _repo), do: {204, ""}

  defp repo_answer(:get, ["commits" | _], _repo),
    do: {200, %{"sha" => "6dc", "commit" => %{"tree" => %{"sha" => "7ec"}}}}

  defp repo_answer(:get, ["git", "trees" | _], _repo),
    do: {200, %{"sha" => "7ec", "tree" => [], "truncated" => false}}

  defp repo_answer(:get, ["git", "ref" | _], _repo),
    do: {200, %{"ref" => "refs/heads/main", "object" => %{"sha" => "6dc"}}}

  defp repo_answer(:get, ["git", "refs" | _], _repo),
    do: {200, %{"ref" => "refs/heads/main", "object" => %{"sha" => "6dc"}}}

  defp repo_answer(:get, ["git", "blobs", _sha], _repo),
    do: {200, %{"sha" => "3a0f8", "content" => Base.encode64("{}")}}

  defp repo_answer(:post, ["git", "refs", _ | _], _repo),
    do: {200, %{"ref" => "refs/heads/branch", "object" => %{"sha" => "7abcd"}}}

  defp repo_answer(:patch, ["git", "refs", _ | _], _repo),
    do: {200, %{"ref" => "refs/heads/branch", "object" => %{"sha" => "7abcd"}}}

  defp repo_answer(:post, ["git", _kind], _repo),
    do: {201, %{"sha" => "7abcd", "ref" => "refs/heads/branch"}}

  defp repo_answer(:put, ["contents" | _], _repo),
    do: {201, %{"content" => %{"sha" => "newsha"}, "commit" => %{"sha" => "c"}}}

  defp repo_answer(:delete, _rest, _repo), do: {204, ""}
  defp repo_answer(:get, _rest, _repo), do: {200, %{}}
  defp repo_answer(_method, _rest, _repo), do: {201, %{"sha" => "7abcd"}}

  defp template_for(file) do
    name = List.last(file) || ""

    template =
      cond do
        String.ends_with?(name, "openfn-pull.yml") -> "pull.yml"
        String.contains?(name, "deploy") -> "deploy.yml"
        true -> nil
      end

    if template do
      :code.priv_dir(:lightning)
      |> Path.join("github/#{template}")
      |> File.read!()
    else
      "{}"
    end
  end

  @doc "Every GitHub request reported to this process so far, oldest first."
  def github_requests(acc \\ []) do
    receive do
      {:github_request, method, path, body} ->
        github_requests([{method, path, body} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  @doc "A JSON API conn bearing `token`."
  def api_conn(conn, token) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  @doc "A personal access token for `user`."
  def pat(user), do: Lightning.Accounts.generate_api_token(user)

  @doc "A user with a live GitHub connection."
  def github_user do
    Lightning.Factories.insert(:user)
    |> Ecto.Changeset.change(%{
      github_oauth_token: %{
        "access_token" => "access-token",
        "refresh_token" => "refresh-token",
        "expires_at" =>
          DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601(),
        "refresh_token_expires_at" =>
          DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()
      }
    })
    |> Lightning.Repo.update!()
  end

  @doc "A project with `user` as a member in `role`, and `attrs` on top."
  def project_with(user, role, attrs \\ %{}) do
    Lightning.Factories.insert(
      :project,
      Map.merge(%{project_users: [%{user_id: user.id, role: role}]}, attrs)
    )
  end

  @doc "A sandbox of `parent` with `user` as a member in `role`."
  def sandbox_with(parent, user, role) do
    Lightning.Factories.insert(:project,
      parent: parent,
      project_users: [%{user_id: user.id, role: role}]
    )
  end

  @doc "Marks `project` scheduled for deletion."
  def schedule_deletion!(project) do
    project
    |> Ecto.Changeset.change(%{
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Lightning.Repo.update!()
  end

  @doc "The repo connection rows of `project_id`."
  def connections_of(project_id) do
    import Ecto.Query

    from(c in Lightning.VersionControl.ProjectRepoConnection,
      where: c.project_id == ^project_id
    )
    |> Lightning.Repo.all()
  end

  @doc "Decoded JSON body of `conn`."
  def json(conn), do: Jason.decode!(conn.resp_body)

  @doc "The problem `code` of `conn`'s body, or nil."
  def problem_code(conn) do
    case Jason.decode(conn.resp_body) do
      {:ok, %{"code" => code}} -> code
      _ -> nil
    end
  end

  @doc "Whether any request matches `fun`."
  def any_request?(requests, fun), do: Enum.any?(requests, fun)

  @doc "Whether `requests` hold a write of the repo's Actions secret."
  def wrote_secret?(requests) do
    Enum.any?(requests, fn {method, path, _} ->
      method == :put and String.contains?(path, "/actions/secrets/")
    end)
  end

  @doc """
  Whether `requests` hold a write of a GitHub workflow file under
  `.github/workflows`, either through the contents API or a git tree.
  """
  def wrote_workflow_file?(requests) do
    Enum.any?(requests, fn {method, path, body} ->
      method in [:put, :post] and
        (String.contains?(path, ".github/workflows") or
           (String.contains?(path, "/git/trees") and
              String.contains?(body_text(body), ".github/workflows")))
    end)
  end

  @doc "Whether `requests` hold a deletion of the repo's Actions secret."
  def deleted_secret?(requests) do
    Enum.any?(requests, fn {method, path, _} ->
      method == :delete and String.contains?(path, "/actions/secrets/")
    end)
  end

  @doc """
  Whether `requests` hold a removal of the deploy workflow file, through the
  contents API or by a git tree that drops it.
  """
  def removed_deploy_file?(requests) do
    Enum.any?(requests, fn {method, path, body} ->
      (method == :delete and String.contains?(path, "/contents/") and
         String.contains?(path, "deploy")) or
        (method == :post and String.contains?(path, "/git/trees") and
           String.contains?(body_text(body), "deploy"))
    end)
  end

  @doc "Whether `requests` hold a dispatch that starts a GitHub Action."
  def dispatched?(requests) do
    Enum.any?(requests, fn {method, path, _} ->
      method == :post and String.ends_with?(path, "/dispatches")
    end)
  end

  defp body_text(body) when is_binary(body), do: body
  defp body_text(nil), do: ""
  defp body_text(body), do: inspect(body)
end
