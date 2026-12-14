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
      [_charlie, _alpha, bravo] =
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

      assert response == %{
               "data" => [
                 credential_record(bravo, [], links_relationship([]))
               ],
               "included" => [],
               "meta" => %{
                 "total_entries" => 3,
                 "total_pages" => 3,
                 "page_number" => 2,
                 "page_size" => 1
               },
               "links" => %{
                 "self" => link.(2),
                 "first" => link.(1),
                 "last" => link.(3),
                 "next" => link.(3),
                 "prev" => link.(1)
               }
             }
    end

    test "ignores a project_id query, as it ignores any parameter it doesn't read, and lists the caller's own",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      mine = insert(:credential, user: user)

      insert(:credential,
        user: insert(:user),
        project_credentials: [%{project_id: project.id}]
      )

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/credentials?page=1&page_size=10"

      for project_id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        response =
          conn
          |> get(~p"/api/v3/credentials?#{[project_id: project_id]}")
          |> json_response(200)

        assert response == %{
                 "data" => [credential_record(mine, [])],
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
               },
               project_id
      end
    end

    test "costs the same number of queries for one credential as for several, with every include",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])

      add_credential = fn name ->
        insert(:credential,
          user: user,
          name: name,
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
        |> get(~p"/api/v3/credentials?include=project_credentials&page_size=10")
        |> json_response(200)
      end

      first = add_credential.("a")
      {_response, one_credential} = count_queries(list)

      credentials = [first | Enum.map(~w(b c d), add_credential)]
      links = Enum.map(credentials, &link_between(&1, project))

      expected =
        single_page(
          "/api/v3/credentials",
          Enum.zip_with(credentials, links, fn credential, link ->
            credential_record(
              credential,
              ["main", "staging"],
              links_relationship([link])
            )
          end),
          for(link <- links, do: link_record(link))
          |> List.insert_at(1, project_record(project)),
          "project_credentials"
        )

      assert count_queries(list) == {expected, one_credential}
    end

    test "never answers a secret value, an OAuth token or a client secret",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      {raw, oauth} = credentials_with_secrets(user, project)

      [raw_link, oauth_link] =
        for c <- [raw, oauth], do: link_between(c, project)

      conn = get(conn, ~p"/api/v3/credentials?include=project_credentials")

      assert json_response(conn, 200) ==
               single_page(
                 "/api/v3/credentials",
                 [
                   credential_record(
                     raw,
                     ["main", "staging"],
                     links_relationship([raw_link])
                   ),
                   credential_record(
                     oauth,
                     ["main"],
                     links_relationship([oauth_link])
                   )
                 ],
                 [
                   link_record(raw_link),
                   project_record(project),
                   link_record(oauth_link)
                 ],
                 "project_credentials"
               )

      for secret <- secrets(),
          do: refute(conn.resp_body =~ secret, "#{secret} was rendered")
    end
  end

  describe "listing a project's" do
    test "answers every credential linked to the project, whoever owns it, and no other, without the environments of one the caller doesn't own",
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
               "data" => [credential_record(someone_elses, :hidden)],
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
      {raw, oauth} = credentials_with_secrets(insert(:user), project)

      [raw_link, oauth_link] =
        for c <- [raw, oauth], do: link_between(c, project)

      conn =
        get(
          conn,
          ~p"/api/v3/projects/#{project}/credentials?include=project_credentials"
        )

      assert json_response(conn, 200) ==
               single_page(
                 "/api/v3/projects/#{project.id}/credentials",
                 [
                   credential_record(
                     raw,
                     :hidden,
                     links_relationship([raw_link])
                   ),
                   credential_record(
                     oauth,
                     :hidden,
                     links_relationship([oauth_link])
                   )
                 ],
                 [
                   link_record(raw_link),
                   project_record(project),
                   link_record(oauth_link)
                 ],
                 "project_credentials"
               )

      for secret <- secrets(),
          do: refute(conn.resp_body =~ secret, "#{secret} was rendered")
    end

    test "answers the page and page size asked for, with links to the others",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :viewer}])

      [_alpha, bravo, _charlie] =
        for name <- ~w(alpha bravo charlie),
            do:
              insert(:credential,
                name: name,
                user: insert(:user),
                project_credentials: [%{project_id: project.id}]
              )

      link = fn page ->
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/credentials?page=#{page}&page_size=1"
      end

      assert conn
             |> get(
               ~p"/api/v3/projects/#{project}/credentials?#{[page: "2", page_size: "1"]}"
             )
             |> json_response(200) == %{
               "data" => [credential_record(bravo, :hidden)],
               "included" => [],
               "meta" => %{
                 "total_entries" => 3,
                 "total_pages" => 3,
                 "page_number" => 2,
                 "page_size" => 1
               },
               "links" => %{
                 "self" => link.(2),
                 "first" => link.(1),
                 "last" => link.(3),
                 "next" => link.(3),
                 "prev" => link.(1)
               }
             }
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

      add_credential = fn name ->
        insert(:credential,
          user: insert(:user),
          name: name,
          oauth_client: build(:oauth_client),
          project_credentials: [
            %{project_id: project.id},
            %{project_id: insert(:project).id}
          ]
        )
        |> with_body(%{name: "main"})
      end

      list = fn ->
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/credentials?include=project_credentials&page_size=10"
        )
        |> json_response(200)
      end

      first = add_credential.("a")
      {_response, one_credential} = count_queries(list)

      credentials = [first | Enum.map(~w(b c d), add_credential)]
      links = Enum.map(credentials, &link_between(&1, project))

      expected =
        single_page(
          "/api/v3/projects/#{project.id}/credentials",
          Enum.zip_with(credentials, links, fn credential, link ->
            credential_record(credential, :hidden, links_relationship([link]))
          end),
          for(link <- links, do: link_record(link))
          |> List.insert_at(1, project_record(project)),
          "project_credentials"
        )

      assert count_queries(list) == {expected, one_credential}
    end
  end

  describe "who lists a project's, and what each sees" do
    test "a member of any role and support staff where allowed get every linked credential without its environments; the service account with them",
         %{conn: conn} do
      %{project: project, credential: credential, project_readers: readers} =
        credential_readers(conn)

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/credentials?page=1&page_size=10"

      for {who, caller, sees_environments?} <- readers do
        environments =
          if sees_environments?, do: ["main", "sandbox-x"], else: :hidden

        assert caller
               |> get(~p"/api/v3/projects/#{project}/credentials")
               |> json_response(200) == %{
                 "data" => [credential_record(credential, environments)],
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
               },
               "#{who} got another answer"
      end
    end
  end

  describe "listing with bodies that can't be decrypted" do
    test "answers as ever, since no body is loaded", %{conn: conn, user: user} do
      credential = insert(:credential, user: user) |> with_body(%{name: "main"})

      Lightning.Repo.query!(
        "UPDATE credential_bodies SET body = 'not ciphertext'::bytea WHERE credential_id = $1",
        [Ecto.UUID.dump!(credential.id)]
      )

      assert conn |> get(~p"/api/v3/credentials") |> json_response(200) ==
               single_page(
                 "/api/v3/credentials",
                 [credential_record(credential, ["main"])],
                 []
               )
    end
  end
end
