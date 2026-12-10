defmodule LightningWeb.API.Projects.StoriesTest do
  @moduledoc """
  What a person can do to a project through the routes that create, list,
  edit, export and deploy it.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.API.ProvisioningHelpers, only: [valid_payload: 1]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collaboration.WorkflowReconciler
  alias Lightning.Repo

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  describe "creating" do
    test "any person creates a project and becomes its owner", %{conn: conn} do
      user = insert(:user)

      conn =
        conn
        |> with_pat(user)
        |> post_v3_project(%{"name" => "Malaria Programme"})

      %{"data" => %{"id" => id}} = json_response(conn, 201)
      assert members_of(id) == [{user.email, :owner}]
    end
  end

  describe "listing" do
    test "a viewer lists only the projects they belong to", %{conn: conn} do
      viewer = insert(:user)

      mine =
        insert(:project,
          name: "mine",
          project_users: [%{user: viewer, role: :viewer}]
        )

      insert(:project, name: "other")

      conn = conn |> with_pat(viewer) |> get(~p"/api/projects")

      assert Enum.map(json_response(conn, 200)["data"], & &1["id"]) == [mine.id]
    end
  end

  describe "editing" do
    test "an admin changes the name and description; a viewer can't",
         %{conn: conn} do
      [admin, viewer] = insert_list(2, :user)

      project =
        insert(:project,
          name: "before",
          project_users: [
            %{user: admin, role: :admin},
            %{user: viewer, role: :viewer}
          ]
        )

      body = %{"name" => "after", "description" => "Renamed"}

      refused = conn |> with_pat(viewer) |> put_project(project.id, body)
      assert_problem(refused, 403, :forbidden, [])

      conn = conn |> with_pat(admin) |> put_project(project.id, body)

      assert %{"name" => "after", "description" => "Renamed"} =
               json_response(conn, 200)["data"]["attributes"]
    end

    test "a sandbox's changes stay with the sandbox", %{conn: conn} do
      owner = insert(:user)

      parent =
        insert(:project,
          name: "parent",
          description: "Parent",
          project_users: [%{user: owner, role: :owner}]
        )

      sandbox =
        insert(:project,
          name: "staging",
          parent: parent,
          project_users: [%{user: owner, role: :owner}]
        )

      conn =
        conn
        |> with_pat(owner)
        |> put_project(sandbox.id, %{"name" => "qa", "description" => "QA"})

      assert json_response(conn, 200)
      assert %{name: "qa", description: "QA"} = Repo.reload!(sandbox)
      assert %{name: "parent", description: "Parent"} = Repo.reload!(parent)
    end
  end

  describe "downloading as YAML" do
    test "a viewer downloads the project", %{conn: conn} do
      viewer = insert(:user)

      project =
        insert(:project,
          name: "acme",
          project_users: [%{user: viewer, role: :viewer}]
        )

      insert(:simple_workflow, project: project, name: "intake")

      conn =
        conn
        |> with_pat(viewer)
        |> get(~p"/api/provision/yaml?id=#{project.id}")

      assert response_content_type(conn, :yaml) =~ "text/yaml"
      assert response(conn, 200) =~ "intake"
    end
  end

  describe "deploying a provisioning document" do
    test "an admin updates the project, and workflows open in the editor are reset",
         %{conn: conn} do
      admin = insert(:user)

      project =
        insert(:project,
          name: "acme",
          project_users: [%{user: admin, role: :admin}]
        )

      %{body: body, workflow_id: workflow_id} = valid_payload(project.id)
      :ok = WorkflowReconciler.subscribe(workflow_id)

      conn =
        conn |> with_pat(admin) |> post(~p"/api/provision", Jason.encode!(body))

      assert json_response(conn, 201)

      assert Repo.get!(Lightning.Workflows.Workflow, workflow_id).project_id ==
               project.id

      assert_receive %WorkflowReconciler.ReconcileRequested{
        workflow_id: ^workflow_id
      }
    end

    test "creating a new project needs a superuser", %{conn: conn} do
      person = insert(:user)
      superuser = insert(:user, role: :superuser)
      %{body: body, project_id: project_id} = valid_payload(nil)

      refused =
        conn |> with_pat(person) |> post(~p"/api/provision", Jason.encode!(body))

      assert_problem(refused, 403, :forbidden, [])

      created =
        conn
        |> with_pat(superuser)
        |> post(~p"/api/provision", Jason.encode!(body))

      assert json_response(created, 201)
      assert members_of(project_id) == [{superuser.email, :owner}]
    end

    test "the service account is refused", %{conn: conn} do
      project = insert(:project, name: "acme")
      %{body: body} = valid_payload(project.id)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn = post(conn, ~p"/api/provision", Jason.encode!(body))
      assert_problem(conn, 403, :forbidden, [])
    end

    test "a workflow marked for deletion is removed, and one sent as it is stays",
         %{conn: conn} do
      admin = insert(:user)

      project =
        insert(:project,
          name: "acme",
          project_users: [%{user: admin, role: :admin}]
        )

      %{body: body, workflow_id: kept_id} = valid_payload(project.id)
      removed_id = Ecto.UUID.generate()
      job_id = Ecto.UUID.generate()

      removed = %{
        "id" => removed_id,
        "name" => "removed",
        "jobs" => [
          %{
            "id" => job_id,
            "name" => "only-job",
            "adaptor" => "@openfn/language-common@latest",
            "body" => "fn(s => s)"
          }
        ],
        "triggers" => [],
        "edges" => []
      }

      first = Map.update!(body, "workflows", &(&1 ++ [removed]))

      deploy =
        &(conn |> with_pat(admin) |> post(~p"/api/provision", Jason.encode!(&1)))

      assert json_response(deploy.(first), 201)

      second =
        Map.update!(
          body,
          "workflows",
          &(&1 ++ [Map.put(removed, "delete", true)])
        )

      assert json_response(deploy.(second), 201)

      assert is_nil(Repo.get!(Lightning.Workflows.Workflow, kept_id).deleted_at)

      refute is_nil(
               Repo.get!(Lightning.Workflows.Workflow, removed_id).deleted_at
             )
    end

    test "a workflow left out of the document is not removed", %{conn: conn} do
      admin = insert(:user)

      project =
        insert(:project,
          name: "acme",
          project_users: [%{user: admin, role: :admin}]
        )

      kept = insert(:simple_workflow, project: project, name: "kept")
      %{body: body} = valid_payload(project.id)

      conn =
        conn |> with_pat(admin) |> post(~p"/api/provision", Jason.encode!(body))

      assert json_response(conn, 201)
      assert is_nil(Repo.reload!(kept).deleted_at)
    end
  end
end
