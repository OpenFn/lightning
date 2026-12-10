defmodule LightningWeb.API.V3.Projects.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  import Ecto.Query

  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        name: "intake",
        description: "patients",
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    workflow = insert(:complex_workflow, project: project, name: "flow")
    credential = insert(:credential, user: owner)
    insert(:project_credential, project: project, credential: credential)

    %{
      owner: owner,
      admin: admin,
      project: project,
      workflow: workflow,
      credential: credential
    }
  end

  defp copy(user, project, body \\ nil) do
    conn =
      build_conn()
      |> assign_bearer(user)
      |> put_req_header("content-type", "application/json")

    if body,
      do:
        post(conn, ~p"/api/v3/projects/#{project.id}/copy", Jason.encode!(body)),
      else: post(conn, ~p"/api/v3/projects/#{project.id}/copy")
  end

  test "the owner copies a project into a new one they own, with its workflows and credentials, triggers off",
       %{
         owner: owner,
         project: project,
         workflow: workflow,
         credential: credential
       } do
    conn = copy(owner, project)

    %{"data" => %{"id" => id, "attributes" => attributes}} =
      json_response(conn, 201)

    assert get_resp_header(conn, "location") == ["/api/v3/projects/#{id}"]

    assert %{
             "name" => "intake-copy",
             "description" => "patients",
             "env" => "main"
           } = attributes

    assert %Project{parent_id: nil} = Repo.get!(Project, id)

    assert [%ProjectUser{user_id: user_id, role: :owner}] =
             Repo.all(from pu in ProjectUser, where: pu.project_id == ^id)

    assert user_id == owner.id

    [copied] =
      Repo.all(from w in Workflow, where: w.project_id == ^id)
      |> Repo.preload([:jobs, :triggers, :edges])

    original = Repo.preload(workflow, [:jobs, :triggers, :edges])

    assert copied.name == "flow"
    assert copied.id != workflow.id
    assert length(copied.jobs) == length(original.jobs)
    assert length(copied.edges) == length(original.edges)
    assert Enum.all?(copied.triggers, &(not &1.enabled))

    assert Repo.get_by(ProjectCredential,
             project_id: id,
             credential_id: credential.id
           )
  end

  test "takes a name and description", %{owner: owner, project: project} do
    assert %{
             "data" => %{
               "attributes" => %{
                 "name" => "intake-two",
                 "description" => "second"
               }
             }
           } =
             owner
             |> copy(project, %{
               data: %{
                 type: "projects",
                 attributes: %{name: "Intake Two", description: "second"}
               }
             })
             |> json_response(201)
  end

  test "an admin is refused", %{admin: admin, project: project} do
    admin |> copy(project) |> assert_problem(403, :forbidden)
  end

  test "a non-collaborator is refused", %{project: project} do
    insert(:user) |> copy(project) |> assert_problem(403, :forbidden)
  end

  test "the service account is refused", %{conn: conn, project: project} do
    {conn, _} = with_service_account(conn, ["projects:write"])

    conn
    |> post(~p"/api/v3/projects/#{project.id}/copy")
    |> assert_problem(403, :forbidden)
  end

  test "a project scheduled for deletion is refused", %{
    owner: owner,
    project: project
  } do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    owner |> copy(project) |> assert_problem(409, :scheduled_for_deletion)
  end
end
