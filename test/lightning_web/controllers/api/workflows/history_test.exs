defmodule LightningWeb.API.Workflows.HistoryTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Workflows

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

    workflow =
      insert(:simple_workflow, name: "draft", project: project)
      |> Repo.preload([:jobs, :triggers, :edges])

    {:ok, workflow} =
      workflow
      |> Workflows.change_workflow(%{name: "first"})
      |> Workflows.save_workflow(editor)

    {:ok, renamed} =
      workflow
      |> Workflows.change_workflow(%{name: "second"})
      |> Workflows.save_workflow(editor)

    %{
      project: project,
      workflow: renamed,
      viewer: assign_bearer(conn, viewer),
      stranger: assign_bearer(conn, stranger)
    }
  end

  describe "browsing past versions" do
    test "a viewer lists a workflow's snapshots newest first, and reads an old one",
         %{viewer: conn, workflow: workflow} do
      conn1 = get(conn, ~p"/api/workflows/#{workflow.id}/snapshots")

      assert %{"data" => [latest, older | _], "meta" => meta, "links" => links} =
               json_response(conn1, 200)

      assert latest["latest"] == true
      assert latest["lock_version"] == workflow.lock_version
      assert older["latest"] == false
      assert meta["page_number"] == 1
      assert links["prev"] == nil

      conn2 =
        get(conn, ~p"/api/workflows/#{workflow.id}/snapshots/#{older["id"]}")

      assert %{"snapshot" => snapshot} = json_response(conn2, 200)
      assert snapshot["name"] == "first"
      assert snapshot["snapshot_id"] == older["id"]
      assert snapshot["latest"] == false
      assert [%{"name" => _}] = snapshot["jobs"]
      assert [%{"type" => "webhook"}] = snapshot["triggers"]
      assert [%{"condition_type" => "always"}] = snapshot["edges"]
    end

    test "a viewer lists a workflow's version hashes",
         %{viewer: conn, workflow: workflow} do
      conn = get(conn, ~p"/api/workflows/#{workflow.id}/versions")

      assert %{"data" => [%{"hash" => hash, "source" => "app"} | _]} =
               json_response(conn, 200)

      assert is_binary(hash)
    end

    test "past versions can't be changed: there are no write routes",
         %{viewer: conn, workflow: workflow} do
      [%{id: snapshot_id} | _] =
        Workflows.paginate_snapshots(workflow, page: 1).entries

      conn
      |> put_req_header("content-type", "application/json")
      |> put(~p"/api/workflows/#{workflow.id}/snapshots/#{snapshot_id}", "{}")
      |> assert_problem(404, :not_found, [])
    end

    test "who may reach it: a stranger gets 403 for an existing, unknown or malformed id; a member 404 for another workflow's snapshot",
         %{stranger: stranger, viewer: viewer, workflow: workflow} do
      for id <- [workflow.id, Ecto.UUID.generate(), "nope"],
          path <- [
            ~p"/api/workflows/#{id}/snapshots",
            ~p"/api/workflows/#{id}/versions"
          ] do
        stranger |> get(path) |> assert_problem(403, :forbidden, [])
      end

      other = insert(:snapshot, workflow: insert(:simple_workflow))

      viewer
      |> get(~p"/api/workflows/#{workflow.id}/snapshots/#{other.id}")
      |> assert_problem(404, :not_found, [])

      viewer
      |> get(~p"/api/workflows/#{workflow.id}/snapshots/nope")
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "snapshot_id"})
      ])
    end
  end
end
