defmodule LightningWeb.API.WorkflowStories.HistoryAndTemplatesTest do
  @moduledoc """
  WORKFLOW-08, -32, -34: a job's adaptor docs, a workflow's past versions, and
  publishing and listing templates.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.WorkflowStoriesHelpers

  alias Lightning.Workflows.WorkflowTemplate

  setup do
    project = insert(:project)
    %{project: project, viewer: member(project, :viewer)}
  end

  describe "reading a job's adaptor docs" do
    test "a viewer gets links for the job's adaptor and version", %{
      conn: conn,
      project: project,
      viewer: viewer
    } do
      workflow = workflow_in(project)
      job = hd(workflow.jobs)

      Lightning.Repo.update!(
        Ecto.Changeset.change(job, adaptor: "@openfn/language-http@6.4.0")
      )

      assert conn
             |> as(viewer)
             |> get(~p"/api/projects/#{project.id}/jobs/#{job.id}/adaptor_docs")
             |> json_response(200) == %{
               "adaptor" => %{
                 "specifier" => "@openfn/language-http@6.4.0",
                 "package" => "@openfn/language-http",
                 "version" => "6.4.0",
                 "docs_url" =>
                   "https://docs.openfn.org/adaptors/packages/http-docs",
                 "source_url" =>
                   "https://github.com/OpenFn/adaptors/tree/%40openfn%2Flanguage-http%406.4.0/packages/http/src",
                 "package_url" =>
                   "https://www.npmjs.com/package/@openfn/language-http/v/6.4.0"
               }
             }
    end

    test "a stranger is refused", %{conn: conn, project: project} do
      job = hd(workflow_in(project).jobs)

      conn
      |> as(insert(:user))
      |> get(~p"/api/projects/#{project.id}/jobs/#{job.id}/adaptor_docs")
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "browsing past versions" do
    test "a viewer lists snapshots newest first and opens one", %{
      conn: conn,
      project: project,
      viewer: viewer
    } do
      workflow = workflow_in(project) |> with_snapshot()
      snapshot = Lightning.Workflows.Snapshot.get_current_for(workflow)

      assert %{"data" => [entry], "links" => %{"next" => nil}} =
               conn
               |> as(viewer)
               |> get(~p"/api/workflows/#{workflow.id}/snapshots")
               |> json_response(200)

      assert entry["id"] == snapshot.id
      assert entry["latest"] == true

      assert %{"snapshot" => read} =
               build_conn()
               |> as(viewer)
               |> get(~p"/api/workflows/#{workflow.id}/snapshots/#{snapshot.id}")
               |> json_response(200)

      assert read["lock_version"] == snapshot.lock_version
      assert [%{"body" => body}] = read["jobs"]
      assert body == hd(workflow.jobs).body
    end

    test "another workflow's snapshot is not found", %{
      conn: conn,
      project: project,
      viewer: viewer
    } do
      workflow = workflow_in(project)
      other = workflow_in(project) |> with_snapshot()
      snapshot = Lightning.Workflows.Snapshot.get_current_for(other)

      conn
      |> as(viewer)
      |> get(~p"/api/workflows/#{workflow.id}/snapshots/#{snapshot.id}")
      |> assert_problem(404, :not_found, [])
    end

    test "a viewer lists recorded versions", %{
      conn: conn,
      project: project,
      viewer: viewer
    } do
      workflow = workflow_in(project)

      {:ok, _} =
        Lightning.WorkflowVersions.record_version(
          workflow,
          "a1b2c3d4e5f6",
          "cli"
        )

      assert %{"data" => [%{"hash" => "a1b2c3d4e5f6", "source" => "cli"}]} =
               conn
               |> as(viewer)
               |> get(~p"/api/workflows/#{workflow.id}/versions")
               |> json_response(200)
    end

    test "a stranger is refused, whatever the id", %{
      conn: conn,
      project: project
    } do
      workflow = workflow_in(project)

      for path <- [
            ~p"/api/workflows/#{workflow.id}/snapshots",
            ~p"/api/workflows/#{Ecto.UUID.generate()}/snapshots",
            ~p"/api/workflows/#{workflow.id}/versions"
          ] do
        conn
        |> as(insert(:user))
        |> get(path)
        |> assert_problem(403, :forbidden, [])
      end
    end
  end

  describe "publishing a template" do
    test "a support user publishes, then publishing again updates", %{
      conn: conn,
      project: project
    } do
      Lightning.Repo.update!(
        Ecto.Changeset.change(project, allow_support_access: true)
      )

      workflow = workflow_in(project, name: "to share")
      support = insert(:user, support_user: true)

      publish = fn body ->
        conn
        |> as(support)
        |> put(~p"/api/workflows/#{workflow.id}/template", Jason.encode!(body))
      end

      assert %{
               "data" => %{
                 "name" => "Shared",
                 "code" => code,
                 "tags" => ["dhis2"]
               }
             } =
               publish.(%{name: "Shared", tags: ["dhis2"]}) |> json_response(201)

      assert code =~ "name: to share"

      assert %{"data" => %{"name" => "Shared again"}} =
               publish.(%{name: "Shared again"}) |> json_response(200)

      assert Lightning.Repo.aggregate(WorkflowTemplate, :count) == 1
    end

    test "an owner is refused", %{conn: conn, project: project} do
      workflow = workflow_in(project)
      owner = member(project, :owner)

      conn
      |> as(owner)
      |> put(
        ~p"/api/workflows/#{workflow.id}/template",
        Jason.encode!(%{name: "x"})
      )
      |> assert_problem(403, :forbidden, [])
    end

    test "a template needs a name", %{conn: conn, project: project} do
      workflow = workflow_in(project)
      support = member(project, :editor, %{support_user: true})

      assert %{"code" => "invalid", "errors" => [%{"pointer" => "#/name"}]} =
               conn
               |> as(support)
               |> put(~p"/api/workflows/#{workflow.id}/template", "{}")
               |> json_response(422)
    end
  end

  describe "listing templates" do
    test "pages by name and filters by text and tags", %{
      conn: conn,
      viewer: viewer
    } do
      insert(:workflow_template, name: "DHIS2 to FHIR", tags: ["dhis2", "fhir"])
      insert(:workflow_template, name: "CommCare sync", tags: ["commcare"])

      list = fn query ->
        build_conn()
        |> as(viewer)
        |> get(~p"/api/workflow_templates?#{query}")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["name"])
      end

      assert list.(%{}) == ["CommCare sync", "DHIS2 to FHIR"]
      assert list.(%{q: "fhir"}) == ["DHIS2 to FHIR"]
      assert list.(%{tags: "commcare"}) == ["CommCare sync"]
      assert list.(%{page_size: 1, page: 2}) == ["DHIS2 to FHIR"]
      _ = conn
    end
  end
end
