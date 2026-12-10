defmodule LightningWeb.API.Workflows.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Workflows.Presence
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    [editor, viewer, stranger] = insert_list(3, :user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    workflow = insert(:simple_workflow, project: project)

    %{
      project: project,
      workflow: workflow,
      editor: assign_bearer(conn, editor),
      viewer: assign_bearer(conn, viewer),
      stranger: assign_bearer(conn, stranger),
      editor_user: editor
    }
  end

  describe "deleting" do
    test "an editor deletes a workflow: its triggers stop, its history stays, and it is gone from reads",
         %{editor: conn, project: project, workflow: workflow} do
      work_order = insert(:workorder, workflow: workflow)

      deleted =
        delete(conn, ~p"/api/projects/#{project.id}/workflows/#{workflow.id}")

      assert deleted.status == 204
      assert deleted.resp_body == ""

      stored = Repo.get!(Workflow, workflow.id) |> Repo.preload(:triggers)
      assert stored.deleted_at
      assert Enum.all?(stored.triggers, &(&1.enabled == false))
      assert Repo.get(Lightning.WorkOrder, work_order.id)

      conn
      |> get(~p"/api/projects/#{project.id}/workflows/#{workflow.id}")
      |> assert_problem(404, :not_found, [])
    end

    test "who may reach it: a viewer or a stranger gets 403 for an existing, unknown or malformed id; an editor 404 and 400",
         %{project: project, workflow: workflow} = context do
      unknown = Ecto.UUID.generate()

      for caller <- [:viewer, :stranger], id <- [workflow.id, unknown, "nope"] do
        context[caller]
        |> delete(~p"/api/projects/#{project.id}/workflows/#{id}")
        |> assert_problem(403, :forbidden, [])
      end

      context.editor
      |> delete(~p"/api/projects/#{project.id}/workflows/#{unknown}")
      |> assert_problem(404, :not_found, [])

      context.editor
      |> delete(~p"/api/projects/#{project.id}/workflows/nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])

      refute Repo.get!(Workflow, workflow.id).deleted_at
    end

    test "a workflow open in the editor is 409 being_edited and stays",
         %{editor: conn, project: project, workflow: workflow} do
      Presence.track_user_presence(
        insert(:user),
        workflow.id,
        self()
      )

      conn
      |> delete(~p"/api/projects/#{project.id}/workflows/#{workflow.id}")
      |> assert_problem(409, :being_edited, [])

      refute Repo.get!(Workflow, workflow.id).deleted_at
    end
  end
end
