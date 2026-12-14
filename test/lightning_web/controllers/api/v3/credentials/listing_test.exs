defmodule LightningWeb.API.V3.Credentials.ListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.QueryCountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiV3CredentialsHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "listing the caller's own" do
    test "answers the credentials the caller owns by name, each with its environments and no relationships",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      {raw, oauth} = credentials_with_secrets(user, project)
      bare = insert(:credential, user: user, name: "zulu")
      insert(:credential, name: "someone else's")

      response = conn |> get(~p"/api/v3/credentials") |> json_response(200)

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/credentials?page=1&page_size=10"

      assert response == %{
               "data" => [
                 credential_record(raw, ["main", "staging"]),
                 credential_record(oauth, ["main"]),
                 credential_record(bare, [])
               ],
               "included" => [],
               "meta" => %{
                 "total_entries" => 3,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 10
               },
               "links" => %{
                 "self" => page_url,
                 "first" => page_url,
                 "last" => page_url,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end

    test "page links keep include and the page, and drop what the route doesn't read",
         %{conn: conn, user: user} do
      for name <- ~w(charlie alpha bravo),
          do: insert(:credential, user: user, name: name)

      response =
        conn
        |> get(
          ~p"/api/v3/credentials?#{[include: "project_credentials", search: "a", page: "2", page_size: "1"]}"
        )
        |> json_response(200)

      link = fn page ->
        "#{LightningWeb.Endpoint.url()}/api/v3/credentials?" <>
          "include=project_credentials&page=#{page}&page_size=1"
      end

      assert Enum.map(response["data"], & &1["attributes"]["name"]) == ["bravo"]

      assert response["links"] == %{
               "self" => link.(2),
               "first" => link.(1),
               "last" => link.(3),
               "next" => link.(3),
               "prev" => link.(1)
             }
    end

    test "never answers a secret value, an OAuth token or a client secret",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      credentials_with_secrets(user, project)

      conn = get(conn, ~p"/api/v3/credentials?include=project_credentials")

      assert %{"data" => [_, _]} = json_response(conn, 200)

      for secret <- secrets(),
          do: refute(conn.resp_body =~ secret, "#{secret} was rendered")
    end
  end

  describe "listing a project's" do
    test "answers every credential linked to the project, whoever owns it, and no other",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :viewer}])

      someone_elses =
        insert(:credential,
          name: "alpha",
          user: insert(:user),
          project_credentials: [%{project_id: project.id}]
        )
        |> with_body(%{name: "production", body: %{"key" => "value"}})

      insert(:credential, user: user, name: "not linked")

      response =
        conn
        |> get(~p"/api/v3/projects/#{project}/credentials")
        |> json_response(200)

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/credentials?page=1&page_size=10"

      assert response == %{
               "data" => [credential_record(someone_elses, ["production"])],
               "included" => [],
               "meta" => %{
                 "total_entries" => 1,
                 "total_pages" => 1,
                 "page_number" => 1,
                 "page_size" => 10
               },
               "links" => %{
                 "self" => page_url,
                 "first" => page_url,
                 "last" => page_url,
                 "next" => nil,
                 "prev" => nil
               }
             }
    end

    test "never answers a secret value, an OAuth token or a client secret",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :viewer}])
      credentials_with_secrets(insert(:user), project)

      conn =
        get(
          conn,
          ~p"/api/v3/projects/#{project}/credentials?include=project_credentials"
        )

      assert %{"data" => [_, _]} = json_response(conn, 200)

      for secret <- secrets(),
          do: refute(conn.resp_body =~ secret, "#{secret} was rendered")
    end

    test "refuses an include the route doesn't offer, once the caller may list",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :viewer}])

      conn
      |> get(~p"/api/v3/projects/#{project}/credentials?include=owner")
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "include",
          "code" => "invalid_include",
          "detail" => "can't include owner; use project_credentials"
        }
      ])
    end

    test "costs the same number of queries for one credential as for several, with every include",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :viewer}])

      add_credential = fn ->
        insert(:credential,
          user: insert(:user),
          oauth_client: build(:oauth_client),
          project_credentials: [
            %{project_id: project.id},
            %{project_id: insert(:project).id}
          ]
        )
        |> with_body(%{name: "main"})
        |> with_body(%{name: "staging"})
      end

      list = fn ->
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/credentials?include=project_credentials&page_size=100"
        )
        |> json_response(200)
      end

      add_credential.()
      {_response, one_credential} = count_queries(list)

      for _ <- 1..3, do: add_credential.()
      assert {%{"data" => [_, _, _, _]}, ^one_credential} = count_queries(list)
    end
  end
end
