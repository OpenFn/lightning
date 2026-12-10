defmodule LightningWeb.API.Projects.LifecycleTest do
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
        description: "The acme project",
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

  describe "deleting" do
    test "the owner schedules it, its triggers stop, members lose access and are emailed",
         %{
           conn: conn,
           owner: owner,
           admin: admin,
           viewer: viewer,
           project: project
         } do
      workflow = insert(:simple_workflow, project: project)
      trigger = hd(workflow.triggers)
      assert trigger.enabled

      deleted = conn |> with_pat(owner) |> delete("/api/projects/#{project.id}")

      assert response(deleted, 204) == ""
      assert Repo.reload!(project).scheduled_deletion
      refute Repo.reload!(trigger).enabled

      recipients =
        for _member <- 1..3 do
          assert_received {:email, %{to: [{_name, email}]}}
          email
        end

      assert Enum.sort(recipients) ==
               Enum.sort([owner.email, admin.email, viewer.email])

      after_delete =
        conn |> with_pat(viewer) |> get("/api/projects/#{project.id}")

      assert_problem(after_delete, 409, :scheduled_for_deletion, [])
    end

    test "deleting a sandbox is immediate and takes its own sandboxes",
         %{conn: conn, owner: owner, project: project} do
      sandbox =
        insert(:project,
          name: "staging",
          parent: project,
          project_users: [%{user: owner, role: :owner}]
        )

      nested = insert(:project, name: "nested", parent: sandbox)

      conn = conn |> with_pat(owner) |> delete("/api/projects/#{sandbox.id}")

      assert response(conn, 204) == ""
      assert Repo.reload!(sandbox).scheduled_deletion
      assert Repo.reload!(nested).scheduled_deletion
      refute Repo.reload!(project).scheduled_deletion
    end

    test "an admin, a viewer and a stranger are refused, and a second delete is 409",
         %{
           conn: conn,
           owner: owner,
           admin: admin,
           viewer: viewer,
           project: project
         } do
      for user <- [admin, viewer, insert(:user)],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(user) |> delete("/api/projects/#{id}")
        assert_problem(conn, 403, :forbidden, [])
      end

      refute Repo.reload!(project).scheduled_deletion

      first = conn |> with_pat(owner) |> delete("/api/projects/#{project.id}")
      assert response(first, 204)

      second = conn |> with_pat(owner) |> delete("/api/projects/#{project.id}")
      assert_problem(second, 409, :scheduled_for_deletion, [])
    end

    test "purging removes its sandboxes, workflows and history", %{
      project: project
    } do
      sandbox = insert(:project, name: "staging", parent: project)
      workflow = insert(:simple_workflow, project: project)
      dataclip = insert(:dataclip, project: project)
      workorder = insert(:workorder, workflow: workflow, dataclip: dataclip)

      {:ok, _} = Lightning.Projects.schedule_project_deletion(project)
      {:ok, _} = Lightning.Projects.delete_project(Repo.reload!(project))

      refute Repo.get(Project, project.id)
      refute Repo.get(Project, sandbox.id)
      refute Repo.reload(workflow)
      refute Repo.reload(workorder)
    end
  end

  describe "copying" do
    test "the owner gets a new project they own, with the workflows and every trigger off",
         %{conn: conn, owner: owner, project: project} do
      workflow = insert(:simple_workflow, project: project, name: "intake")

      conn =
        conn
        |> with_pat(owner)
        |> post("/api/projects/#{project.id}/copies", Jason.encode!(%{}))

      %{"data" => data} = json_response(conn, 201)
      copy_id = data["id"]

      assert get_resp_header(conn, "location") == [
               "/api/projects/#{copy_id}"
             ]

      assert copy_id != project.id
      assert data["attributes"]["name"] == "acme-copy"
      assert data["attributes"]["description"] == "The acme project"

      assert data["attributes"]["members"] == [
               %{"email" => owner.email, "role" => "owner"}
             ]

      copy =
        Project
        |> Repo.get!(copy_id)
        |> Repo.preload(workflows: [:jobs, :triggers, :edges])

      assert [%{name: "intake"} = copied] = copy.workflows
      assert copied.id != workflow.id
      assert length(copied.jobs) == length(workflow.jobs)
      assert length(copied.edges) == length(workflow.edges)
      assert Enum.all?(copied.triggers, &(not &1.enabled))
      assert hd(Repo.reload!(hd(workflow.triggers)) |> List.wrap()).enabled
    end

    test "takes a name, and refuses one that isn't valid",
         %{conn: conn, owner: owner, project: project} do
      named =
        conn
        |> with_pat(owner)
        |> post(
          "/api/projects/#{project.id}/copies",
          Jason.encode!(%{"name" => "acme-two"})
        )

      assert json_response(named, 201)["data"]["attributes"]["name"] ==
               "acme-two"

      refused =
        conn
        |> with_pat(owner)
        |> post(
          "/api/projects/#{project.id}/copies",
          Jason.encode!(%{"name" => "Not Valid", "extra" => 1})
        )

      assert_problem(refused, 422, :invalid, [
        %{
          "pointer" => "#/extra",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/name",
          "code" => "format",
          "detail" => "has invalid format"
        }
      ])
    end

    test "an admin, a viewer, a stranger and the service account are refused",
         %{conn: conn, admin: admin, viewer: viewer, project: project} do
      for user <- [admin, viewer, insert(:user)],
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn = conn |> with_pat(user) |> post("/api/projects/#{id}/copies", "{}")
        assert_problem(conn, 403, :forbidden, [])
      end

      {account_conn, _account} = with_service_account(conn, ["projects:write"])

      refused = post(account_conn, "/api/projects/#{project.id}/copies", "{}")
      assert_problem(refused, 403, :forbidden, [])
    end
  end

  describe "setting your notifications" do
    test "a viewer sets their own failure alert and digest",
         %{conn: conn, viewer: viewer, project: project} do
      conn =
        conn
        |> with_pat(viewer)
        |> put(
          "/api/projects/#{project.id}/members/#{viewer.id}/notifications",
          Jason.encode!(%{"failure_alert" => true, "digest" => "weekly"})
        )

      assert json_response(conn, 200)["data"] == %{
               "type" => "project_members",
               "id" => viewer.id,
               "attributes" => %{
                 "email" => viewer.email,
                 "first_name" => viewer.first_name,
                 "last_name" => viewer.last_name,
                 "role" => "viewer",
                 "failure_alert" => true,
                 "digest" => "weekly"
               },
               "relationships" => %{},
               "links" => %{
                 "self" =>
                   "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members/#{viewer.id}"
               }
             }

      assert %{failure_alert: true, digest: :weekly} =
               Lightning.Projects.get_project_user(project, viewer)
    end

    test "each member can only change their own, whatever their role",
         %{conn: conn, owner: owner, viewer: viewer, project: project} do
      for user_id <- [viewer.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn =
          conn
          |> with_pat(owner)
          |> put(
            "/api/projects/#{project.id}/members/#{user_id}/notifications",
            Jason.encode!(%{"failure_alert" => true, "digest" => "daily"})
          )

        assert_problem(conn, 403, :forbidden, [])
      end

      assert %{failure_alert: false, digest: :never} =
               Lightning.Projects.get_project_user(project, viewer)
    end

    test "both fields are required and the digest must be a known frequency",
         %{conn: conn, viewer: viewer, project: project} do
      conn =
        conn
        |> with_pat(viewer)
        |> put(
          "/api/projects/#{project.id}/members/#{viewer.id}/notifications",
          Jason.encode!(%{"digest" => "hourly"})
        )

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/digest",
          "code" => "not_allowed",
          "detail" => "is invalid"
        },
        %{
          "pointer" => "#/failure_alert",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end
end
