Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project01Test do
  @moduledoc "PROJECT-01: User can create a project."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  defp create(conn, id, body), do: json(conn, "PUT", "/api/projects/#{id}", body)

  @tag story: "PROJECT-01", story_line: "story"
  test "PROJECT-01 story a user can create a project under a new id" do
    owner = insert(:user)
    id = Ecto.UUID.generate()

    body =
      pat(superuser())
      |> create(id, %{
        "name" => "created-project",
        "description" => "made over the API",
        "members" => [%{"email" => owner.email, "role" => "owner"}],
        "notify" => false
      })
      |> json_body(201)

    assert body["data"]["id"] == id
    assert body["data"]["type"] == "projects"
    assert body["data"]["attributes"]["name"] == "created-project"
    assert body["data"]["attributes"]["description"] == "made over the API"

    project = Repo.get!(Project, id)
    assert project.name == "created-project"
  end

  @tag story: "PROJECT-01", story_line: "req:1"
  test "PROJECT-01 req:1 the creator becomes the new project's owner" do
    creator = insert(:user)
    id = Ecto.UUID.generate()

    pat(creator)
    |> create(id, %{"name" => "my-own-project"})
    |> json_body(201)

    assert %ProjectUser{role: :owner} =
             Repo.get_by(ProjectUser, project_id: id, user_id: creator.id)
  end

  @tag story: "PROJECT-01", story_line: "cross:auth.missing_grant"
  test "PROJECT-01 cross:auth.missing_grant a token without projects:write can't create a project" do
    id = Ecto.UUID.generate()

    service_account_without_grant()
    |> create(id, %{"name" => "not-created"})
    |> assert_insufficient_scope()

    refute Repo.get(Project, id)
  end
end
