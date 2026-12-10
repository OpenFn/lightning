defmodule LightningWeb.API.Projects.ExistingRoutesTest do
  @moduledoc """
  What the project routes that already existed promise about creating,
  listing, editing, exporting and deploying a project, checked as a client
  sees it.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    user = insert(:user)
    token = Lightning.Accounts.generate_api_token(user)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")

    {:ok, conn: conn, user: user}
  end

  defp project_with(user, role, attrs \\ []) do
    insert(:project, [project_users: [%{user: user, role: role}]] ++ attrs)
  end

  describe "creating" do
    test "any person creates a project and becomes its owner", %{
      conn: conn,
      user: user
    } do
      body =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v3/projects", %{
          data: %{type: "projects", attributes: %{name: "my-project"}}
        })
        |> json_response(201)

      project =
        body["data"]["id"]
        |> Projects.get_project!()
        |> Repo.preload(:project_users)

      assert [%{user_id: user_id, role: :owner}] = project.project_users
      assert user_id == user.id
    end
  end

  describe "listing" do
    test "a viewer lists the projects they belong to, and no others", %{
      conn: conn,
      user: user
    } do
      mine = project_with(user, :viewer)
      _not_mine = insert(:project)

      body = conn |> get(~p"/api/projects") |> json_response(200)

      assert Enum.map(body["data"], & &1["id"]) == [mine.id]
    end
  end

  describe "editing" do
    test "an admin edits the name and description", %{conn: conn, user: user} do
      project = project_with(user, :admin)

      conn
      |> put(~p"/api/projects/#{project}", %{
        name: "renamed",
        description: "new words"
      })
      |> json_response(200)

      project = Repo.reload!(project)
      assert {project.name, project.description} == {"renamed", "new words"}
    end

    test "an edit to a sandbox stays with the sandbox", %{
      conn: conn,
      user: user
    } do
      parent = project_with(user, :owner, name: "parent", description: "p")
      sandbox = project_with(user, :admin, parent: parent, name: "sb")

      conn
      |> put(~p"/api/projects/#{sandbox}", %{
        name: "sb-renamed",
        description: "sandbox only"
      })
      |> json_response(200)

      assert Repo.reload!(sandbox).name == "sb-renamed"
      parent = Repo.reload!(parent)
      assert {parent.name, parent.description} == {"parent", "p"}
    end

    test "an editor is forbidden", %{conn: conn, user: user} do
      project = project_with(user, :editor)

      conn = put(conn, ~p"/api/projects/#{project}", %{name: "nope"})
      assert json_response(conn, 403)["code"] == "forbidden"
    end
  end

  describe "exporting as YAML" do
    test "a viewer downloads the project as YAML", %{conn: conn, user: user} do
      project = project_with(user, :viewer)
      insert(:simple_workflow, project: project)

      conn = get(conn, ~p"/api/provision/yaml?id=#{project.id}")

      assert response(conn, 200) =~ "name: #{project.name}"
      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "text/yaml"
    end
  end

  describe "deploying" do
    test "an admin updates a project from a provisioning document", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :admin)

      conn
      |> post(~p"/api/provision", document(project.id, project.name))
      |> json_response(201)

      assert [%{name: "deployed"}] =
               Repo.preload(project, :workflows, force: true).workflows
    end

    test "a person who isn't a superuser can't create a project", %{
      conn: conn
    } do
      id = Ecto.UUID.generate()

      conn = post(conn, ~p"/api/provision", document(id, "brand-new"))

      assert json_response(conn, 403)["code"] == "forbidden"
      refute Projects.get_project(id)
    end

    test "a superuser creates a new project", %{conn: conn} do
      %{conn: conn} = assign_bearer_for_api(%{conn: conn, login_as: "superuser"})
      id = Ecto.UUID.generate()

      conn
      |> post(~p"/api/provision", document(id, "brand-new"))
      |> json_response(201)

      assert Projects.get_project(id)
    end

    test "the service account is refused", %{conn: conn, user: user} do
      project = project_with(user, :admin)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn = post(conn, ~p"/api/provision", document(project.id, project.name))

      assert json_response(conn, 403)["code"] == "forbidden"
    end
  end

  describe "a token without the grant" do
    test "is refused on the settings routes with insufficient_scope", %{
      conn: conn,
      user: user
    } do
      project = project_with(user, :owner)
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      for {verb, path} <- [
            {:put, ~p"/api/projects/#{project}/data_retention"},
            {:put, ~p"/api/projects/#{project}/mfa_requirement"},
            {:put, ~p"/api/projects/#{project}/support_access"},
            {:delete, ~p"/api/projects/#{project}"}
          ] do
        conn = dispatch(conn, @endpoint, verb, path, %{})

        assert json_response(conn, 403)["code"] == "insufficient_scope",
               "#{verb} #{path}"
      end
    end
  end

  defp document(id, name) do
    workflow_id = Ecto.UUID.generate()
    job_id = Ecto.UUID.generate()
    trigger_id = Ecto.UUID.generate()

    %{
      "id" => id,
      "name" => name,
      "workflows" => [
        %{
          "id" => workflow_id,
          "name" => "deployed",
          "jobs" => [
            %{
              "id" => job_id,
              "name" => "job-one",
              "adaptor" => "@openfn/language-common@latest",
              "body" => "fn(s => s)"
            }
          ],
          "triggers" => [%{"id" => trigger_id, "type" => "webhook"}],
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
end
