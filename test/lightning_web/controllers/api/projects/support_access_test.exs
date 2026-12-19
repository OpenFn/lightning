defmodule LightningWeb.API.Projects.SupportAccessTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Auditing.Audit
  alias Lightning.Projects.Events
  alias Lightning.Projects.Events.SupportAccessUpdated

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project,
        allow_support_access: false,
        project_users: [%{user: owner, role: :owner}]
      )

    :ok = Events.subscribe(project.id)

    conn = put_req_header(conn, "accept", "application/json")
    %{conn: with_pat(conn, owner), owner: owner, project: project}
  end

  defp put_support_access(conn, id, allowed),
    do:
      change_setting(conn, :support_access, id, %{
        "allow_support_access" => allowed
      })

  defp allowed?(project), do: Repo.reload!(project).allow_support_access

  defp audit_events(project),
    do:
      Repo.all(
        from a in Audit,
          where: a.item_id == ^project.id,
          select: {a.actor_id, a.changes}
      )
      # Both changes may land in the same second, so their order is not
      # compared.
      |> Enum.map(fn {actor, changes} -> {actor, changes.after} end)
      |> Enum.sort()

  describe "turning support access on and off" do
    test "lets support staff in and then out again, telling them each time, recording each change, and answering the project as reading it does",
         %{conn: conn, owner: owner, project: %{id: project_id} = project} do
      for allowed <- [true, false] do
        body =
          conn
          |> put_support_access(project_id, allowed)
          |> json_response(200)

        assert allowed?(project) == allowed

        assert_receive %SupportAccessUpdated{
          project_id: ^project_id,
          allowed: ^allowed
        }

        assert body ==
                 conn
                 |> put_req_header("lightning-api-version", "2026-12-01")
                 |> get(~p"/api/projects/#{project}")
                 |> json_response(200)
      end

      assert audit_events(project) == [
               {owner.id, %{"allow_support_access" => false}},
               {owner.id, %{"allow_support_access" => true}}
             ]
    end

    test "sending the value the project has changes nothing, tells nobody and records nothing",
         %{conn: conn, project: project} do
      conn
      |> put_support_access(project.id, false)
      |> json_response(200)

      refute allowed?(project)
      refute_received %SupportAccessUpdated{}
      assert audit_events(project) == []
    end

    test "reads a value written as a string as the boolean it names",
         %{conn: conn, project: project} do
      conn |> put_support_access(project.id, "true") |> json_response(200)
      assert allowed?(project)
    end

    test "turns a sandbox's own support access on, and not its parent's",
         %{conn: conn, owner: owner, project: parent} do
      sandbox =
        insert(:project,
          name: "sandbox",
          parent: parent,
          project_users: [%{user: owner, role: :owner}]
        )

      conn
      |> put_support_access(sandbox.id, true)
      |> json_response(200)

      assert allowed?(sandbox)
      refute allowed?(parent)
    end
  end

  describe "refusals" do
    test "a missing allow_support_access, or one that isn't a boolean or its string, is 422 at it, and changes nothing",
         %{conn: conn, project: project} do
      pointer = "#/data/attributes/allow_support_access"

      blank = %{
        "pointer" => pointer,
        "code" => "required",
        "detail" => "can't be blank"
      }

      invalid = %{
        "pointer" => pointer,
        "code" => "type",
        "detail" => "is invalid"
      }

      for {attributes, entry} <- [
            {%{}, blank},
            {%{"allow_support_access" => nil}, blank},
            {%{"allow_support_access" => "yes"}, invalid},
            {%{"allow_support_access" => 1}, invalid}
          ] do
        conn
        |> change_setting(:support_access, project.id, attributes)
        |> assert_problem(422, :invalid, [entry])
      end

      refute allowed?(project)
    end

    test "takes no other setting", %{conn: conn, project: project} do
      conn
      |> change_setting(:support_access, project.id, %{
        "allow_support_access" => true,
        "requires_mfa" => true
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/requires_mfa",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      assert %{allow_support_access: false, requires_mfa: false} =
               Repo.reload!(project)
    end
  end

  describe "who may reach it" do
    test "a refused caller gets 403 for every id, a superuser 404 for a project nobody has and 400 for a malformed id, and nothing is written",
         %{conn: conn} do
      {written, rows} = settings_refusals()
      before = Map.new(written, &{&1.id, &1.allow_support_access})

      for {user, id, {status, code, entries}} <- rows do
        conn
        |> with_pat(user)
        |> put_support_access(id, false)
        |> assert_problem(status, code, entries)
      end

      assert Map.new(written, &{&1.id, allowed?(&1)}) == before
    end

    test "owners, admins and the service account may", %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      for {caller, allowed} <- [
            {with_pat(conn, admin), true},
            {service_account, false}
          ] do
        caller
        |> put_support_access(project.id, allowed)
        |> json_response(200)

        assert allowed?(project) == allowed
      end
    end

    test "a project scheduled for deletion is 409 to its owner, and 403 to a stranger",
         %{conn: conn, owner: owner} do
      project = scheduled_project([%{user: owner, role: :owner}])

      conn
      |> put_support_access(project.id, true)
      |> assert_problem(409, :scheduled_for_deletion, [])

      conn
      |> with_pat(insert(:user))
      |> put_support_access(project.id, true)
      |> assert_problem(403, :forbidden, [])

      refute allowed?(project)
    end
  end

  describe "stale writes" do
    test "a project another request deletes mid-change is 409 concurrent_edit, tells nobody, and stays deleted",
         %{conn: conn, project: project} do
      delete_project_mid_save(project.id)

      conn
      |> put_support_access(project.id, true)
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.reload(project)
      refute_received %SupportAccessUpdated{}
    end
  end
end
