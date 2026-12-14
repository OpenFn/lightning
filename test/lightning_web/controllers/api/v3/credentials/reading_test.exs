defmodule LightningWeb.API.V3.Credentials.ReadingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiV3CredentialsHelpers

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api]

  describe "who reads it, and what each sees" do
    test "its owner and the service account get it with its environments; a member of any role in a linked project and support staff where allowed get it without them",
         %{conn: conn} do
      %{credential: credential, owner: owner, project_readers: readers} =
        credential_readers(conn)

      for {who, caller, sees_environments?} <- [
            {:owner, elem(owner, 0), true} | readers
          ] do
        response =
          caller
          |> get(~p"/api/v3/credentials/#{credential}")
          |> json_response(200)

        environments =
          if sees_environments?, do: ["main", "sandbox-x"], else: :hidden

        assert response == %{
                 "data" => credential_record(credential, environments),
                 "included" => [],
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/v3/credentials/#{credential.id}"
                 }
               },
               "#{who} got another answer"
      end
    end
  end

  describe "reading" do
    test "answers the credential with the names of its environments and its OAuth client, linked to itself",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      {_raw, oauth} = credentials_with_secrets(user, project)
      oauth |> with_body(%{name: "staging", body: %{"access_token" => "x"}})

      response =
        conn |> get(~p"/api/v3/credentials/#{oauth}") |> json_response(200)

      assert response == %{
               "data" => credential_record(oauth, ["main", "staging"]),
               "included" => [],
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/v3/credentials/#{oauth.id}"
               }
             }
    end

    test "never answers a secret value, an OAuth token or a client secret",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      {raw, oauth} = credentials_with_secrets(user, project)

      for {credential, environments} <- [
            {raw, ["main", "staging"]},
            {oauth, ["main"]}
          ] do
        conn =
          get(
            conn,
            ~p"/api/v3/credentials/#{credential}?include=project_credentials"
          )

        link = link_between(credential, project)

        assert json_response(conn, 200) == %{
                 "data" =>
                   credential_record(
                     credential,
                     environments,
                     links_relationship([link])
                   ),
                 "included" => [link_record(link), project_record(project)],
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/v3/credentials/#{credential.id}"
                 }
               }

        for secret <- secrets(),
            do: refute(conn.resp_body =~ secret, "#{secret} was rendered")
      end
    end

    test "refuses an include the route doesn't offer to a caller who may read it, and only then",
         %{conn: conn, user: user} do
      mine = insert(:credential, user: user)
      not_mine = insert(:credential)

      conn
      |> get(~p"/api/v3/credentials/#{mine}?include=projects")
      |> assert_problem(400, :invalid_parameter, [
        %{
          "parameter" => "include",
          "code" => "invalid_include",
          "detail" => "can't include projects; use project_credentials"
        }
      ])

      conn
      |> get(~p"/api/v3/credentials/#{not_mine}?include=projects")
      |> assert_problem(403, :forbidden, [])
    end
  end
end
