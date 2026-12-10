defmodule LightningWeb.API.Projects.SettingsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    user = insert(:user)
    token = Lightning.Accounts.generate_api_token(user)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")

    {:ok, conn: conn, user: user}
  end

  defp project_with(user, role, attrs \\ []) do
    insert(:project, [project_users: [%{user: user, role: role}]] ++ attrs)
  end

  defp code(conn, status), do: json_response(conn, status)["code"]

  describe "PUT /api/projects/:id/data_retention" do
    test "an admin sets separate periods for history and data", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :admin)

      body =
        conn
        |> put(~p"/api/projects/#{project}/data_retention", %{
          retention_policy: "retain_all",
          history_retention_period: 90,
          dataclip_retention_period: 30
        })
        |> json_response(200)

      assert body["data"]["id"] == project.id
      project = Repo.reload!(project)
      assert project.history_retention_period == 90
      assert project.dataclip_retention_period == 30
    end

    test "erase_all keeps no input or output data", %{conn: conn, user: user} do
      project =
        project_with(user, :owner,
          history_retention_period: 90,
          dataclip_retention_period: 30
        )

      conn
      |> put(~p"/api/projects/#{project}/data_retention", %{
        retention_policy: "erase_all",
        history_retention_period: 90,
        dataclip_retention_period: 30
      })
      |> json_response(200)

      project = Repo.reload!(project)
      assert project.retention_policy == :erase_all
      assert project.dataclip_retention_period == nil
    end

    test "a data period longer than history is out_of_range", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :admin)

      body =
        conn
        |> put(~p"/api/projects/#{project}/data_retention", %{
          retention_policy: "retain_all",
          history_retention_period: 30,
          dataclip_retention_period: 90
        })
        |> json_response(422)

      assert %{"code" => "invalid", "errors" => [entry]} = body
      assert entry["code"] == "out_of_range"
      assert entry["pointer"] == "#/dataclip_retention_period"
    end

    test "a period the plan doesn't offer, a missing policy and an unknown key answer together",
         %{conn: conn, user: user} do
      project = project_with(user, :admin)

      body =
        conn
        |> put(~p"/api/projects/#{project}/data_retention", %{
          history_retention_period: 8,
          colour: "red"
        })
        |> json_response(422)

      codes =
        body["errors"] |> Enum.map(&{&1["pointer"], &1["code"]}) |> Enum.sort()

      assert codes == [
               {"#/colour", "unknown_key"},
               {"#/history_retention_period", "not_allowed"},
               {"#/retention_policy", "required"}
             ]
    end

    test "an editor is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :editor)

      conn = put(conn, ~p"/api/projects/#{project}/data_retention", %{})
      assert code(conn, 403) == "forbidden"
    end
  end

  describe "PUT /api/projects/:id/mfa_requirement" do
    test "an admin turns it on, and a member without MFA is then kept out",
         %{conn: conn, user: user} do
      project = project_with(user, :admin)
      other = insert(:user)
      insert(:project_user, project: project, user: other, role: :viewer)

      conn
      |> put(~p"/api/projects/#{project}/mfa_requirement", %{requires_mfa: true})
      |> json_response(200)

      assert Repo.reload!(project).requires_mfa

      other_token = Lightning.Accounts.generate_api_token(other)

      refused =
        build_conn()
        |> put_req_header("authorization", "Bearer #{other_token}")
        |> get(~p"/api/projects/#{project}")

      assert code(refused, 403) == "forbidden"
    end

    test "can't be changed in a sandbox", %{conn: conn, user: user} do
      parent = project_with(user, :owner)
      sandbox = project_with(user, :owner, parent: parent)

      body =
        conn
        |> put(~p"/api/projects/#{sandbox}/mfa_requirement", %{
          requires_mfa: true
        })
        |> json_response(422)

      assert [%{"code" => "not_allowed", "pointer" => "#/requires_mfa"}] =
               body["errors"]

      refute Repo.reload!(sandbox).requires_mfa
    end

    test "a missing or non-boolean value is invalid", %{conn: conn, user: user} do
      project = project_with(user, :admin)

      conn = put(conn, ~p"/api/projects/#{project}/mfa_requirement", %{})
      assert [%{"code" => "required"}] = json_response(conn, 422)["errors"]
    end

    test "a viewer is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :viewer)

      conn =
        put(conn, ~p"/api/projects/#{project}/mfa_requirement", %{
          requires_mfa: true
        })

      assert code(conn, 403) == "forbidden"
    end
  end

  describe "PUT /api/projects/:id/support_access" do
    test "an admin allows it, and a sandbox keeps its own setting", %{
      conn: conn,
      user: user
    } do
      parent = project_with(user, :owner)
      sandbox = project_with(user, :admin, parent: parent)

      conn
      |> put(~p"/api/projects/#{sandbox}/support_access", %{
        allow_support_access: true
      })
      |> json_response(200)

      assert Repo.reload!(sandbox).allow_support_access
      refute Repo.reload!(parent).allow_support_access
    end

    test "an editor is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :editor)

      conn =
        put(conn, ~p"/api/projects/#{project}/support_access", %{
          allow_support_access: true
        })

      assert code(conn, 403) == "forbidden"
    end
  end

  describe "PUT /api/projects/:id with concurrency" do
    test "an admin sets the run concurrency", %{conn: conn, user: user} do
      project = project_with(user, :admin)

      conn
      |> put(~p"/api/projects/#{project}", %{name: project.name, concurrency: 1})
      |> json_response(200)

      assert Repo.reload!(project).concurrency == 1
    end

    test "leaving it out keeps it, and null clears it", %{conn: conn, user: user} do
      project = project_with(user, :admin, concurrency: 3)

      conn
      |> put(~p"/api/projects/#{project}", %{name: project.name})
      |> json_response(200)

      assert Repo.reload!(project).concurrency == 3

      conn
      |> put(~p"/api/projects/#{project}", %{
        name: project.name,
        concurrency: nil
      })
      |> json_response(200)

      assert Repo.reload!(project).concurrency == nil
    end

    test "zero is out_of_range", %{conn: conn, user: user} do
      project = project_with(user, :admin)

      conn =
        put(conn, ~p"/api/projects/#{project}", %{
          name: project.name,
          concurrency: 0
        })

      assert [%{"code" => "out_of_range", "pointer" => "#/concurrency"}] =
               json_response(conn, 422)["errors"]
    end

    test "an editor is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :editor)

      conn =
        put(conn, ~p"/api/projects/#{project}", %{
          name: project.name,
          concurrency: 1
        })

      assert code(conn, 403) == "forbidden"
    end
  end

  describe "PUT /api/projects/:project_id/members/:user_id/notifications" do
    test "a viewer sets their own alert and digest", %{conn: conn, user: user} do
      project = project_with(user, :viewer)

      body =
        conn
        |> put(
          ~p"/api/projects/#{project}/members/#{user.id}/notifications",
          %{failure_alert: true, digest: "weekly"}
        )
        |> json_response(200)

      assert %{
               "type" => "project_members",
               "id" => id,
               "attributes" => %{"failure_alert" => true, "digest" => "weekly"}
             } = body["data"]

      assert id == user.id

      project_user = Projects.get_project_user(project, user)
      assert project_user.failure_alert
      assert project_user.digest == :weekly
    end

    test "an owner can't change another member's setting", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :owner)
      other = insert(:user)
      insert(:project_user, project: project, user: other, role: :viewer)

      conn =
        put(
          conn,
          ~p"/api/projects/#{project}/members/#{other.id}/notifications",
          %{failure_alert: true, digest: "daily"}
        )

      assert code(conn, 403) == "forbidden"
      assert Projects.get_project_user(project, other).digest == :never
    end

    test "an unknown digest is not_allowed", %{conn: conn, user: user} do
      project = project_with(user, :viewer)

      conn =
        put(
          conn,
          ~p"/api/projects/#{project}/members/#{user.id}/notifications",
          %{failure_alert: true, digest: "hourly"}
        )

      assert [%{"pointer" => "#/digest"}] = json_response(conn, 422)["errors"]
    end

    test "a non-member is forbidden", %{conn: conn, user: user} do
      project = insert(:project)

      conn =
        put(
          conn,
          ~p"/api/projects/#{project}/members/#{user.id}/notifications",
          %{failure_alert: true, digest: "daily"}
        )

      assert code(conn, 403) == "forbidden"
    end

    test "the service account is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :viewer)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn =
        put(
          conn,
          ~p"/api/projects/#{project}/members/#{user.id}/notifications",
          %{failure_alert: true, digest: "daily"}
        )

      assert code(conn, 403) == "forbidden"
    end
  end

  describe "DELETE /api/projects/:id" do
    test "the owner schedules deletion; triggers stop and members are emailed",
         %{conn: conn, user: user} do
      project = project_with(user, :owner)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow, enabled: true)

      conn |> delete(~p"/api/projects/#{project}") |> response(204)

      assert Repo.reload!(project).scheduled_deletion
      refute Repo.reload!(trigger).enabled

      Swoosh.TestAssertions.assert_email_sent(fn email ->
        assert [{_name, address}] = email.to
        assert address == user.email
      end)
    end

    test "members lose access at once, and a second delete is 409", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :owner)
      conn |> delete(~p"/api/projects/#{project}") |> response(204)

      assert conn
             |> get(~p"/api/projects/#{project}")
             |> code(409) == "scheduled_for_deletion"

      assert conn
             |> delete(~p"/api/projects/#{project}")
             |> code(409) == "scheduled_for_deletion"
    end

    test "an admin is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :admin)

      assert conn |> delete(~p"/api/projects/#{project}") |> code(403) ==
               "forbidden"

      refute Repo.reload!(project).scheduled_deletion
    end

    test "a sandbox is deleted with its own sandboxes", %{
      conn: conn,
      user: user
    } do
      parent = project_with(user, :owner)
      sandbox = project_with(user, :owner, parent: parent)
      child = project_with(user, :owner, parent: sandbox)

      conn |> delete(~p"/api/projects/#{sandbox}") |> response(204)

      assert Repo.reload!(sandbox).scheduled_deletion
      assert Repo.reload!(child).scheduled_deletion
      refute Repo.reload!(parent).scheduled_deletion
    end

    test "a non-member is forbidden, whether or not the project exists", %{
      conn: conn
    } do
      project = insert(:project)

      assert conn |> delete(~p"/api/projects/#{project}") |> code(403) ==
               "forbidden"

      assert conn
             |> delete(~p"/api/projects/#{Ecto.UUID.generate()}")
             |> code(403) == "forbidden"
    end
  end

  describe "POST /api/projects/:id/copies" do
    test "the owner copies the workflows into a new project they own", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :owner, description: "the original")
      workflow = insert(:simple_workflow, project: project)

      body =
        conn
        |> post(~p"/api/projects/#{project}/copies", %{name: "the-copy"})
        |> json_response(201)

      copy_id = body["data"]["id"]
      refute copy_id == project.id

      copy =
        Projects.get_project!(copy_id)
        |> Repo.preload([:project_users, workflows: [:jobs, :triggers]])

      assert copy.name == "the-copy"
      assert copy.description == "the original"
      assert [%{user_id: user_id, role: :owner}] = copy.project_users
      assert user_id == user.id

      assert [copied] = copy.workflows
      assert copied.name == workflow.name
      refute copied.id == workflow.id
      assert length(copied.jobs) == 1
      assert Enum.all?(copied.triggers, &(not &1.enabled))
    end

    test "a missing name is invalid", %{conn: conn, user: user} do
      project = project_with(user, :owner)

      conn = post(conn, ~p"/api/projects/#{project}/copies", %{})

      assert [%{"code" => "required", "pointer" => "#/name"}] =
               json_response(conn, 422)["errors"]
    end

    test "an admin is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :admin)

      assert conn
             |> post(~p"/api/projects/#{project}/copies", %{name: "x"})
             |> code(403) == "forbidden"
    end
  end
end
