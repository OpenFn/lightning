defmodule LightningWeb.API.Projects.ReplacingSettingsTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.SpecHelpers

  alias Lightning.Auditing.Audit
  alias Lightning.Projects.Events
  alias Lightning.Projects.Events.SupportAccessUpdated

  @moduletag api_version: "2026-12-01"

  @stored %{
    "name" => "clinic",
    "description" => "intake",
    "concurrency" => 2,
    "retention_policy" => "retain_all",
    "history_retention_period" => 90,
    "dataclip_retention_period" => 30,
    "allow_support_access" => false
  }

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        name: "clinic",
        env: "main",
        description: "intake",
        concurrency: 2,
        retention_policy: :retain_all,
        history_retention_period: 90,
        dataclip_retention_period: 30,
        allow_support_access: false,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: insert(:user), role: :editor}
        ]
      )

    :ok = Events.subscribe(project.id)
    {conn, account} = with_service_account(conn, ["projects:write"])

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      account: account,
      owner: owner,
      admin: admin,
      project: project
    }
  end

  defp replace(conn, project, attributes) do
    conn = put_project_attributes(conn, project.id, attributes)
    assert_spec_response(conn, conn.status)
    conn
  end

  defp stored(project) do
    project
    |> Repo.reload!()
    |> Map.take([
      :name,
      :description,
      :concurrency,
      :retention_policy,
      :history_retention_period,
      :dataclip_retention_period,
      :allow_support_access
    ])
  end

  defp audit_events(project),
    do:
      Repo.all(
        from a in Audit,
          where: a.item_id == ^project.id,
          order_by: a.event,
          select: {a.event, a.actor_id}
      )

  defp emailed do
    {:messages, messages} = Process.info(self(), :messages)

    Enum.sort(for {:email, %{to: [{_name, address}]}} <- messages, do: address)
  end

  describe "replacing every setting" do
    test "sets each one sent, its retention and support access included, and answers the project as reading it does",
         %{conn: conn, account: account, project: %{id: project_id} = project} do
      body =
        conn
        |> replace(project, %{
          "name" => "clinic-two",
          "description" => nil,
          "concurrency" => nil,
          "retention_policy" => "retain_with_errors",
          "history_retention_period" => 30,
          "dataclip_retention_period" => 7,
          "allow_support_access" => true
        })
        |> json_response(200)

      assert stored(project) == %{
               name: "clinic-two",
               description: nil,
               concurrency: nil,
               retention_policy: :retain_with_errors,
               history_retention_period: 30,
               dataclip_retention_period: 7,
               allow_support_access: true
             }

      assert body ==
               conn
               |> put_req_header("lightning-api-version", "2026-12-01")
               |> get(~p"/api/projects/#{project}")
               |> json_response(200)

      assert_received %SupportAccessUpdated{
        project_id: ^project_id,
        allowed: true
      }

      assert audit_events(project) ==
               Enum.map(
                 ~w(allow_support_access_updated dataclip_retention_period_updated description_updated history_retention_period_updated name_updated),
                 &{&1, account.uuid}
               )
    end

    test "a changed retention period emails the project's owner and admins",
         %{conn: conn, owner: owner, admin: admin, project: project} do
      conn
      |> replace(project, Map.put(@stored, "history_retention_period", 180))
      |> json_response(200)

      assert emailed() == Enum.sort([owner.email, admin.email])
    end

    test "sending the project as it is writes nothing, records nothing, emails nobody and tells nobody",
         %{conn: conn, project: project} do
      before = Repo.reload!(project)

      conn |> replace(project, @stored) |> json_response(200)

      assert Repo.reload!(project) == before
      assert audit_events(project) == []
      assert emailed() == []
      refute_received %SupportAccessUpdated{}
    end

    test "erase_all clears the dataclip period, whatever was sent for it",
         %{conn: conn, project: project} do
      conn
      |> replace(project, Map.put(@stored, "retention_policy", "erase_all"))
      |> json_response(200)

      assert %{retention_policy: :erase_all, dataclip_retention_period: nil} =
               stored(project)
    end

    test "creates a project with the settings sent", %{conn: conn} do
      id = Ecto.UUID.generate()

      conn
      |> put_project_attributes(
        id,
        Map.merge(@stored, %{
          "name" => "new-clinic",
          "retention_policy" => "erase_all",
          "allow_support_access" => true,
          "members" => [%{"email" => insert(:user).email, "role" => "owner"}]
        })
      )
      |> assert_spec_response(201)

      assert stored(%Lightning.Projects.Project{id: id}) == %{
               name: "new-clinic",
               description: "intake",
               concurrency: 2,
               retention_policy: :erase_all,
               history_retention_period: 90,
               dataclip_retention_period: nil,
               allow_support_access: true
             }
    end
  end

  describe "refusals" do
    test "a body that leaves out a setting, as one with only a name and a description does, is 422 with a required entry for each, and changes nothing",
         %{conn: conn, project: project} do
      required =
        &%{
          "pointer" => "#/data/attributes/#{&1}",
          "code" => "required",
          "detail" => "can't be blank"
        }

      for {attributes, missing} <- [
            {%{"name" => "clinic", "description" => "new"},
             ~w(concurrency retention_policy history_retention_period dataclip_retention_period allow_support_access)},
            {%{},
             ~w(name description concurrency retention_policy history_retention_period dataclip_retention_period allow_support_access)}
          ] do
        conn
        |> replace(project, attributes)
        |> assert_problem(422, :invalid, Enum.map(missing, required))
      end

      assert stored(project).description == "intake"
    end

    test "null is a value only where it clears one", %{
      conn: conn,
      project: project
    } do
      conn
      |> replace(
        project,
        Map.merge(@stored, %{
          "name" => nil,
          "retention_policy" => nil,
          "allow_support_access" => nil
        })
      )
      |> assert_problem(
        422,
        :invalid,
        for key <- ~w(name retention_policy allow_support_access) do
          %{
            "pointer" => "#/data/attributes/#{key}",
            "code" => "required",
            "detail" => "can't be blank"
          }
        end
      )

      assert stored(project).name == "clinic"
    end

    test "refuses a concurrency below 1 or above what the column holds",
         %{conn: conn, project: project} do
      for {concurrency, detail} <- [
            {0, "must be greater than or equal to 1"},
            {2_147_483_648, "must be less than or equal to 2147483647"}
          ] do
        conn
        |> replace(project, Map.put(@stored, "concurrency", concurrency))
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/data/attributes/concurrency",
            "code" => "out_of_range",
            "detail" => detail
          }
        ])
      end

      assert stored(project).concurrency == 2
    end

    test "takes neither a colour nor the MFA requirement", %{
      conn: conn,
      project: project
    } do
      conn
      |> replace(
        project,
        Map.merge(@stored, %{"color" => "#ffffff", "requires_mfa" => true})
      )
      |> assert_problem(
        422,
        :invalid,
        for key <- ~w(color requires_mfa) do
          %{
            "pointer" => "#/data/attributes/#{key}",
            "code" => "unknown_key",
            "detail" => "is not accepted"
          }
        end
      )

      assert %{color: nil, requires_mfa: false} = Repo.reload!(project)
    end
  end
end
