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

      assert %{
               "data" => %{"relationships" => relationships},
               "included" => []
             } =
               conn
               |> get(
                 ~p"/api/v3/credentials/#{credential}?include=project_credentials"
               )
               |> json_response(200)

      assert relationships == %{"project_credentials" => %{"data" => []}}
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

      assert response["data"] == [
               credential_record(first, [], links_relationship(first_links)),
               credential_record(second, [], links_relationship(second_links))
             ]

      assert response["included"] ==
               Enum.map(first_links, &link_record/1) ++
                 [project_record(alpha), project_record(beta)] ++
                 Enum.map(second_links, &link_record/1)
    end
  end

  describe "including as the service account" do
    test "brings every link, and no project without projects:write",
         %{conn: conn} do
      {service_account, _account} =
        with_service_account(conn, ["credentials:write"])

      project = insert(:project)
      credential = insert(:credential)
      link = insert_link(credential, project)

      response =
        service_account
        |> get(~p"/api/v3/credentials/#{credential}?include=project_credentials")
        |> json_response(200)

      assert response["data"]["relationships"] == links_relationship([link])
      assert response["included"] == [link_record(link)]
    end
  end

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
