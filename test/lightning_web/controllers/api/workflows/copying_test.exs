defmodule LightningWeb.API.Workflows.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Workflows

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    [editor, viewer] = insert_list(2, :user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    workflow =
      insert(:complex_workflow, name: "original", project: project)
      |> Repo.preload([:jobs, :triggers, :edges])

    [trigger] = workflow.triggers

    {:ok, _} =
      Workflows.update_trigger(trigger, %{custom_path: "my-hook", enabled: true})

    %{
      project: project,
      workflow: workflow,
      editor: assign_bearer(conn, editor),
      viewer: assign_bearer(conn, viewer)
    }
  end

  describe "copying" do
    test "an editor copies a workflow: new ids, the same graph, triggers off and no custom path",
         %{editor: conn, project: project, workflow: workflow} do
      conn =
        post(
          conn,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies",
          "{}"
        )

      assert %{"workflow" => copy} = json_response(conn, 201)

      assert copy["name"] == "original 1"
      refute copy["id"] == workflow.id
      assert copy["project_id"] == project.id

      assert Enum.map(copy["jobs"], & &1["name"]) |> Enum.sort() ==
               Enum.map(workflow.jobs, & &1.name) |> Enum.sort()

      old_ids =
        MapSet.new(
          Enum.map(workflow.jobs ++ workflow.triggers ++ workflow.edges, & &1.id)
        )

      new_ids =
        Enum.map(copy["jobs"] ++ copy["triggers"] ++ copy["edges"], & &1["id"])

      assert Enum.all?(new_ids, &(not MapSet.member?(old_ids, &1)))

      assert [%{"enabled" => false, "custom_path" => nil}] = copy["triggers"]
      assert length(copy["edges"]) == length(workflow.edges)

      job_ids = MapSet.new(copy["jobs"], & &1["id"])

      assert Enum.all?(
               copy["edges"],
               &MapSet.member?(job_ids, &1["target_job_id"])
             )
    end

    test "the copy can be named; a name already used is a taken entry",
         %{editor: conn, project: project, workflow: workflow} do
      path = ~p"/api/projects/#{project.id}/workflows/#{workflow.id}/copies"

      assert %{"workflow" => %{"name" => "named"}} =
               conn
               |> post(path, Jason.encode!(%{name: "named"}))
               |> json_response(201)

      conn
      |> post(path, Jason.encode!(%{name: "original"}))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "taken",
          "detail" =>
            "A workflow with this name already exists (possibly pending deletion) in this project."
        }
      ])
    end

    test "who may copy: a viewer is refused; an editor gets 404 for an unknown workflow",
         %{editor: editor, viewer: viewer, project: project, workflow: workflow} do
      for id <- [workflow.id, Ecto.UUID.generate(), "nope"] do
        viewer
        |> post(~p"/api/projects/#{project.id}/workflows/#{id}/copies", "{}")
        |> assert_problem(403, :forbidden, [])
      end

      editor
      |> post(
        ~p"/api/projects/#{project.id}/workflows/#{Ecto.UUID.generate()}/copies",
        "{}"
      )
      |> assert_problem(404, :not_found, [])
    end
  end
end
