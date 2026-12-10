defmodule LightningWeb.API.ProjectSettings.StaleWritesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.RaceHelpers

  alias Lightning.Projects.Project
  alias Lightning.Repo

  setup %{conn: conn} do
    owner = insert(:user)
    project = insert(:project, project_users: [%{user: owner, role: :owner}])

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> with_pat(owner)

    %{conn: conn, project: project}
  end

  describe "stale writes" do
    test "a setting whose project another request deletes mid-write answers 409 and leaves it deleted",
         %{conn: conn} do
      for {path, body} <- [
            {"data_retention", %{"retention_policy" => "erase_all"}},
            {"mfa_requirement", %{"requires_mfa" => true}},
            {"support_access", %{"allow_support_access" => true}}
          ] do
        owner = insert(:user)

        project =
          insert(:project, project_users: [%{user: owner, role: :owner}])

        delete_project_mid_save(project.id)

        conn
        |> recycle()
        |> put_req_header("accept", "application/json")
        |> put_req_header("content-type", "application/json")
        |> with_pat(owner)
        |> put("/api/projects/#{project.id}/#{path}", Jason.encode!(body))
        |> assert_problem(409, :concurrent_edit, [])

        refute Repo.get(Project, project.id)
      end
    end

    test "deleting a project another request deletes mid-write answers 409 and leaves it deleted",
         %{conn: conn, project: project} do
      delete_project_mid_save(project.id)

      conn
      |> delete(~p"/api/projects/#{project}")
      |> assert_problem(409, :concurrent_edit, [])

      refute Repo.get(Project, project.id)
    end
  end
end
