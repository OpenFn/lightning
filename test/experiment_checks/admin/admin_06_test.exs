Code.require_file("admin_helpers.ex", __DIR__)

defmodule LightningWeb.ExperimentChecks.Admin.Admin06Test do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Admin.Helpers

  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo

  # ADMIN-06: Superuser can create a project for other users. Over the API:
  # PUT /api/projects/:id on a free id, with a superuser's personal access
  # token or a service account holding projects:write.

  defp members_of(project_id) do
    from(pu in ProjectUser,
      where: pu.project_id == ^project_id,
      select: {pu.user_id, pu.role}
    )
    |> Repo.all()
  end

  @tag story: "ADMIN-06", story_line: "story"
  test "ADMIN-06 story a superuser creates a project owned by another user" do
    superuser = insert(:user, role: :superuser)
    owner = insert(:user)
    editor = insert(:user)
    id = Ecto.UUID.generate()

    resp =
      superuser
      |> pat_conn()
      |> put("/api/projects/#{id}", %{
        "name" => "for-other-users",
        "description" => "Made by a superuser",
        "members" => [
          %{"email" => owner.email, "role" => "owner"},
          %{"email" => editor.email, "role" => "editor"}
        ],
        "notify" => false
      })

    assert %{"data" => data} = json_response(resp, 201)
    assert data["id"] == id
    assert data["type"] == "projects"
    assert data["attributes"]["name"] == "for-other-users"

    members =
      data["attributes"]["members"] |> Map.new(&{&1["email"], &1["role"]})

    assert members == %{owner.email => "owner", editor.email => "editor"}

    assert Repo.get(Project, id).name == "for-other-users"

    assert Enum.sort(members_of(id)) ==
             Enum.sort([{owner.id, :owner}, {editor.id, :editor}])
  end

  @tag story: "ADMIN-06", story_line: "scen:actor.service_account"
  test "ADMIN-06 scen:actor.service_account the service account creates a project for a user" do
    owner = insert(:user)
    id = Ecto.UUID.generate()

    resp =
      ["projects:write"]
      |> service_account_conn()
      |> put("/api/projects/#{id}", %{
        "name" => "service-made",
        "members" => [%{"email" => owner.email, "role" => "owner"}],
        "notify" => false
      })

    assert %{"data" => data} = json_response(resp, 201)
    assert data["id"] == id
    assert data["attributes"]["name"] == "service-made"
    assert members_of(id) == [{owner.id, :owner}]
  end

  @tag story: "ADMIN-06", story_line: "cross:role.none"
  test "ADMIN-06 cross:role.none a user who isn't a superuser can't create a project" do
    plain = insert(:user)
    id = Ecto.UUID.generate()

    resp =
      plain
      |> pat_conn()
      |> put("/api/projects/#{id}", %{
        "name" => "not-allowed",
        "members" => [%{"email" => plain.email, "role" => "owner"}]
      })

    assert resp.status == 403
    assert code(resp) == "forbidden"
    refute Repo.get(Project, id)
  end

  @tag story: "ADMIN-06", story_line: "cross:auth.missing_grant"
  test "ADMIN-06 cross:auth.missing_grant a token without projects:write is refused" do
    owner = insert(:user)
    id = Ecto.UUID.generate()

    resp =
      ["users:write"]
      |> service_account_conn()
      |> put("/api/projects/#{id}", %{
        "name" => "no-grant",
        "members" => [%{"email" => owner.email, "role" => "owner"}]
      })

    assert resp.status == 403
    assert code(resp) == "insufficient_scope"
    assert body(resp)["scope"] == "projects:write"
    refute Repo.get(Project, id)
  end
end
