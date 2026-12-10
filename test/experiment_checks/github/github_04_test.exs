Code.require_file("fake_github.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Github.Github04Test do
  @moduledoc """
  GITHUB-04: Repository can deploy changes back to its project.

  The repository's GitHub Action deploys with the connection's GitHub sync
  token through `POST /api/provision`.
  """
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.ExperimentChecks.Github.FakeGithub

  alias Lightning.Factories

  setup do
    stub_github()
    :ok
  end

  defp document(project) do
    job_id = Ecto.UUID.generate()
    trigger_id = Ecto.UUID.generate()

    %{
      "id" => project.id,
      "name" => project.name,
      "workflows" => [
        %{
          "id" => Ecto.UUID.generate(),
          "name" => "from-the-repo",
          "jobs" => [
            %{
              "id" => job_id,
              "name" => "job-one",
              "adaptor" => "@openfn/language-common@latest",
              "body" => "fn(s => s)"
            }
          ],
          "triggers" => [
            %{"id" => trigger_id, "type" => "webhook", "enabled" => true}
          ],
          "edges" => [
            %{
              "id" => Ecto.UUID.generate(),
              "source_trigger_id" => trigger_id,
              "target_job_id" => job_id,
              "condition_type" => "always"
            }
          ]
        }
      ]
    }
  end

  defp deploy(conn, body),
    do: post(conn, "/api/provision", Jason.encode!(body))

  defp workflow_names(project_id) do
    from(w in Lightning.Workflows.Workflow,
      where: w.project_id == ^project_id,
      select: w.name
    )
    |> Lightning.Repo.all()
  end

  @tag story: "GITHUB-04", story_line: "story"
  test "GITHUB-04 story the repository deploys changes back to its project",
       %{conn: conn} do
    project = Factories.insert(:project)
    own = Factories.insert(:project_repo_connection, project: project)

    conn = conn |> api_conn(own.access_token) |> deploy(document(project))

    assert conn.status == 201
    assert json(conn)["data"]["id"] == project.id
    assert "from-the-repo" in workflow_names(project.id)
  end

  @tag story: "GITHUB-04", story_line: "cross:role.none"
  test "GITHUB-04 cross:role.none a repository connected to another project can't deploy to this one",
       %{conn: conn} do
    project = Factories.insert(:project)

    other =
      Factories.insert(:project_repo_connection,
        project: Factories.insert(:project)
      )

    conn = conn |> api_conn(other.access_token) |> deploy(document(project))

    assert conn.status == 403
    assert problem_code(conn) == "forbidden"
    refute "from-the-repo" in workflow_names(project.id)
  end

  @tag story: "GITHUB-04", story_line: "cross:project.scheduled_for_deletion"
  test "GITHUB-04 cross:project.scheduled_for_deletion the repository can't deploy to a project scheduled for deletion",
       %{conn: conn} do
    project = :project |> Factories.insert() |> schedule_deletion!()
    own = Factories.insert(:project_repo_connection, project: project)

    conn = conn |> api_conn(own.access_token) |> deploy(document(project))

    assert conn.status == 409
    assert problem_code(conn) == "scheduled_for_deletion"
    refute "from-the-repo" in workflow_names(project.id)
  end

  @tag story: "GITHUB-04", story_line: "cross:auth.missing_grant"
  test "GITHUB-04 cross:auth.missing_grant a token without the deploy grant is refused",
       %{conn: conn} do
    project = Factories.insert(:project)

    {conn, _account} =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")
      |> Lightning.ServiceAccountHelpers.with_service_account(["users:read"])

    conn = deploy(conn, document(project))

    assert conn.status == 403
    assert problem_code(conn) == "insufficient_scope"
    refute "from-the-repo" in workflow_names(project.id)
  end
end
