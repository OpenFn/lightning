defmodule LightningWeb.API.V3.Projects.DeletingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories

  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  defp as(conn, user),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  setup do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    workflow = insert(:workflow, project: project)
    trigger = insert(:trigger, workflow: workflow, type: :webhook, enabled: true)

    %{owner: owner, admin: admin, project: project, trigger: trigger}
  end

  test "the owner schedules a main project's deletion: triggers stop, collaborators are emailed and lose access",
       %{
         conn: conn,
         owner: owner,
         admin: admin,
         project: project,
         trigger: trigger
       } do
    response =
      conn
      |> as(owner)
      |> delete(~p"/api/v3/projects/#{project.id}")
      |> json_response(202)

    assert %{
             "data" => %{
               "id" => id,
               "attributes" => %{"scheduled_deletion" => at}
             }
           } =
             response

    assert id == project.id
    refute is_nil(at)

    assert %Project{scheduled_deletion: %DateTime{}} =
             Repo.get(Project, project.id)

    assert %Trigger{enabled: false} = Repo.get(Trigger, trigger.id)

    for %{email: address} <- [owner, admin] do
      assert_received {:email,
                       %{
                         subject: "Project scheduled for deletion",
                         to: [{_, ^address}]
                       }}
    end

    conn
    |> as(admin)
    |> get(~p"/api/v3/projects/#{project.id}")
    |> assert_problem(409, :scheduled_for_deletion, [])
  end

  test "the owner deletes a sandbox at once, with its own sandboxes",
       %{conn: conn, owner: owner, project: parent} do
    sandbox =
      insert(:project,
        parent: parent,
        project_users: [%{user: owner, role: :owner}]
      )

    nested = insert(:project, parent: sandbox)

    conn = conn |> as(owner) |> delete(~p"/api/v3/projects/#{sandbox.id}")

    assert response(conn, 204) == ""
    assert Repo.get(Project, sandbox.id) == nil
    assert Repo.get(Project, nested.id) == nil
    assert Repo.get(Project, parent.id)
  end

  test "an admin and a non-member get 403 for an existing, unknown or malformed id",
       %{conn: conn, admin: admin, project: project} do
    for user <- [admin, insert(:user)],
        id <- [project.id, Ecto.UUID.generate(), "nope"] do
      conn
      |> as(user)
      |> delete(~p"/api/v3/projects/#{id}")
      |> assert_problem(403, :forbidden, [])
    end

    assert %Project{scheduled_deletion: nil} = Repo.get(Project, project.id)
  end

  test "a project already scheduled for deletion answers 409",
       %{conn: conn, owner: owner, project: project} do
    project
    |> Ecto.Changeset.change(
      scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    conn
    |> as(owner)
    |> delete(~p"/api/v3/projects/#{project.id}")
    |> assert_problem(409, :scheduled_for_deletion, [])
  end
end
