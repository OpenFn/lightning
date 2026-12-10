defmodule LightningWeb.API.V3.Sandboxes.MergingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow

  setup do
    owner = insert(:user)
    editor = insert(:user)
    viewer = insert(:user)

    parent =
      insert(:project,
        name: "main",
        project_users: [
          %{user: owner, role: :owner},
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    {:ok, intake} = save_new_workflow(parent, owner, "intake")
    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    # Membership on the sandbox follows the parent's for these roles.
    for {user, role} <- [{editor, :editor}, {viewer, :viewer}],
        is_nil(Lightning.Projects.get_project_user_role(user, sandbox)),
        do: insert(:project_user, project: sandbox, user: user, role: role)

    %{
      owner: owner,
      editor: editor,
      viewer: viewer,
      parent: parent,
      sandbox: sandbox,
      intake: intake
    }
  end

  defp save_new_workflow(project, actor, name) do
    trigger_id = Ecto.UUID.generate()
    job_id = Ecto.UUID.generate()

    %Workflow{}
    |> Workflow.changeset(%{
      "name" => name,
      "project_id" => project.id,
      "jobs" => [%{"id" => job_id, "name" => "step", "body" => "fn(s => s)"}],
      "triggers" => [
        %{"id" => trigger_id, "type" => "webhook", "enabled" => true}
      ],
      "edges" => [
        %{
          "source_trigger_id" => trigger_id,
          "target_job_id" => job_id,
          "condition_type" => "always"
        }
      ]
    })
    |> Workflows.save_workflow(actor)
  end

  defp edit_body(project, name, actor, body) do
    workflow =
      Workflow
      |> Repo.get_by!(project_id: project.id, name: name)
      |> Repo.preload([:jobs, :triggers, :edges])

    [job] = workflow.jobs

    {:ok, _} =
      workflow
      |> Workflows.change_workflow(%{
        "jobs" => [%{"id" => job.id, "body" => body}]
      })
      |> Workflows.save_workflow(actor)
  end

  defp body_of(project, name) do
    Workflow
    |> Repo.get_by!(project_id: project.id, name: name)
    |> Repo.preload(:jobs)
    |> Map.get(:jobs)
    |> hd()
    |> Map.get(:body)
  end

  defp json_conn(user) do
    build_conn()
    |> assign_bearer(user)
    |> put_req_header("content-type", "application/json")
  end

  defp merge(user, sandbox, attributes, meta \\ nil) do
    document = %{data: %{type: "merges", attributes: attributes}}
    document = if meta, do: Map.put(document, :meta, meta), else: document

    user
    |> json_conn()
    |> post(~p"/api/v3/projects/#{sandbox.id}/merges", Jason.encode!(document))
  end

  describe "GET changes" do
    test "lists what the sandbox adds and changes against its parent",
         %{owner: owner, viewer: viewer, sandbox: sandbox} do
      edit_body(sandbox, "intake", owner, "fn(s => ({...s, x: 1}))")
      {:ok, _} = save_new_workflow(sandbox, owner, "reports")

      %{"data" => data, "meta" => meta} =
        viewer
        |> json_conn()
        |> get(~p"/api/v3/projects/#{sandbox.id}/changes")
        |> json_response(200)

      assert meta == %{"target_id" => sandbox.parent_id, "diverged" => false}

      assert Enum.map(
               data,
               &{&1["attributes"]["name"], &1["attributes"]["change"]}
             ) == [
               {"intake", "changed"},
               {"reports", "added"}
             ]
    end

    test "says when the parent changed since the sandbox was made",
         %{owner: owner, sandbox: sandbox, parent: parent} do
      edit_body(parent, "intake", owner, "fn(s => ({...s, parent: 1}))")

      assert %{
               "meta" => %{"diverged" => true},
               "data" => [%{"attributes" => %{"diverged" => true}}]
             } =
               owner
               |> json_conn()
               |> get(~p"/api/v3/projects/#{sandbox.id}/changes")
               |> json_response(200)
    end

    test "a main project has no changes", %{owner: owner, parent: parent} do
      owner
      |> json_conn()
      |> get(~p"/api/v3/projects/#{parent.id}/changes")
      |> assert_problem(404, :not_found)
    end

    test "a target outside the workspace is a bad parameter", %{
      owner: owner,
      sandbox: sandbox
    } do
      elsewhere = insert(:project, project_users: [%{user: owner, role: :owner}])

      owner
      |> json_conn()
      |> get(
        ~p"/api/v3/projects/#{sandbox.id}/changes?target_id=#{elsewhere.id}"
      )
      |> assert_problem(400, :invalid_parameter)
    end
  end

  describe "SANDBOX-04 merging into another project in the workspace" do
    test "an admin merges, the target gets the changes and the sandbox is scheduled for deletion",
         %{owner: owner, sandbox: sandbox, parent: parent} do
      edit_body(sandbox, "intake", owner, "fn(s => ({...s, merged: true}))")

      %{"data" => data, "meta" => meta} =
        owner |> merge(sandbox, %{target_id: parent.id}) |> json_response(200)

      assert [%{"attributes" => %{"name" => "intake", "change" => "changed"}}] =
               data

      assert meta["target_id"] == parent.id
      assert meta["sandbox_scheduled_deletion"]

      assert body_of(parent, "intake") == "fn(s => ({...s, merged: true}))"

      assert %Project{scheduled_deletion: %DateTime{}} =
               Repo.get!(Project, sandbox.id)
    end

    test "chooses which workflows to bring across", %{
      owner: owner,
      sandbox: sandbox,
      parent: parent
    } do
      edit_body(sandbox, "intake", owner, "fn(s => ({...s, merged: true}))")
      {:ok, reports} = save_new_workflow(sandbox, owner, "reports")

      %{"data" => data} =
        owner
        |> merge(sandbox, %{target_id: parent.id, workflow_ids: [reports.id]})
        |> json_response(200)

      assert [%{"attributes" => %{"name" => "reports"}}] = data
      assert Repo.get_by(Workflow, project_id: parent.id, name: "reports")
      assert body_of(parent, "intake") == "fn(s => s)"
    end

    test "a target that changed since the sandbox was made is refused unless overwrite is confirmed",
         %{owner: owner, sandbox: sandbox, parent: parent} do
      edit_body(parent, "intake", owner, "fn(s => ({...s, parent: 1}))")
      edit_body(sandbox, "intake", owner, "fn(s => ({...s, sandbox: 1}))")

      owner
      |> merge(sandbox, %{target_id: parent.id})
      |> assert_problem(409, :target_diverged)

      assert body_of(parent, "intake") == "fn(s => ({...s, parent: 1}))"

      assert owner
             |> merge(sandbox, %{target_id: parent.id}, %{overwrite: true})
             |> json_response(200)

      assert body_of(parent, "intake") == "fn(s => ({...s, sandbox: 1}))"
    end

    test "an editor of the sandbox who isn't an admin is refused", %{
      editor: editor,
      sandbox: sandbox,
      parent: parent
    } do
      editor
      |> merge(sandbox, %{target_id: parent.id})
      |> assert_problem(403, :forbidden)
    end

    test "needs editor on the target", %{
      owner: owner,
      viewer: viewer,
      sandbox: sandbox,
      parent: parent
    } do
      sandbox_admin = insert(:user)
      insert(:project_user, project: sandbox, user: sandbox_admin, role: :admin)
      insert(:project_user, project: parent, user: sandbox_admin, role: :viewer)

      sandbox_admin
      |> merge(sandbox, %{target_id: parent.id})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/target_id",
          "code" => "no_access",
          "detail" => "needs editor or above on this project"
        }
      ])

      _ = {owner, viewer}
    end

    test "a target outside the workspace, or missing, is a not_found entry", %{
      owner: owner,
      sandbox: sandbox
    } do
      elsewhere = insert(:project, project_users: [%{user: owner, role: :owner}])

      for target_id <- [elsewhere.id, Ecto.UUID.generate(), sandbox.id] do
        owner
        |> merge(sandbox, %{target_id: target_id})
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/data/attributes/target_id",
            "code" => "not_found",
            "detail" => "names nothing you can see"
          }
        ])
      end

      owner
      |> merge(sandbox, %{})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/target_id",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    test "the service account is refused", %{
      conn: conn,
      sandbox: sandbox,
      parent: parent
    } do
      {conn, _} = with_service_account(conn, ["projects:write"])

      conn
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/api/v3/projects/#{sandbox.id}/merges",
        Jason.encode!(%{
          data: %{type: "merges", attributes: %{target_id: parent.id}}
        })
      )
      |> assert_problem(403, :forbidden)
    end

    test "a non-collaborator is refused", %{sandbox: sandbox, parent: parent} do
      insert(:user)
      |> merge(sandbox, %{target_id: parent.id})
      |> assert_problem(403, :forbidden)
    end
  end

  describe "SANDBOX-07 promotion requests" do
    defp promote(user, sandbox),
      do:
        user
        |> json_conn()
        |> post(~p"/api/v3/projects/#{sandbox.id}/promotions")

    test "an editor promotes the sandbox's changes into the parent, as a new version, removals included",
         %{owner: owner, editor: editor, sandbox: sandbox, parent: parent} do
      {:ok, _old} = save_new_workflow(parent, owner, "legacy")
      {:ok, sandbox2} = Sandboxes.provision(parent, owner, %{name: "sb2"})

      if is_nil(Lightning.Projects.get_project_user_role(editor, sandbox2)),
        do: insert(:project_user, project: sandbox2, user: editor, role: :editor)

      edit_body(sandbox2, "intake", owner, "fn(s => ({...s, promoted: true}))")

      legacy = Repo.get_by!(Workflow, project_id: sandbox2.id, name: "legacy")
      {:ok, _} = Workflows.mark_for_deletion(legacy, owner)

      versions_before =
        Repo.aggregate(Lightning.Workflows.WorkflowVersion, :count)

      %{"data" => data, "meta" => %{"target_id" => target_id}} =
        editor |> promote(sandbox2) |> json_response(200)

      assert target_id == parent.id

      assert Enum.map(
               data,
               &{&1["attributes"]["name"], &1["attributes"]["change"]}
             )
             |> Enum.sort() == [
               {"intake", "changed"},
               {"legacy", "removed"}
             ]

      assert body_of(parent, "intake") == "fn(s => ({...s, promoted: true}))"

      legacy_in_parent =
        Repo.get_by(Workflow, project_id: parent.id, name: "legacy")

      assert is_nil(legacy_in_parent) or legacy_in_parent.deleted_at

      assert Repo.aggregate(Lightning.Workflows.WorkflowVersion, :count) >
               versions_before

      assert %Project{scheduled_deletion: nil} = Repo.get!(Project, sandbox2.id)
      _ = sandbox
    end

    test "a sandbox that changes nothing is refused", %{
      editor: editor,
      sandbox: sandbox
    } do
      editor |> promote(sandbox) |> assert_problem(422, :invalid)
    end

    test "a viewer is refused", %{viewer: viewer, sandbox: sandbox} do
      viewer |> promote(sandbox) |> assert_problem(403, :forbidden)
    end

    test "an editor of the sandbox who is only a viewer on the parent is refused",
         %{owner: owner, sandbox: sandbox} do
      user = insert(:user)
      insert(:project_user, project: sandbox, user: user, role: :editor)

      insert(:project_user,
        project: Repo.get!(Project, sandbox.parent_id),
        user: user,
        role: :viewer
      )

      edit_body(sandbox, "intake", owner, "fn(s => ({...s, x: 1}))")

      user |> promote(sandbox) |> assert_problem(403, :forbidden)
    end
  end
end
