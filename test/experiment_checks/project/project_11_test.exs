Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project11Test do
  @moduledoc "PROJECT-11: Admin can create or update a project from a provisioning document."
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  alias Lightning.Channels.Channel
  alias Lightning.Collections.Collection
  alias Lightning.Projects.Project
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  defp deploy(conn, document), do: json(conn, "POST", "/api/provision", document)

  defp workflow_doc(name) do
    job_id = Ecto.UUID.generate()
    trigger_id = Ecto.UUID.generate()

    %{
      "id" => Ecto.UUID.generate(),
      "name" => name,
      "jobs" => [
        %{
          "id" => job_id,
          "name" => "#{name}-job",
          "adaptor" => "@openfn/language-common@latest",
          "body" => "fn(s => s)"
        }
      ],
      "triggers" => [%{"id" => trigger_id, "type" => "webhook", "enabled" => true}],
      "edges" => [
        %{
          "id" => Ecto.UUID.generate(),
          "source_trigger_id" => trigger_id,
          "target_job_id" => job_id,
          "condition_type" => "always"
        }
      ]
    }
  end

  defp document(id, name, workflows, extra \\ %{}),
    do: Map.merge(%{"id" => id, "name" => name, "workflows" => workflows}, extra)

  defp live_workflow(id),
    do: Repo.one(from w in Workflow, where: w.id == ^id and is_nil(w.deleted_at))

  defp request(conn, project),
    do:
      deploy(
        conn,
        document(project.id, Map.get(project, :name) || "unknown", [
          workflow_doc("refused-workflow")
        ])
      )

  defp refused_workflow_written?,
    do: Repo.exists?(from w in Workflow, where: w.name == "refused-workflow")

  @tag story: "PROJECT-11", story_line: "story"
  test "PROJECT-11 story an admin updates a project from a provisioning document" do
    admin = insert(:user)
    project = project_with([{admin, :admin}, {insert(:user), :owner}])
    workflow = workflow_doc("deployed-workflow")

    conn = pat(admin) |> deploy(document(project.id, project.name, [workflow]))

    body = json_body(conn, 201)
    assert body["data"]["id"] == project.id

    assert [location] = Plug.Conn.get_resp_header(conn, "location")
    assert location =~ "/api/provision/#{project.id}"

    assert %Workflow{project_id: project_id, name: "deployed-workflow"} =
             live_workflow(workflow["id"])

    assert project_id == project.id
  end

  @tag story: "PROJECT-11", story_line: "req:1"
  test "PROJECT-11 req:1 creating a new project needs a superuser" do
    user = insert(:user)
    project_with([{user, :owner}])
    id = Ecto.UUID.generate()

    pat(user)
    |> deploy(document(id, "new-from-document", [workflow_doc("wf")]))
    |> assert_problem(403, "forbidden")

    refute Repo.get(Project, id)
  end

  @tag story: "PROJECT-11", story_line: "req:2"
  test "PROJECT-11 req:2 workflows, channels and collections are created or updated, and records are removed only when marked for deletion" do
    admin = insert(:user)
    project = project_with([{admin, :admin}, {insert(:user), :owner}])

    doomed = workflow_doc("doomed-workflow")
    kept = workflow_doc("kept-workflow")
    collection = %{"id" => Ecto.UUID.generate(), "name" => "deployed-collection"}

    channel = %{
      "id" => Ecto.UUID.generate(),
      "name" => "deployed-channel",
      "destination_url" => "https://example.com/deployed"
    }

    pat(admin)
    |> deploy(
      document(project.id, project.name, [doomed, kept], %{
        "collections" => [collection],
        "channels" => [channel]
      })
    )
    |> json_body(201)

    for wf <- [doomed, kept], do: assert(live_workflow(wf["id"]))
    assert %Collection{project_id: pid} = Repo.get(Collection, collection["id"])
    assert pid == project.id
    assert %Channel{project_id: ^pid} = Repo.get(Channel, channel["id"])

    # Second deploy: one workflow marked for deletion and one renamed. The
    # collection and channel are left out of the document, not marked, so
    # they stay. (Every workflow is sent, as the spec asks.)
    pat(admin)
    |> deploy(
      document(project.id, project.name, [
        Map.put(doomed, "delete", true),
        Map.put(kept, "name", "kept-workflow-renamed")
      ])
    )
    |> json_body(201)

    refute live_workflow(doomed["id"])
    assert live_workflow(kept["id"]).name == "kept-workflow-renamed"
    assert Repo.get(Collection, collection["id"])
    assert Repo.get(Channel, channel["id"])
  end

  @tag story: "PROJECT-11", story_line: "scen:actor.superuser"
  test "PROJECT-11 scen:actor.superuser a superuser can also create a new project" do
    id = Ecto.UUID.generate()
    workflow = workflow_doc("first-workflow")

    body =
      pat(superuser())
      |> deploy(document(id, "created-from-document", [workflow]))
      |> json_body(201)

    assert body["data"]["id"] == id
    assert %Project{name: "created-from-document"} = Repo.get(Project, id)
    assert live_workflow(workflow["id"]).project_id == id
  end

  @tag story: "PROJECT-11", story_line: "scen:actor.service_account"
  test "PROJECT-11 scen:actor.service_account the service account is refused" do
    project = project_with([{insert(:user), :owner}])

    for target <- [project, %{id: Ecto.UUID.generate()}] do
      service_account(["projects:write"])
      |> request(target)
      |> assert_problem(403, "forbidden")
    end

    refute refused_workflow_written?()
  end

  @tag story: "PROJECT-11", story_line: "cross:role.none"
  test "PROJECT-11 cross:role.none a non-collaborator is refused as if the project weren't there" do
    check_role_none(&request/2)
    refute refused_workflow_written?()
  end

  @tag story: "PROJECT-11", story_line: "cross:auth.mfa_missing"
  test "PROJECT-11 cross:auth.mfa_missing an admin without MFA is refused on a project that requires it" do
    check_mfa_missing(&request/2, :admin)
    refute refused_workflow_written?()
  end

  @tag story: "PROJECT-11", story_line: "cross:project.scheduled_for_deletion"
  test "PROJECT-11 cross:project.scheduled_for_deletion an admin can't deploy to a project scheduled for deletion" do
    check_scheduled(&request/2, :admin)
    refute refused_workflow_written?()
  end

  @tag story: "PROJECT-11", story_line: "cross:auth.missing_grant"
  test "PROJECT-11 cross:auth.missing_grant a token without projects:write can't deploy" do
    check_missing_grant(&request/2)
    refute refused_workflow_written?()
  end
end
