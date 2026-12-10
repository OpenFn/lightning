defmodule LightningWeb.API.V3.RepoConnections.WhoMayReachItTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.GithubHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Mox

  alias Lightning.Repo
  alias Lightning.ServiceAccount.AccessToken
  alias Lightning.VersionControl.ProjectRepoConnection

  setup :verify_on_exit!

  setup %{conn: conn} do
    stub_github()
    {:ok, conn: put_req_header(conn, "content-type", "application/json")}
  end

  @document connection_document(%{
              "github_installation_id" => "1234",
              "repo" => "openfn/other",
              "branch" => "dev"
            })

  defp reach(conn, :get, id), do: get(conn, repo_connection_url(id))
  defp reach(conn, :put, id), do: put(conn, repo_connection_url(id), @document)
  defp reach(conn, :delete, id), do: delete(conn, repo_connection_url(id))

  defp reach(conn, :sync, id),
    do: post(conn, repo_connection_url(id) <> "/syncs", %{})

  defp connected(attrs \\ []) do
    project = insert(:project, attrs)
    insert(:project_repo_connection, project: project)
    project
  end

  describe "who may reach it" do
    test "a caller refused on a project gets the same 403 for it, an unknown id and a malformed one, and nothing changes",
         %{conn: conn} do
      [viewer, editor, stranger, short_of_mfa] = insert_list(4, :user)
      superuser = insert(:user, role: :superuser)

      project =
        connected(
          project_users: [
            %{user: viewer, role: :viewer},
            %{user: editor, role: :editor}
          ]
        )

      mfa_project =
        connected(
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :owner}]
        )

      three = &[&1, Ecto.UUID.generate(), "not-a-uuid"]

      refused =
        for(
          {user, verbs} <- [
            {viewer, [:put, :delete, :sync]},
            {editor, [:put, :delete]}
          ],
          verb <- verbs,
          id <- three.(project.id),
          do: {user, verb, id}
        ) ++
          for(
            verb <- [:get, :put, :delete, :sync],
            {user, ids} <- [
              {stranger, three.(project.id)},
              {short_of_mfa, three.(mfa_project.id)},
              {superuser, [project.id]}
            ],
            id <- ids,
            do: {user, verb, id}
          )

      for {user, verb, id} <- refused do
        conn
        |> assign_bearer(user)
        |> reach(verb, id)
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.aggregate(ProjectRepoConnection, :count) == 2
      assert github_calls() == []
    end

    test "to a superuser, an unknown project is 404 and a malformed id is 400",
         %{conn: conn} do
      superuser = insert(:user, role: :superuser)
      conn = assign_bearer(conn, superuser)

      for verb <- [:get, :put, :delete, :sync] do
        conn
        |> reach(verb, Ecto.UUID.generate())
        |> assert_problem(404, :not_found, [])

        conn
        |> reach(verb, "not-a-uuid")
        |> assert_problem(400, :invalid_parameter, [
          %{
            "path" => "project_id",
            "code" => "type",
            "detail" => "is not a UUID"
          }
        ])
      end
    end

    test "a project scheduled for deletion is 409 to its members",
         %{conn: conn} do
      owner = insert(:user)

      project =
        connected(
          scheduled_deletion: DateTime.utc_now() |> DateTime.add(3600),
          project_users: [%{user: owner, role: :owner}]
        )

      for verb <- [:get, :put, :delete, :sync] do
        conn
        |> assign_bearer(owner)
        |> reach(verb, project.id)
        |> assert_problem(409, :scheduled_for_deletion, [])
      end
    end
  end

  describe "the service account" do
    setup do
      {account, _key} = service_account_with_key()
      Mox.stub(Lightning.MockConfig, :service_account, fn -> account end)
      %{account: account}
    end

    test "needs projects:write on every route", %{conn: conn, account: account} do
      project = connected()
      conn = assign_bearer(conn, AccessToken.issue(account, ["users:write"]))

      for verb <- [:get, :put, :delete, :sync] do
        conn
        |> reach(verb, project.id)
        |> assert_problem(403, :insufficient_scope, [])
      end
    end

    test "may read and sync, but not connect or disconnect, which write as a person",
         %{conn: conn, account: account} do
      project = connected()
      conn = assign_bearer(conn, AccessToken.issue(account, ["projects:write"]))

      assert json_response(reach(conn, :get, project.id), 200)
      assert response(reach(conn, :sync, project.id), 202) == ""

      for verb <- [:put, :delete] do
        conn |> reach(verb, project.id) |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
