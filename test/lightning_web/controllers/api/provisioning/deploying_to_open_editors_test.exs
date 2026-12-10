defmodule LightningWeb.API.Provisioning.DeployingToOpenEditorsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProvisioningHelpers
  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collaboration.WorkflowReconciler

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "deploying to a project" do
    setup [:assign_bearer_for_api]

    test "asks every workflow the document names to reset its open editor to what was deployed",
         %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :admin}])
      %{body: body, workflow_id: workflow_id} = valid_payload(project.id)

      assert conn |> post(~p"/api/provision", body) |> json_response(201)

      WorkflowReconciler.subscribe(workflow_id)

      assert conn |> post(~p"/api/provision", body) |> json_response(201)

      assert_receive %WorkflowReconciler.ReconcileRequested{
        workflow_id: ^workflow_id
      }
    end
  end

  describe "deploying with the service account" do
    test "is refused, for an existing project and a new one",
         %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])
      project = insert(:project)

      for project_id <- [project.id, nil] do
        %{body: body} = valid_payload(project_id)

        conn
        |> post(~p"/api/provision", body)
        |> assert_problem(403, :forbidden, [])
      end
    end
  end
end
