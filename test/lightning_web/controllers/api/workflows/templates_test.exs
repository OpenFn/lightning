defmodule LightningWeb.API.Workflows.TemplatesTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.AdaptorTestHelpers

  alias Lightning.WorkflowTemplates

  setup :isolated_adaptors

  setup %{conn: conn} do
    ensure_adaptor("@openfn/language-common@latest")

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    [owner, editor, support] = [
      insert(:user),
      insert(:user),
      insert(:user, support_user: true)
    ]

    project =
      insert(:project,
        allow_support_access: true,
        project_users: [
          %{user: owner, role: :owner},
          %{user: editor, role: :editor}
        ]
      )

    workflow = insert(:simple_workflow, name: "to publish", project: project)

    %{
      conn: conn,
      project: project,
      workflow: workflow,
      owner: assign_bearer(conn, owner),
      editor: assign_bearer(conn, editor),
      support: assign_bearer(conn, support)
    }
  end

  describe "publishing" do
    test "a support user publishes a workflow as it is now, then publishing again updates it",
         %{support: conn, workflow: workflow} do
      conn1 =
        put(
          conn,
          ~p"/api/workflows/#{workflow.id}/template",
          Jason.encode!(%{name: "Starter", description: "d", tags: ["a", "b"]})
        )

      assert %{"data" => template} = json_response(conn1, 201)

      assert %{
               "name" => "Starter",
               "description" => "d",
               "tags" => ["a", "b"],
               "workflow_id" => workflow_id
             } = template

      assert workflow_id == workflow.id
      assert template["code"] =~ "name: to publish"

      conn2 =
        put(
          conn,
          ~p"/api/workflows/#{workflow.id}/template",
          Jason.encode!(%{name: "Starter 2"})
        )

      assert %{"data" => %{"id" => id, "name" => "Starter 2"}} =
               json_response(conn2, 200)

      assert id == template["id"]
      assert [_one] = WorkflowTemplates.list_templates()
    end

    test "who may publish: owners and editors are refused, as is anyone for an unknown id",
         %{owner: owner, editor: editor, support: support, workflow: workflow} do
      body = Jason.encode!(%{name: "Nope"})

      for conn <- [owner, editor],
          id <- [workflow.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> put(~p"/api/workflows/#{id}/template", body)
        |> assert_problem(403, :forbidden, [])
      end

      support
      |> put(~p"/api/workflows/#{Ecto.UUID.generate()}/template", body)
      |> assert_problem(403, :forbidden, [])

      assert WorkflowTemplates.list_templates() == []
    end

    test "a template needs a name, and takes no other keys",
         %{support: conn, workflow: workflow} do
      conn
      |> put(
        ~p"/api/workflows/#{workflow.id}/template",
        Jason.encode!(%{code: "x"})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/code",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      conn
      |> put(~p"/api/workflows/#{workflow.id}/template", Jason.encode!(%{}))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/name",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "listing and starting from a template" do
    test "anyone with a token lists templates, filtered by q and tags, paged",
         %{editor: conn} do
      insert(:workflow_template, name: "DHIS2 to FHIR", tags: ["dhis2", "fhir"])
      insert(:workflow_template, name: "CommCare sync", tags: ["commcare"])

      insert(:workflow_template,
        name: "Other",
        description: "fhir bundles",
        tags: ["fhir"]
      )

      names = fn conn ->
        conn
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["name"])
      end

      assert names.(get(conn, ~p"/api/workflow_templates")) ==
               ["CommCare sync", "DHIS2 to FHIR", "Other"]

      assert names.(get(conn, ~p"/api/workflow_templates?q=FHIR")) ==
               ["DHIS2 to FHIR", "Other"]

      assert names.(get(conn, ~p"/api/workflow_templates?tags=fhir,dhis2")) ==
               ["DHIS2 to FHIR"]

      page = get(conn, ~p"/api/workflow_templates?page_size=1&page=2")
      assert names.(page) == ["DHIS2 to FHIR"]

      assert %{"total_entries" => 3, "page_number" => 2, "page_size" => 1} =
               json_response(page, 200)["meta"]
    end

    test "an editor creates a workflow from a published template",
         %{
           support: support,
           editor: editor,
           workflow: workflow,
           project: project
         } do
      %{"data" => %{"id" => template_id}} =
        support
        |> put(
          ~p"/api/workflows/#{workflow.id}/template",
          Jason.encode!(%{name: "Starter"})
        )
        |> json_response(201)

      conn =
        post(
          editor,
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{template_id: template_id, name: "From template"})
        )

      assert %{"workflow" => created} = json_response(conn, 201)
      assert created["name"] == "From template"
      assert length(created["jobs"]) == 1
      assert length(created["triggers"]) == 1
      assert length(created["edges"]) == 1
      refute created["id"] == workflow.id
    end

    test "an unknown template is a 422 not_found entry",
         %{editor: conn, project: project} do
      for id <- [Ecto.UUID.generate(), "nope"] do
        conn
        |> post(
          ~p"/api/projects/#{project.id}/workflows",
          Jason.encode!(%{template_id: id, name: "x"})
        )
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/template_id",
            "code" => "not_found",
            "detail" => "names nothing you can see"
          }
        ])
      end
    end
  end
end
