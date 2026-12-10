defmodule LightningWeb.API.ProjectSettings.SettingsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories

  alias Lightning.Extensions.Message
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

    conn = put_req_header(conn, "accept", "application/json")

    %{
      conn: conn,
      project: project,
      owner: with_pat(conn, owner),
      admin: with_pat(conn, admin),
      viewer: with_pat(conn, viewer),
      viewer_user: viewer
    }
  end

  defp put_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put(path, Jason.encode!(body))
  end

  describe "setting data retention" do
    test "an admin sets the policy and both periods, and gets the project back",
         %{admin: admin, project: project} do
      conn =
        put_json(admin, ~p"/api/projects/#{project}/data_retention", %{
          "retention_policy" => "retain_with_errors",
          "history_retention_period" => 90,
          "dataclip_retention_period" => 30
        })

      attributes = json_response(conn, 200)["data"]["attributes"]

      assert Map.take(attributes, [
               "retention_policy",
               "history_retention_period",
               "dataclip_retention_period"
             ]) == %{
               "retention_policy" => "retain_with_errors",
               "history_retention_period" => 90,
               "dataclip_retention_period" => 30
             }

      assert %Project{
               retention_policy: :retain_with_errors,
               history_retention_period: 90,
               dataclip_retention_period: 30
             } = Repo.reload!(project)
    end

    test "keeping no input or output data clears the data period",
         %{owner: owner, project: project} do
      conn =
        put_json(owner, ~p"/api/projects/#{project}/data_retention", %{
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

    test "a data period longer than the history period, a missing policy and a period the plan doesn't offer are refused together",
         %{owner: owner, project: project} do
      owner
      |> put_json(~p"/api/projects/#{project}/data_retention", %{
        "history_retention_period" => 7,
        "dataclip_retention_period" => 13,
        "colour" => "red"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/retention_policy",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{
          "pointer" => "#/dataclip_retention_period",
          "code" => "not_allowed",
          "detail" => "is invalid"
        },
        %{
          "pointer" => "#/dataclip_retention_period",
          "code" => "out_of_range",
          "detail" =>
            "dataclip retention period must be less or equal to the history retention period"
        }
      ])

      assert Repo.reload!(project).history_retention_period == nil
    end

    test "a viewer is refused", %{viewer: viewer, project: project} do
      viewer
      |> put_json(~p"/api/projects/#{project}/data_retention", %{
        "retention_policy" => "erase_all"
      })
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "requiring MFA" do
    test "an admin turns it on, and a member without MFA is then kept out",
         %{admin: admin, viewer: viewer, project: project} do
      conn =
        put_json(admin, ~p"/api/projects/#{project}/mfa_requirement", %{
          "requires_mfa" => true
        })

      assert json_response(conn, 200)["data"]["attributes"]["requires_mfa"]
      assert Repo.reload!(project).requires_mfa

      viewer
      |> get(~p"/api/projects/#{project}")
      |> assert_problem(403, :forbidden, [])
    end

    test "a sandbox can't have its own requirement",
         %{conn: conn, project: project} do
      sandbox_owner = insert(:user)

      sandbox =
        insert(:project,
          name: "staging",
          parent: project,
          project_users: [%{user: sandbox_owner, role: :owner}]
        )

      conn
      |> with_pat(sandbox_owner)
      |> put_json(~p"/api/projects/#{sandbox}/mfa_requirement", %{
        "requires_mfa" => true
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/requires_mfa",
          "code" => "not_allowed",
          "detail" =>
            "can't be set on a sandbox, which follows the project it was made from"
        }
      ])

      refute Repo.reload!(sandbox).requires_mfa
    end

    test "turning it on is refused when the plan doesn't include it, and turning it off is not asked",
         %{admin: admin, project: project} do
      Mox.stub(
        Lightning.Extensions.MockUsageLimiter,
        :limit_action,
        fn
          %{type: :require_mfa}, _context ->
            {:error, :unknown_plan_reason, %Message{text: "upgrade"}}

          _action, _context ->
            :ok
        end
      )

      admin
      |> put_json(~p"/api/projects/#{project}/mfa_requirement", %{
        "requires_mfa" => true
      })
      |> assert_problem(402, :exceeds_limit, [])

      refute Repo.reload!(project).requires_mfa

      conn =
        put_json(admin, ~p"/api/projects/#{project}/mfa_requirement", %{
          "requires_mfa" => false
        })

      assert json_response(conn, 200)
    end

    test "a body without a boolean is refused", %{admin: admin, project: project} do
      admin
      |> put_json(~p"/api/projects/#{project}/mfa_requirement", %{
        "requires_mfa" => "maybe"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/requires_mfa",
          "code" => "type",
          "detail" => "is invalid"
        }
      ])
    end
  end

  describe "allowing support access" do
    test "an admin allows it on the project, and a sandbox keeps its own setting",
         %{conn: conn, admin: admin, project: project} do
      sandbox_owner = insert(:user)

      sandbox =
        insert(:project,
          name: "staging",
          parent: project,
          project_users: [%{user: sandbox_owner, role: :owner}]
        )

      conn_on =
        put_json(admin, ~p"/api/projects/#{project}/support_access", %{
          "allow_support_access" => true
        })

      assert json_response(conn_on, 200)["data"]["attributes"][
               "allow_support_access"
             ]

      refute Repo.reload!(sandbox).allow_support_access

      conn_sandbox =
        conn
        |> with_pat(sandbox_owner)
        |> put_json(~p"/api/projects/#{sandbox}/support_access", %{
          "allow_support_access" => true
        })

      assert json_response(conn_sandbox, 200)
      assert Repo.reload!(sandbox).allow_support_access
    end

    test "a viewer is refused", %{viewer: viewer, project: project} do
      viewer
      |> put_json(~p"/api/projects/#{project}/support_access", %{
        "allow_support_access" => true
      })
      |> assert_problem(403, :forbidden, [])

      refute Repo.reload!(project).allow_support_access
    end
  end

  describe "setting run concurrency" do
    test "an admin sets it with the project's name, and a body without it keeps it",
         %{admin: admin, project: project} do
      conn =
        put_project(admin, project.id, %{"name" => "acme", "concurrency" => 1})

      assert json_response(conn, 200)["data"]["attributes"]["concurrency"] == 1

      conn = put_project(admin, project.id, %{"name" => "acme"})

      assert json_response(conn, 200)["data"]["attributes"]["concurrency"] == 1

      conn =
        put_project(admin, project.id, %{"name" => "acme", "concurrency" => nil})

      assert json_response(conn, 200)["data"]["attributes"]["concurrency"] == nil
    end

    test "a concurrency below one is refused", %{admin: admin, project: project} do
      admin
      |> put_project(project.id, %{"name" => "acme", "concurrency" => 0})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/concurrency",
          "code" => "out_of_range",
          "detail" => "must be greater than 0"
        }
      ])
    end

    test "a viewer is refused", %{viewer: viewer, project: project} do
      viewer
      |> put_project(project.id, %{"name" => "acme", "concurrency" => 2})
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "who may reach the settings" do
    test "a stranger gets the same 403 for a project, an unknown id and a malformed one; a member of a project scheduled for deletion gets 409",
         %{conn: conn, owner: owner} do
      project = insert(:project)
      stranger = with_pat(conn, insert(:user))
      owner_user = insert(:user)
      scheduled = scheduled_project([%{user: owner_user, role: :owner}])

      for path <- ~w(data_retention mfa_requirement support_access),
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        stranger
        |> put_json("/api/projects/#{id}/#{path}", %{})
        |> assert_problem(403, :forbidden, [])
      end

      for path <- ~w(data_retention mfa_requirement support_access) do
        conn
        |> with_pat(owner_user)
        |> put_json("/api/projects/#{scheduled.id}/#{path}", %{})
        |> assert_problem(409, :scheduled_for_deletion, [])
      end

      assert owner
    end
  end
end
