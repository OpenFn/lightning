defmodule LightningWeb.API.V3.Credentials.EnvironmentsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.ApiCredentialsHelpers, only: [with_pat: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    owner = insert(:user)
    others = for role <- [:viewer, :editor, :admin], do: {role, insert(:user)}
    support = insert(:user, support_user: true)

    project =
      insert(:project,
        allow_support_access: true,
        project_users: [
          %{user: owner, role: :owner}
          | for({role, user} <- others, do: %{user: user, role: role})
        ]
      )

    credential =
      insert(:credential,
        user: owner,
        project_credentials: [%{project_id: project.id}]
      )
      |> with_body(%{name: "main"})
      |> with_body(%{name: "sandbox-x"})

    {service_account, _account} =
      with_service_account(conn, ["credentials:write"])

    %{
      project: project,
      credential: credential,
      seeing: [owner: with_pat(conn, owner), service_account: service_account],
      not_seeing:
        for({role, user} <- others, do: {role, with_pat(conn, user)}) ++
          [support: with_pat(conn, support)]
    }
  end

  describe "who sees a credential's environments" do
    test "its owner and the service account, reading it or listing the project's",
         context do
      for {who, caller} <- context.seeing,
          data <- answers(caller, context) do
        assert data["attributes"]["environments"] == ["main", "sandbox-x"],
               "#{who} didn't see the environments"
      end
    end

    test "nobody else who may see the credential: the attribute is left out, not empty",
         context do
      for {who, caller} <- context.not_seeing,
          data <- answers(caller, context) do
        assert data["id"] == context.credential.id

        refute Map.has_key?(data["attributes"], "environments"),
               "#{who} saw the environments"
      end
    end
  end

  defp answers(caller, %{credential: credential, project: project}) do
    shown =
      caller
      |> get(~p"/api/v3/credentials/#{credential}")
      |> json_response(200)

    listed =
      caller
      |> get(~p"/api/v3/projects/#{project}/credentials")
      |> json_response(200)

    [shown["data"] | listed["data"]]
  end
end
