defmodule LightningWeb.API.Projects.PatchingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Auditing.Audit

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project,
        name: "before",
        description: "old",
        concurrency: 1,
        project_users: [%{user: owner, role: :owner}]
      )

    conn = put_req_header(conn, "accept", "application/json")
    %{conn: with_pat(conn, owner), owner: owner, project: project}
  end

  defp patch_project(conn, id, attributes),
    do: change_setting(conn, :patch, id, attributes)

  defp as_read(conn, project) do
    conn
    |> put_req_header("lightning-api-version", "2026-12-01")
    |> get(~p"/api/projects/#{project}")
    |> json_response(200)
  end

  defp stored(project),
    do:
      project
      |> Repo.reload!()
      |> Map.take([:name, :description, :concurrency])

  describe "changing" do
    test "changes only the attributes sent, and answers the project as reading it does",
         %{conn: conn, project: project} do
      body =
        conn
        |> patch_project(project.id, %{"description" => "new"})
        |> json_response(200)

      assert stored(project) ==
               %{name: "before", description: "new", concurrency: 1}

      assert body == as_read(conn, project)
    end

    test "null clears the description and the concurrency limit",
         %{conn: conn, project: project} do
      conn
      |> patch_project(project.id, %{"description" => nil, "concurrency" => nil})
      |> json_response(200)

      assert stored(project) ==
               %{name: "before", description: nil, concurrency: nil}
    end

    test "a document with no attributes changes nothing and records nothing",
         %{conn: conn, project: project} do
      conn
      |> send_setting(:patch, project.id, %{"data" => %{"type" => "projects"}})
      |> json_response(200)

      assert stored(project) ==
               %{name: "before", description: "old", concurrency: 1}

      refute Repo.exists?(from a in Audit, where: a.item_id == ^project.id)
    end

    test "records a changed name and description with the caller as actor",
         %{conn: conn, owner: owner, project: project} do
      conn
      |> patch_project(project.id, %{
        "name" => "after",
        "description" => "new",
        "concurrency" => 2
      })
      |> json_response(200)

      assert from(a in Audit,
               where: a.item_id == ^project.id,
               order_by: a.event,
               select: {a.event, a.actor_id, a.changes}
             )
             |> Repo.all()
             |> Enum.map(fn {event, actor, changes} ->
               {event, actor, changes.before, changes.after}
             end) == [
               {"description_updated", owner.id, %{"description" => "old"},
                %{"description" => "new"}},
               {"name_updated", owner.id, %{"name" => "before"},
                %{"name" => "after"}}
             ]
    end

    test "changes a sandbox's own settings and not its parent's",
         %{conn: conn, owner: owner, project: parent} do
      sandbox =
        insert(:project,
          name: "sandbox",
          parent: parent,
          project_users: [%{user: owner, role: :owner}]
        )

      conn
      |> patch_project(sandbox.id, %{"description" => "trying things"})
      |> json_response(200)

      assert Repo.reload!(sandbox).description == "trying things"
      assert Repo.reload!(parent).description == "old"
    end
  end

  describe "refusals" do
    test "checks the name as replacing a project does, and changes nothing",
         %{conn: conn, project: project} do
      pointer = "#/data/attributes/name"

      for {name, entry} <- [
            {"Not Allowed",
             %{
               "pointer" => pointer,
               "code" => "format",
               "detail" => "has invalid format"
             }},
            {String.duplicate("a", 256),
             %{
               "pointer" => pointer,
               "code" => "too_long",
               "detail" => "should be at most 255 character(s)"
             }},
            {nil,
             %{
               "pointer" => pointer,
               "code" => "required",
               "detail" => "can't be blank"
             }},
            {5,
             %{"pointer" => pointer, "code" => "type", "detail" => "is invalid"}}
          ] do
        conn
        |> patch_project(project.id, %{"name" => name})
        |> assert_problem(422, :invalid, [entry])
      end

      assert stored(project) ==
               %{name: "before", description: "old", concurrency: 1}
    end

    test "refuses a concurrency below 1 or above what the column holds, beside a description too long",
         %{conn: conn, project: project} do
      for {concurrency, detail} <- [
            {0, "must be greater than or equal to 1"},
            {2_147_483_648, "must be less than or equal to 2147483647"}
          ] do
        conn
        |> patch_project(project.id, %{
          "concurrency" => concurrency,
          "description" => String.duplicate("a", 241)
        })
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/data/attributes/description",
            "code" => "too_long",
            "detail" => "should be at most 240 character(s)"
          },
          %{
            "pointer" => "#/data/attributes/concurrency",
            "code" => "out_of_range",
            "detail" => detail
          }
        ])
      end

      assert stored(project) ==
               %{name: "before", description: "old", concurrency: 1}
    end

    test "refuses as unknown every setting with a route of its own, and any other key",
         %{conn: conn, project: project} do
      conn
      |> patch_project(project.id, %{
        "allow_support_access" => true,
        "retention_policy" => "erase_all",
        "requires_mfa" => true,
        "color" => "#ffffff"
      })
      |> assert_problem(
        422,
        :invalid,
        for key <- ~w(allow_support_access color requires_mfa retention_policy) do
          %{
            "pointer" => "#/data/attributes/#{key}",
            "code" => "unknown_key",
            "detail" => "is not accepted"
          }
        end
      )

      assert %{
               allow_support_access: false,
               retention_policy: :retain_all,
               requires_mfa: false,
               color: nil
             } = Repo.reload!(project)
    end

    test "takes data.id only when it is the project's", %{
      conn: conn,
      project: project
    } do
      conn
      |> send_setting(:patch, project.id, %{
        "data" => %{"type" => "projects", "id" => Ecto.UUID.generate()}
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/id",
          "code" => "mismatch",
          "detail" => "does not match the id in the path"
        }
      ])
    end
  end

  describe "who may reach it" do
    test "a refused caller gets 403 for every id, a superuser 404 for a project nobody has and 400 for a malformed id, and nothing is written",
         %{conn: conn} do
      {written, rows} = settings_refusals()

      for {user, id, {status, code, entries}} <- rows do
        conn
        |> with_pat(user)
        |> patch_project(id, %{"name" => "renamed"})
        |> assert_problem(status, code, entries)
      end

      for project <- written, do: refute(Repo.reload!(project).name == "renamed")
      refute Repo.get_by(Lightning.Projects.Project, name: "renamed")
    end

    test "owners, admins and the service account may", %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      for {who, caller} <- [
            admin: with_pat(conn, admin),
            service_account: service_account
          ] do
        assert caller
               |> patch_project(project.id, %{"description" => "#{who}"})
               |> json_response(200),
               "#{who} couldn't change it"

        assert Repo.reload!(project).description == "#{who}"
      end
    end

    test "a project scheduled for deletion is 409 to its owner, and 403 to a stranger",
         %{conn: conn, owner: owner} do
      project = scheduled_project([%{user: owner, role: :owner}])

      conn
      |> patch_project(project.id, %{"description" => "new"})
      |> assert_problem(409, :scheduled_for_deletion, [])

      conn
      |> with_pat(insert(:user))
      |> patch_project(project.id, %{"description" => "new"})
      |> assert_problem(403, :forbidden, [])

      assert Repo.reload!(project).description == project.description
    end
  end

  describe "stale writes" do
    test "a project another request deletes mid-change is 409 concurrent_edit, and stays deleted",
         %{conn: conn, project: project} do
      delete_project_mid_save(project.id)

      conn
      |> patch_project(project.id, %{"description" => "new"})
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.reload(project)
    end
  end
end
