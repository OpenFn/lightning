defmodule LightningWeb.API.Workflows.ReadingFlatTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import LightningWeb.API.SpecHelpers
  import LightningWeb.ApiWorkflowsHelpers

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  describe "reading one workflow" do
    test "answers it flat, with its jobs, triggers and edges, on either route",
         %{conn: conn, project: project} do
      workflow = insert(:complex_workflow, project: project, state: :live)

      expected = %{
        "workflow" => workflow.id |> get_saved_workflow() |> flat()
      }

      for path <- [
            ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
            ~p"/api/workflows/#{workflow.id}"
          ] do
        response = conn |> get(path) |> assert_spec_response(200)

        assert Map.update!(response, "workflow", &sort_children/1) == expected
      end
    end

    test "answers a member 404 for a workflow the path's project hasn't got, and 403 for an id no workflow has on the top-level route",
         %{conn: conn, project: project} do
      unknown = Ecto.UUID.generate()

      missing = get(conn, ~p"/api/projects/#{project.id}/workflows/#{unknown}")
      assert_problem(missing, 404, :not_found, [])
      assert_spec_response(missing, 404)

      refused = get(conn, ~p"/api/workflows/#{unknown}")
      assert_problem(refused, 403, :forbidden, [])
      assert_spec_response(refused, 403)
    end
  end

  describe "listing across projects" do
    test "answers every workflow of the caller's projects flat, newest first",
         %{conn: conn, project: project} do
      older =
        insert(:simple_workflow,
          project: project,
          inserted_at: ~U[2026-12-01 09:00:00Z]
        )

      newer =
        insert(:simple_workflow,
          project: project,
          inserted_at: ~U[2026-12-02 09:00:00Z]
        )

      insert(:simple_workflow)

      response = conn |> get(~p"/api/workflows") |> assert_spec_response(200)

      assert Map.update!(
               response,
               "workflows",
               &Enum.map(&1, fn w -> sort_children(w) end)
             ) ==
               %{
                 "workflows" =>
                   Enum.map(
                     [newer, older],
                     &(&1.id |> get_saved_workflow() |> flat())
                   )
               }
    end

    test "with project_id, answers that project's JSON:API page, as its own list does",
         %{conn: conn, project: project} do
      insert(:simple_workflow, project: project)

      across =
        conn
        |> get(~p"/api/workflows?#{%{project_id: project.id, include: "jobs"}}")
        |> assert_spec_response(200)

      nested =
        conn
        |> get(~p"/api/projects/#{project.id}/workflows?#{%{include: "jobs"}}")
        |> assert_spec_response(200)

      assert Map.delete(across, "links") == Map.delete(nested, "links")
      assert [_one] = across["data"]
    end
  end

  defp flat(workflow), do: workflow |> encode_decode() |> sort_children()
end
