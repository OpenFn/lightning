defmodule LightningWeb.API.Projects.DataRetentionTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers
  import Lightning.ServiceAccountHelpers

  alias Lightning.Auditing.Audit
  alias Lightning.Projects.Project
  alias LightningWeb.API.RequestSpec

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    owner = insert(:user)

    project =
      insert(:project,
        retention_policy: :retain_all,
        history_retention_period: 90,
        dataclip_retention_period: 30,
        project_users: [%{user: owner, role: :owner}]
      )

    conn = put_req_header(conn, "accept", "application/json")
    %{conn: with_pat(conn, owner), owner: owner, project: project}
  end

  defp put_retention(conn, id, {policy, history, dataclip}),
    do:
      change_setting(conn, :data_retention, id, %{
        "retention_policy" => policy,
        "history_retention_period" => history,
        "dataclip_retention_period" => dataclip
      })

  defp stored(project) do
    %{
      retention_policy: policy,
      history_retention_period: history,
      dataclip_retention_period: dataclip
    } = Repo.reload!(project)

    {policy, history, dataclip}
  end

  defp audit_events(project),
    do:
      Repo.all(
        from a in Audit,
          where: a.item_id == ^project.id,
          order_by: a.event,
          select: {a.event, a.actor_id}
      )

  describe "replacing the retention" do
    test "sets each policy with its periods, and answers the project as reading it does",
         %{conn: conn, project: project} do
      for {sent, kept} <- [
            {{"retain_with_errors", 30, 7}, {:retain_with_errors, 30, 7}},
            {{"retain_all", 365, 180}, {:retain_all, 365, 180}},
            {{"erase_all", 14, nil}, {:erase_all, 14, nil}},
            {{"retain_all", nil, nil}, {:retain_all, nil, nil}}
          ] do
        body =
          conn
          |> put_retention(project.id, sent)
          |> json_response(200)

        assert stored(project) == kept

        assert body ==
                 conn
                 |> put_req_header("lightning-api-version", "2026-12-01")
                 |> get(~p"/api/projects/#{project}")
                 |> json_response(200)
      end
    end

    test "erase_all clears the dataclip period, whatever was sent for it, and records the change",
         %{conn: conn, owner: owner, project: project} do
      conn
      |> put_retention(project.id, {"erase_all", 90, 30})
      |> json_response(200)

      assert stored(project) == {:erase_all, 90, nil}

      assert audit_events(project) == [
               {"dataclip_retention_period_updated", owner.id}
             ]
    end

    test "emails the project's owner and admins when a period changes, and records each change with the caller as actor",
         %{conn: conn, owner: owner, project: project} do
      admin = insert(:user)
      insert(:project_user, project: project, user: admin, role: :admin)
      insert(:project_user, project: project, user: insert(:user), role: :editor)

      conn
      |> put_retention(project.id, {"retain_all", 30, 7})
      |> json_response(200)

      subject =
        "The data retention policy for #{project.name} has been modified"

      sent_to =
        for {:email, %{subject: ^subject, to: [{_name, email}]}} <-
              Process.info(self(), :messages) |> elem(1),
            do: email

      assert Enum.sort(sent_to) == Enum.sort([owner.email, admin.email])

      assert audit_events(project) == [
               {"dataclip_retention_period_updated", owner.id},
               {"history_retention_period_updated", owner.id}
             ]
    end

    test "sending the retention the project has changes nothing, records nothing and emails nobody",
         %{conn: conn, project: project} do
      conn
      |> put_retention(project.id, {"retain_all", 90, 30})
      |> json_response(200)

      assert audit_events(project) == []
      refute_received {:email, _email}
    end

    test "changes a sandbox's own retention and not its parent's",
         %{conn: conn, owner: owner, project: parent} do
      sandbox =
        insert(:project,
          name: "sandbox",
          parent: parent,
          project_users: [%{user: owner, role: :owner}]
        )

      conn
      |> put_retention(sandbox.id, {"erase_all", 7, nil})
      |> json_response(200)

      assert stored(sandbox) == {:erase_all, 7, nil}
      assert stored(parent) == {:retain_all, 90, 30}
    end
  end

  describe "refusals" do
    test "offers the periods the project allows", _context do
      attributes =
        RequestSpec.body_schema("putProjectDataRetention").properties.data.properties.attributes

      for period <- [:history_retention_period, :dataclip_retention_period] do
        assert attributes.properties[period].enum ==
                 Project.data_retention_options()
      end
    end

    test "refuses a policy or period it doesn't offer, and changes nothing",
         %{conn: conn, project: project} do
      not_offered =
        &%{
          "pointer" => "#/data/attributes/#{&1}",
          "code" => "not_allowed",
          "detail" => "is invalid"
        }

      for {sent, entries} <- [
            {{"retain_some", 90, 30}, [not_offered.("retention_policy")]},
            {{"retain_all", 60, 30}, [not_offered.("history_retention_period")]},
            {{"retain_all", 90, 0}, [not_offered.("dataclip_retention_period")]}
          ] do
        conn
        |> put_retention(project.id, sent)
        |> assert_problem(422, :invalid, entries)
      end

      assert stored(project) == {:retain_all, 90, 30}
    end

    test "refuses a dataclip period longer than the history period",
         %{conn: conn, project: project} do
      conn
      |> put_retention(project.id, {"retain_all", 14, 30})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/dataclip_retention_period",
          "code" => "out_of_range",
          "detail" =>
            "dataclip retention period must be less or equal to the history retention period"
        }
      ])

      assert stored(project) == {:retain_all, 90, 30}
    end

    test "answers 422 for a period the instance's project hook refuses, as a hosted plan's limit does",
         %{conn: conn, project: project} do
      # A hosted instance's hook requires a history period and caps it at the
      # plan's limit, with Ecto's own validators and no code: option.
      Mox.stub(
        Lightning.Extensions.MockProjectHook,
        :handle_project_validation,
        fn changeset ->
          changeset
          |> Ecto.Changeset.validate_required([:history_retention_period])
          |> Ecto.Changeset.validate_number(:history_retention_period,
            less_than_or_equal_to: 30
          )
        end
      )

      for {sent, code, detail} <- [
            {{"retain_all", nil, nil}, "required", "can't be blank"},
            {{"retain_all", 180, 30}, "out_of_range",
             "must be less than or equal to 30"}
          ] do
        conn
        |> put_retention(project.id, sent)
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/data/attributes/history_retention_period",
            "code" => code,
            "detail" => detail
          }
        ])
      end

      assert stored(project) == {:retain_all, 90, 30}
    end

    test "needs every attribute, and takes no other",
         %{conn: conn, project: project} do
      conn
      |> change_setting(:data_retention, project.id, %{
        "retention_policy" => "retain_all",
        "name" => "renamed"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/data/attributes/history_retention_period",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{
          "pointer" => "#/data/attributes/dataclip_retention_period",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      assert stored(project) == {:retain_all, 90, 30}
    end
  end

  describe "who may reach it" do
    test "a refused caller gets 403 for every id, a superuser 404 for a project nobody has and 400 for a malformed id, and nothing is written",
         %{conn: conn} do
      {written, rows} = settings_refusals()

      for {user, id, {status, code, entries}} <- rows do
        conn
        |> with_pat(user)
        |> put_retention(id, {"erase_all", 7, nil})
        |> assert_problem(status, code, entries)
      end

      for project <- written,
          do: assert(Repo.reload!(project).retention_policy == :retain_all)
    end

    test "owners, admins and the service account may", %{conn: conn} do
      admin = insert(:user)
      project = insert(:project, project_users: [%{user: admin, role: :admin}])

      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      for {caller, period} <- [
            {with_pat(conn, admin), 7},
            {service_account, 14}
          ] do
        caller
        |> put_retention(project.id, {"retain_all", period, nil})
        |> json_response(200)

        assert stored(project) == {:retain_all, period, nil}
      end
    end

    test "a project scheduled for deletion is 409 to its owner, and 403 to a stranger",
         %{conn: conn, owner: owner} do
      project = scheduled_project([%{user: owner, role: :owner}])

      conn
      |> put_retention(project.id, {"erase_all", 7, nil})
      |> assert_problem(409, :scheduled_for_deletion, [])

      conn
      |> with_pat(insert(:user))
      |> put_retention(project.id, {"erase_all", 7, nil})
      |> assert_problem(403, :forbidden, [])

      assert Repo.reload!(project).retention_policy == :retain_all
    end
  end

  describe "stale writes" do
    test "a project another request deletes mid-change is 409 concurrent_edit, and stays deleted",
         %{conn: conn, project: project} do
      delete_project_mid_save(project.id)

      conn
      |> put_retention(project.id, {"erase_all", 7, nil})
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.reload(project)
    end
  end
end
