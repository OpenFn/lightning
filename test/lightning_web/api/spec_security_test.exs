defmodule LightningWeb.API.SpecSecurityTest do
  @moduledoc """
  Holds each operation's `security` in the OpenAPI spec to what the route does,
  both ways: every credential it lists gets in, and every one it leaves out is
  refused. A service account's grant is held both ways too: the grant alone
  gets in, and every other grant without it is 403 `insufficient_scope`.

  Each request names real records the caller may use: a project owned by a
  superuser, its workflow, job, run, credential and collection, one of their
  personal access tokens, and the project's own repo connection. So a 401 or
  403 can only mean the credential was refused. The session is sent from Lightning's own page, with its CSRF
  token.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import LightningWeb.ApiReadHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.ServiceAccount.AccessToken

  @methods ~w(get put post delete patch)
  @schemes ~w(personalAccessToken session serviceAccount repoConnection)

  @operations (for {path, item} <-
                     YamlElixir.read_from_file!(
                       LightningWeb.API.OpenApiController.path()
                     )["paths"],
                   {method, operation} <- item,
                   method in @methods do
                 security = operation["security"]

                 {String.upcase(method), path,
                  security |> Enum.flat_map(&Map.keys/1) |> Enum.uniq(),
                  security == [] or %{} in security,
                  Enum.flat_map(security, &Map.get(&1, "serviceAccount", []))}
               end)

  # At the latest version, which reaches every route.
  @version LightningWeb.API.Version.released()
           |> List.last()
           |> Date.to_iso8601()

  setup do
    owner = Lightning.AccountsFixtures.superuser_fixture()
    project = insert(:project, project_users: [%{user: owner, role: :owner}])
    run = insert_run(project)
    work_order = Lightning.Repo.preload(run, work_order: :workflow).work_order
    credential = insert(:credential, user: owner)
    insert(:project_credential, project: project, credential: credential)

    %{
      owner: owner,
      repo_connection: insert(:project_repo_connection, project: project),
      ids: %{
        project: project.id,
        workflow: work_order.workflow_id,
        job: insert(:job, workflow: work_order.workflow).id,
        run: run.id,
        work_order: work_order.id,
        credential: credential.id,
        collection: insert(:collection, project: project).id,
        token:
          build(:user_token, user: owner)
          |> with_personal_access_token()
          |> insert()
          |> Map.fetch!(:id),
        user: owner.id
      }
    }
  end

  for {verb, path, schemes, open?, grants} <- @operations do
    @verb verb
    @path path

    for scheme <- schemes do
      @scheme scheme
      @grants grants

      test "#{verb} #{path} lets in #{scheme}, which the spec lists", ctx do
        conn = ctx |> as(@scheme, @grants) |> request(@verb, @path, ctx)

        refute conn.status in [401, 403],
               "#{@verb} #{@path} answered #{answer(conn)} to " <>
                 "#{@scheme}, which the spec lists in its security"
      end
    end

    if open? do
      test "#{verb} #{path} lets in a request with no credentials, as the spec says",
           ctx do
        conn = ctx |> as(:none, []) |> request(@verb, @path, ctx)

        refute conn.status in [401, 403],
               "#{@verb} #{@path} answered #{answer(conn)} to a request " <>
                 "with no credentials, though the spec says it is open"
      end
    else
      for scheme <- @schemes -- schemes do
        @scheme scheme

        test "#{verb} #{path} refuses #{scheme}, which the spec leaves out",
             ctx do
          conn =
            ctx
            |> as(@scheme, AccessToken.scopes())
            |> request(@verb, @path, ctx)

          assert conn.status in [401, 403],
                 "#{@verb} #{@path} answered #{answer(conn)} to " <>
                   "#{@scheme}, which the spec leaves out of its security"
        end
      end
    end

    for grant <- grants do
      @grant grant

      test "#{verb} #{path} needs #{grant}, as the spec says", ctx do
        conn =
          ctx
          |> as("serviceAccount", AccessToken.scopes() -- [@grant])
          |> request(@verb, @path, ctx)

        assert {conn.status, code(conn)} == {403, "insufficient_scope"},
               "#{@verb} #{@path} answered #{answer(conn)} to a service " <>
                 "account token holding every grant but #{@grant}, which " <>
                 "the spec says it needs"

        assert_refused_for_scope(conn, @grant)
      end
    end
  end

  # A service account holds `grants`; the other credentials ignore them. A
  # request with no credentials comes from Lightning's own page, the only
  # place a sign-in is taken from.
  defp as(ctx, scheme, grants) do
    conn =
      case scheme do
        :none ->
          from_own_page(build_conn())

        "personalAccessToken" ->
          bearer(build_conn(), Lightning.Accounts.generate_api_token(ctx.owner))

        "repoConnection" ->
          bearer(build_conn(), ctx.repo_connection.access_token)

        "serviceAccount" ->
          build_conn() |> with_service_account(grants) |> elem(0)

        "session" ->
          session_conn(build_conn(), ctx.owner)
      end

    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("lightning-api-version", @version)
  end

  defp bearer(conn, token),
    do: put_req_header(conn, "authorization", "Bearer #{token}")

  defp request(conn, verb, path, %{ids: ids}) do
    url =
      Regex.replace(~r/(\w+)\/\{(\w+)\}/, path, fn _, segment, param ->
        "#{segment}/#{ids[record(segment, param)]}"
      end)

    url = url <> query(path, ids)

    if verb in ~w(GET DELETE),
      do: dispatch(conn, @endpoint, verb, url),
      else: dispatch(conn, @endpoint, verb, url, body(path, ids))
  end

  defp record(_segment, "project_id"), do: :project
  defp record(_segment, "workflow_id"), do: :workflow
  defp record("provision", "id"), do: :project

  defp record(segment, "id"),
    do: segment |> String.trim_trailing("s") |> String.to_existing_atom()

  # Lists that a service account may read only within one project, and routes
  # whose query names their record.
  defp query("/api/provision/yaml", ids), do: "?id=#{ids.project}"

  defp query("/api/ai_assistant/sessions", ids),
    do: "?session_type=workflow_template&project_id=#{ids.project}"

  defp query(path, ids)
       when path in ~w(/api/credentials /api/log_lines /api/runs /api/work_orders),
       do: "?project_id=#{ids.project}"

  defp query(_path, _ids), do: ""

  # A repo connection provisions only the project its document names.
  defp body("/api/provision", ids), do: Jason.encode!(%{id: ids.project})
  defp body(_path, _ids), do: "{}"

  defp answer(conn), do: "#{conn.status} with code #{inspect(code(conn))}"

  defp code(conn) do
    case Jason.decode(conn.resp_body) do
      {:ok, %{"code" => code}} -> code
      _other -> nil
    end
  end
end
