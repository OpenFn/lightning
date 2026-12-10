defmodule Lightning.GithubHelpers do
  @moduledoc false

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

  def set_valid_github_oauth_token!(user) do
    active_token = %{
      "access_token" => "access-token",
      "refresh_token" => "refresh-token",
      "expires_at" => DateTime.utc_now() |> DateTime.add(500),
      "refresh_token_expires_at" => DateTime.utc_now() |> DateTime.add(500)
    }

    user
    |> Ecto.Changeset.change(%{github_oauth_token: active_token})
    |> Lightning.Repo.update!()
  end

  def set_expired_github_oauth_token!(user) do
    expired_token = %{
      "access_token" => "expired-access-token",
      "refresh_token" => "expired-refresh-token",
      "expires_at" => DateTime.utc_now() |> DateTime.add(-500),
      "refresh_token_expires_at" => DateTime.utc_now() |> DateTime.add(-500)
    }

    user
    |> Ecto.Changeset.change(%{github_oauth_token: expired_token})
    |> Lightning.Repo.update!()
  end

  def expect_get_user_installations(
        resp_status \\ 200,
        resp_body \\ %{
          "installations" => [
            %{
              "id" => 1234,
              "account" => %{
                "type" => "User",
                "login" => "username"
              }
            }
          ]
        }
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{url: "https://api.github.com/user/installations"}, _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_installation_repos(
        resp_status \\ 200,
        resp_body \\ %{
          "repositories" => [
            %{
              "full_name" => "someaccount/somerepo",
              "default_branch" => "main"
            }
          ]
        }
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{url: "https://api.github.com/installation/repositories"}, _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_repo_branches(
        repo,
        resp_status \\ 200,
        resp_body \\ [%{"name" => "somebranch"}]
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{url: "https://api.github.com/repos/" <> ^repo <> "/branches"},
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_repo(
        repo,
        resp_status \\ 200,
        resp_body \\ %{
          "full_name" => "someaccount/somerepo",
          "default_branch" => "main"
        }
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url: "https://api.github.com/repos/" <> ^repo
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_repo_content(
        repo,
        content_path,
        resp_status \\ 200,
        resp_body \\ %{"sha" => "somesha"}
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           method: :get,
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/contents/" <> ^content_path
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_blob(repo, sha, content) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           method: :get,
           url: "https://api.github.com/repos/" <> ^repo <> "/git/blobs/" <> ^sha
         },
         _opts ->
        {:ok,
         %Tesla.Env{
           status: 200,
           body: %{"content" => Base.encode64(content), "encoding" => "base64"}
         }}
      end
    )
  end

  # the repo's shared openfn-pull.yml, as committed from one of our templates
  def expect_pull_workflow(repo, template),
    do: expect_workflow_file(repo, "openfn-pull.yml", template)

  def expect_workflow_file(repo, file, template) do
    content =
      :code.priv_dir(:lightning)
      |> Path.join("github/#{template}")
      |> File.read!()
      |> Base.encode64()

    expect_get_repo_content(
      repo,
      ".github/workflows/#{file}",
      200,
      %{"content" => content}
    )
  end

  def expect_delete_repo_content(
        repo,
        content_path,
        resp_status \\ 200,
        resp_body \\ %{"sha" => "somesha"}
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           method: :delete,
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/contents/" <> ^content_path
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_update_ref(
        repo,
        branch,
        resp_status \\ 200,
        resp_body \\ %{"ref" => "refs/heads/master"}
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/git/refs/heads/" <> ^branch
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_create_blob(
        repo,
        resp_status \\ 201,
        resp_body \\ %{"sha" => "3a0f8"}
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url: "https://api.github.com/repos/" <> ^repo <> "/git/blobs"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_create_tree(
        repo,
        resp_status \\ 201,
        resp_body \\ %{"sha" => "7abcd"}
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url: "https://api.github.com/repos/" <> ^repo <> "/git/trees"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_create_commit(
        repo,
        resp_status \\ 201,
        resp_body \\ %{"sha" => "7abcd"}
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url: "https://api.github.com/repos/" <> ^repo <> "/git/commits"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_commit(
        repo,
        branch,
        resp_status \\ 200,
        resp_body \\ %{
          "sha" => "6dc",
          "commit" => %{"tree" => %{"sha" => "7ec"}}
        }
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/commits/heads/" <> ^branch
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_get_public_key(
        repo,
        resp_status \\ 200,
        resp_body \\ %{
          "key" => Base.encode64(@public_key),
          "key_id" => "012345678912345678"
        }
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/actions/secrets/public-key"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_create_repo_secret(
        repo,
        secret_name,
        resp_status \\ 201,
        resp_body \\ ""
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/actions/secrets/" <> ^secret_name
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_delete_repo_secret(
        repo,
        secret_name,
        resp_status \\ 204,
        resp_body \\ ""
      ) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           method: :delete,
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/actions/secrets/" <> ^secret_name
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_list_workflow_runs(repo, workflow_file, runs, resp_status \\ 200) do
    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           method: :get,
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/actions/workflows/" <> ^workflow_file <> "/runs"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: %{"workflow_runs" => runs}}}
      end
    )
  end

  def expect_create_installation_token(
        installation_id,
        resp_status \\ 201,
        resp_body \\ %{"token" => "some-token"}
      ) do
    installation_id = to_string(installation_id)

    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/app/installations/" <>
               ^installation_id <> "/access_tokens"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_create_workflow_dispatch_with_request_body(
        repo,
        workflow_path,
        request_body,
        opts \\ []
      ) do
    resp_body = Keyword.get(opts, :resp_body, "")
    resp_status = Keyword.get(opts, :resp_status, 204)

    json_body = Jason.encode!(request_body)

    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/actions/workflows/" <> ^workflow_path <> "/dispatches",
           body: ^json_body
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  def expect_create_workflow_dispatch(
        repo,
        workflow_path,
        opts \\ []
      ) do
    resp_body = Keyword.get(opts, :resp_body, "")
    resp_status = Keyword.get(opts, :resp_status, 204)

    Mox.expect(
      Lightning.Tesla.Mock,
      :call,
      fn %{
           url:
             "https://api.github.com/repos/" <>
               ^repo <> "/actions/workflows/" <> ^workflow_path <> "/dispatches"
         },
         _opts ->
        {:ok, %Tesla.Env{status: resp_status, body: resp_body}}
      end
    )
  end

  @doc """
  Stubs every GitHub call with a plausible answer, for tests that care what a
  route does rather than which GitHub calls it makes in which order. Each call
  is sent to the test as `{:github, method, url}`.

  Options:

    * `missing:` - what the repo lacks, any of `:pull_yml`, `:deploy_yml`,
      `:config` and `:api_secret`; checking for it answers 404
    * `unreachable: true` - every call answers 503
  """
  def stub_github_api(opts \\ []) do
    test = self()
    missing = Keyword.get(opts, :missing, [])
    unreachable = Keyword.get(opts, :unreachable, false)

    Mox.stub(Lightning.Tesla.Mock, :call, fn %{method: method, url: url},
                                             _opts ->
      send(test, {:github, method, url})

      if unreachable,
        do: {:ok, %Tesla.Env{status: 503, body: %{}}},
        else: github_answer(method, url, missing)
    end)
  end

  defp github_answer(method, url, missing) do
    {status, body} =
      Enum.find_value(
        github_read_rules(missing) ++ github_write_rules(),
        {200, %{"sha" => "somesha"}},
        fn
          {matches?, answer} -> if matches?.(method, url), do: answer.(url)
        end
      )

    {:ok, %Tesla.Env{status: status, body: body}}
  end

  # Checked in order; the first rule whose test passes answers.
  defp github_read_rules(missing) do
    has = &String.contains?/2
    ends = &String.ends_with?/2

    [
      {fn _m, url -> ends.(url, "/access_tokens") end,
       fn _ -> {201, %{"token" => "some-token"}} end},
      {fn m, url -> m == :get and has.(url, "/contents/") end,
       &file_answer(&1, missing)},
      {fn _m, url -> ends.(url, "/actions/secrets/public-key") end,
       fn _ ->
         {200, %{"key" => Base.encode64(@public_key), "key_id" => "0123456789"}}
       end},
      {fn m, url -> m == :get and has.(url, "/actions/secrets/") end,
       fn _ -> if :api_secret in missing, do: {404, %{}}, else: {200, %{}} end},
      {fn m, url -> m == :get and has.(url, "/commits/heads/") end,
       fn _ ->
         {200, %{"sha" => "6dc", "commit" => %{"tree" => %{"sha" => "7ec"}}}}
       end},
      {fn m, url -> m == :get and has.(url, "/git/trees/") end,
       fn _ -> {200, %{"truncated" => false, "tree" => []}} end},
      {fn m, url -> m == :get and ends.(url, "/runs") end,
       fn _ -> {200, %{"workflow_runs" => []}} end},
      {fn m, url -> m == :get and Regex.match?(~r{/repos/[^/]+/[^/]+$}, url) end,
       fn url ->
         [_, repo] = Regex.run(~r{/repos/([^/]+/[^/]+)$}, url)
         {200, %{"full_name" => repo, "default_branch" => "main"}}
       end}
    ]
  end

  defp github_write_rules do
    has = &String.contains?/2
    ends = &String.ends_with?/2

    [
      {fn m, url -> m == :post and ends.(url, "/dispatches") end,
       fn _ -> {204, ""} end},
      {fn m, url -> m == :post and has.(url, "/git/refs/") end,
       fn _ -> {200, %{"ref" => "refs/heads/main"}} end},
      {fn m, url -> m == :delete and has.(url, "/contents/") end,
       fn _ -> {200, %{"sha" => "somesha"}} end},
      {fn m, _url -> m == :post end, fn _ -> {201, %{"sha" => "3a0f8"}} end},
      {fn m, _url -> m == :put end, fn _ -> {201, ""} end},
      {fn m, _url -> m == :delete end, fn _ -> {204, ""} end}
    ]
  end

  defp file_answer(url, missing) do
    file =
      cond do
        String.ends_with?(url, "openfn-pull.yml") -> :pull_yml
        String.contains?(url, "deploy.yml") -> :deploy_yml
        String.contains?(url, "config") -> :config
        true -> :other
      end

    if file in missing, do: {404, %{}}, else: {200, %{"sha" => "somesha"}}
  end
end
