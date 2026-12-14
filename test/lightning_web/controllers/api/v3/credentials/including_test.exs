defmodule LightningWeb.API.V3.Credentials.IncludingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.ApiV3CredentialsHelpers

  alias Lightning.Projects.ProjectCredential
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "reading with include" do
    setup [:assign_bearer_for_api]

    test "brings the credential's links and their projects, leaving out those the caller may not see",
         %{conn: conn, user: user} do
      seen = insert(:project, project_users: [%{user: user, role: :viewer}])
      unseen = insert(:project)

      short_of_mfa =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: user, role: :owner}]
        )

      credential = insert(:credential, user: user)

      [seen_link, _unseen_link, _mfa_link] =
        for project <- [seen, unseen, short_of_mfa],
            do: insert_link(credential, project)

      response =
        conn
        |> get(~p"/api/v3/credentials/#{credential}?include=project_credentials")
        |> json_response(200)

      assert response == %{
               "data" =>
                 credential_record(
                   credential,
                   [],
                   links_relationship([seen_link])
                 ),
               "included" => [link_record(seen_link), project_record(seen)],
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/v3/credentials/#{credential.id}"
               }
             }
    end

    test "answers an empty relationship for a credential with no links",
         %{conn: conn, user: user} do
      credential = insert(:credential, user: user)

      response =
        conn
        |> get(~p"/api/v3/credentials/#{credential}?include=project_credentials")
        |> json_response(200)

      assert response == %{
               "data" =>
                 credential_record(credential, [], links_relationship([])),
               "included" => [],
               "links" => %{"self" => self_url(credential)}
             }
    end

    test "leaves out a link to a project scheduled for deletion, and the project",
         %{conn: conn, user: user} do
      live = insert(:project, project_users: [%{user: user, role: :owner}])

      doomed =
        insert(:project,
          scheduled_deletion: DateTime.utc_now(),
          project_users: [%{user: user, role: :owner}]
        )

      credential = insert(:credential, user: user)
      live_link = insert_link(credential, live)
      insert_link(credential, doomed)

      response =
        conn
        |> get(~p"/api/v3/credentials/#{credential}?include=project_credentials")
        |> json_response(200)

      assert response == %{
               "data" =>
                 credential_record(
                   credential,
                   [],
                   links_relationship([live_link])
                 ),
               "included" => [link_record(live_link), project_record(live)],
               "links" => %{"self" => self_url(credential)}
             }
    end

    test "includes a sandbox as v3 gives any project, its env as set or null",
         %{conn: conn, user: user} do
      parent = insert(:project, project_users: [%{user: user, role: :owner}])

      [named, unnamed] =
        for env <- ["staging", nil],
            do:
              insert(:project,
                parent: parent,
                env: env,
                project_users: [%{user: user, role: :owner}]
              )

      credential = insert(:credential, user: user)
      links = [insert_link(credential, named), insert_link(credential, unnamed)]

      response =
        conn
        |> get(~p"/api/v3/credentials/#{credential}?include=project_credentials")
        |> json_response(200)

      assert response == %{
               "data" =>
                 credential_record(credential, [], links_relationship(links)),
               "included" =>
                 Enum.map(links, &link_record/1) ++
                   [project_record(named), project_record(unnamed)],
               "links" => %{"self" => self_url(credential)}
             }

      assert for(
               %{"type" => "projects", "attributes" => attributes} <-
                 response["included"],
               do: attributes["env"]
             ) == ["staging", nil]
    end
  end

  describe "listing with include" do
    setup [:assign_bearer_for_api]

    test "puts each credential's links on it and each project once in included",
         %{conn: conn, user: user} do
      [alpha, beta] =
        for name <- ~w(alpha beta),
            do:
              insert(:project,
                name: name,
                project_users: [%{user: user, role: :editor}]
              )

      first = insert(:credential, user: user, name: "first")
      second = insert(:credential, user: user, name: "second")

      first_links = [insert_link(first, alpha), insert_link(first, beta)]
      second_links = [insert_link(second, alpha)]

      response =
        conn
        |> get(~p"/api/v3/credentials?include=project_credentials")
        |> json_response(200)

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/credentials?include=project_credentials&page=1&page_size=10"

      assert response == %{
               "data" => [
                 credential_record(first, [], links_relationship(first_links)),
                 credential_record(second, [], links_relationship(second_links))
               ],
               "included" =>
                 Enum.map(first_links, &link_record/1) ++
                   [project_record(alpha), project_record(beta)] ++
                   Enum.map(second_links, &link_record/1),
               "meta" => %{
                 "total_entries" => 2,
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

    test "on a project's list, leaves out each credential's links to projects the caller can't see",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :viewer}])
      credential = insert(:credential, user: insert(:user))
      link = insert_link(credential, project)
      insert_link(credential, insert(:project))

      insert_link(
        credential,
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])
      )

      response =
        conn
        |> get(
          ~p"/api/v3/projects/#{project}/credentials?include=project_credentials"
        )
        |> json_response(200)

      page_url =
        "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}/credentials?include=project_credentials&page=1&page_size=10"

      assert response == %{
               "data" => [
                 credential_record(
                   credential,
                   :hidden,
                   links_relationship([link])
                 )
               ],
               "included" => [link_record(link), project_record(project)],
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
  end

  describe "including as the service account" do
    test "brings every link, and no project without projects:write",
         %{conn: conn} do
      {service_account, _account} =
        with_service_account(conn, ["credentials:write"])

      project = insert(:project)
      credential = insert(:credential) |> with_body(%{name: "main"})
      link = insert_link(credential, project)

      response =
        service_account
        |> get(~p"/api/v3/credentials/#{credential}?include=project_credentials")
        |> json_response(200)

      assert response == %{
               "data" =>
                 credential_record(
                   credential,
                   ["main"],
                   links_relationship([link])
                 ),
               "included" => [link_record(link)],
               "links" => %{"self" => self_url(credential)}
             }
    end
  end

  defp self_url(credential),
    do: "#{LightningWeb.Endpoint.url()}/api/v3/credentials/#{credential.id}"

  # Inserted apart, a second apart, so links come oldest first.
  defp insert_link(credential, project) do
    count = Repo.aggregate(ProjectCredential, :count)

    insert(:project_credential,
      credential: credential,
      project: project,
      inserted_at: DateTime.add(~U[2026-01-01 00:00:00.000000Z], count, :second)
    )
    |> then(&Repo.get!(ProjectCredential, &1.id))
  end
end
