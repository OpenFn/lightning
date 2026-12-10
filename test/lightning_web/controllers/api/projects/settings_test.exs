defmodule LightningWeb.API.Projects.SettingsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)
    viewer = insert(:user)

    project =
      insert(:project,
        name: "acme",
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin},
          %{user: viewer, role: :viewer}
        ]
      )

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    %{conn: conn, owner: owner, admin: admin, viewer: viewer, project: project}
  end

  defp put_setting(conn, user, id, setting, body) do
    conn
    |> with_pat(user)
    |> put("/api/projects/#{id}/#{setting}", Jason.encode!(body))
  end

  describe "setting data retention" do
    test "an admin sets separate periods for history and step data",
         %{conn: conn, admin: admin, project: project} do
      conn =
        put_setting(conn, admin, project.id, "data_retention", %{
          "retention_policy" => "retain_all",
          "history_retention_period" => 90,
          "dataclip_retention_period" => 30
        })

      attributes = json_response(conn, 200)["data"]["attributes"]

      assert Map.take(attributes, [
               "retention_policy",
               "history_retention_period",
               "dataclip_retention_period"
             ]) == %{
               "retention_policy" => "retain_all",
               "history_retention_period" => 90,
               "dataclip_retention_period" => 30
             }

      assert %Project{
               history_retention_period: 90,
               dataclip_retention_period: 30
             } = Repo.reload!(project)
    end

    test "keeping no data clears the step data period",
         %{conn: conn, owner: owner, project: project} do
      conn =
        put_setting(conn, owner, project.id, "data_retention", %{
          "retention_policy" => "erase_all",
          "history_retention_period" => 30,
          "dataclip_retention_period" => 7
        })

      assert json_response(conn, 200)

      assert %Project{
               retention_policy: :erase_all,
               history_retention_period: 30,
               dataclip_retention_period: nil
             } = Repo.reload!(project)
    end

    test "a step data period longer than the history period is refused",
         %{conn: conn, admin: admin, project: project} do
      conn =
        put_setting(conn, admin, project.id, "data_retention", %{
          "retention_policy" => "retain_all",
          "history_retention_period" => 7,
          "dataclip_retention_period" => 30
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/dataclip_retention_period",
          "code" => "out_of_range",
          "detail" =>
            "dataclip retention period must be less or equal to the history retention period"
        }
      ])
    end

    test "a missing policy and an unknown key are refused together",
         %{conn: conn, admin: admin, project: project} do
      conn =
        put_setting(conn, admin, project.id, "data_retention", %{
          "history_retention_period" => 8,
          "colour" => "red"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/retention_policy",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "data older than the history period is erased",
         %{conn: conn, admin: admin, project: project} do
      workflow = insert(:simple_workflow, project: project)
      dataclip = insert(:dataclip, project: project)

      old =
        insert(:workorder,
          workflow: workflow,
          dataclip: dataclip,
          last_activity: DateTime.add(DateTime.utc_now(), -10, :day)
        )

      fresh = insert(:workorder, workflow: workflow, dataclip: dataclip)

      conn =
        put_setting(conn, admin, project.id, "data_retention", %{
          "retention_policy" => "retain_all",
          "history_retention_period" => 7
        })

      assert json_response(conn, 200)

      Lightning.Projects.perform(%Oban.Job{
        args: %{"type" => "data_retention"}
      })

      refute Repo.reload(old)
      assert Repo.reload(fresh)
    end
  end

  describe "requiring MFA" do
    test "an admin turns it on, and a member without MFA is then kept out",
         %{conn: conn, admin: admin, viewer: viewer, project: project} do
      admin |> Ecto.Changeset.change(mfa_enabled: true) |> Repo.update!()

      insert(:user_totp, user: admin)

      response =
        conn
        |> put_setting(admin, project.id, "mfa_requirement", %{
          "requires_mfa" => true
        })
        |> json_response(200)

      assert response["data"]["attributes"]["requires_mfa"] == true

      refused = conn |> with_pat(viewer) |> get("/api/projects/#{project.id}")
      assert_problem(refused, 403, :forbidden, [])
    end

    test "can't be changed in a sandbox", %{
      conn: conn,
      owner: owner,
      project: project
    } do
      sandbox =
        insert(:project,
          name: "staging",
          parent: project,
          project_users: [%{user: owner, role: :owner}]
        )

      conn =
        put_setting(conn, owner, sandbox.id, "mfa_requirement", %{
          "requires_mfa" => true
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/requires_mfa",
          "code" => "not_allowed",
          "detail" =>
            "is copied from the parent project and can't be changed in a sandbox"
        }
      ])

      refute Repo.reload!(sandbox).requires_mfa
    end

    test "a plan without it is refused with exceeds_limit",
         %{conn: conn, admin: admin, project: project} do
      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
        %{type: :require_mfa}, _context ->
          {:error, :exceeds_limit,
           %Lightning.Extensions.Message{text: "Upgrade to require MFA"}}

        _action, _context ->
          :ok
      end)

      conn =
        put_setting(conn, admin, project.id, "mfa_requirement", %{
          "requires_mfa" => true
        })

      assert_problem(conn, 402, :exceeds_limit, [])
      refute Repo.reload!(project).requires_mfa
    end
  end

  describe "allowing support access" do
    test "is set for each sandbox separately",
         %{conn: conn, owner: owner, project: project} do
      sandbox =
        insert(:project,
          name: "staging",
          parent: project,
          project_users: [%{user: owner, role: :owner}]
        )

      response =
        conn
        |> put_setting(owner, sandbox.id, "support_access", %{
          "allow_support_access" => true
        })
        |> json_response(200)

      assert response["data"]["attributes"]["allow_support_access"] == true
      assert Repo.reload!(sandbox).allow_support_access
      refute Repo.reload!(project).allow_support_access
    end

    test "a non-boolean is refused",
         %{conn: conn, admin: admin, project: project} do
      conn =
        put_setting(conn, admin, project.id, "support_access", %{
          "allow_support_access" => "maybe"
        })

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/allow_support_access",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])
    end
  end

  describe "setting run concurrency" do
    test "an admin sets a limit, and null removes it",
         %{conn: conn, admin: admin, project: project} do
      set =
        put_setting(conn, admin, project.id, "concurrency", %{"concurrency" => 1})

      assert json_response(set, 200)["data"]["attributes"]["concurrency"] == 1
      assert Repo.reload!(project).concurrency == 1

      cleared =
        put_setting(conn, admin, project.id, "concurrency", %{
          "concurrency" => nil
        })

      assert json_response(cleared, 200)["data"]["attributes"]["concurrency"] ==
               nil
    end

    test "zero and a missing value are refused",
         %{conn: conn, admin: admin, project: project} do
      for {body, entry} <- [
            {%{"concurrency" => 0},
             %{
               "pointer" => "#/concurrency",
               "code" => "out_of_range",
               "detail" => "must be greater than 0"
             }},
            {%{},
             %{
               "pointer" => "#/concurrency",
               "code" => "required",
               "detail" => "can't be blank"
             }}
          ] do
        conn = put_setting(conn, admin, project.id, "concurrency", body)
        assert_problem(conn, 422, :invalid, [entry])
      end
    end
  end

  describe "who may change settings" do
    test "a viewer, a stranger and a member of a project being deleted are refused",
         %{conn: conn, viewer: viewer, project: project} do
      stranger = insert(:user)

      for setting <-
            ~w(data_retention mfa_requirement support_access concurrency),
          user <- [viewer, stranger],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = put_setting(conn, user, id, setting, %{})
        assert_problem(conn, 403, :forbidden, [])
      end

      admin = insert(:user)
      scheduled = scheduled_project([%{user: admin, role: :admin}])

      conn =
        put_setting(conn, admin, scheduled.id, "concurrency", %{
          "concurrency" => 2
        })

      assert_problem(conn, 409, :scheduled_for_deletion, [])
    end

    test "a service account without projects:write is refused for want of the grant",
         %{conn: conn, project: project} do
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conns =
        for setting <-
              ~w(data_retention mfa_requirement support_access concurrency) do
          put(conn, "/api/projects/#{project.id}/#{setting}", "{}")
        end

      assert_refused_for_scope(conns, "projects:write")
    end
  end
end
