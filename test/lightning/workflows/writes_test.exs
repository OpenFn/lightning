defmodule Lightning.Workflows.WritesTest do
  use Lightning.DataCase, async: true

  import Lightning.Factories

  alias Lightning.Extensions.Message
  alias Lightning.Extensions.MockUsageLimiter
  alias Lightning.Workflows
  alias Lightning.Workflows.Workflow

  defp attrs(overrides \\ %{}) do
    [t, j] = for _n <- 1..2, do: Ecto.UUID.generate()

    Map.merge(
      %{
        "name" => "writes",
        "triggers" => [%{"id" => t, "type" => "webhook", "enabled" => true}],
        "jobs" => [%{"id" => j, "name" => "Job 1", "body" => "fn(s => s)"}],
        "edges" => [
          %{
            "source_trigger_id" => t,
            "target_job_id" => j,
            "condition_type" => "always"
          }
        ]
      },
      overrides
    )
  end

  setup do
    Mox.stub(MockUsageLimiter, :limit_action, fn _action, _context -> :ok end)
    %{project: insert(:project), user: insert(:user)}
  end

  describe "create_workflow/3" do
    test "keeps the id the caller chose", %{project: project, user: user} do
      id = Ecto.UUID.generate()

      assert {:ok, %Workflow{id: ^id, project_id: project_id}} =
               Workflows.create_workflow(project, attrs(%{"id" => id}), user)

      assert project_id == project.id
    end

    test "refuses a stated project other than the one it creates in, writing nothing",
         %{project: project, user: user} do
      other = insert(:project)

      assert {:error, changeset} =
               Workflows.create_workflow(
                 project,
                 attrs(%{"project_id" => other.id}),
                 user
               )

      assert changeset.errors == [
               project_id:
                 {"does not match the id in the path", [code: :mismatch]}
             ]

      assert Repo.all(Workflow) == []
    end

    test "refuses a changeset that breaks a rule before the plan's limit is asked",
         %{project: project, user: user} do
      test = self()

      Mox.stub(MockUsageLimiter, :limit_action, fn action, _context ->
        send(test, {:limit_asked, action.type})
        {:error, :too_many_workflows, %Message{text: "upgrade"}}
      end)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Workflows.create_workflow(project, attrs(%{"name" => ""}), user)

      refute_received {:limit_asked, _type}

      assert {:error, :too_many_workflows, %Message{}} =
               Workflows.create_workflow(project, attrs(), user)
    end
  end

  describe "update_workflow/3" do
    test "refuses a stated id or project other than the workflow's own, and leaves it as it was",
         %{project: project, user: user} do
      workflow = insert(:simple_workflow, project: project)

      for {key, value} <- [
            {"project_id", insert(:project).id},
            {"id", Ecto.UUID.generate()}
          ] do
        assert {:error, changeset} =
                 Workflows.update_workflow(
                   workflow,
                   %{key => value, "name" => "moved"},
                   user
                 )

        assert changeset.errors == [
                 {String.to_existing_atom(key),
                  {"does not match the id in the path", [code: :mismatch]}}
               ]

        assert %Workflow{name: name, project_id: project_id} =
                 Repo.reload!(workflow)

        assert {name, project_id} == {workflow.name, project.id}
      end
    end

    test "takes a stated id or project that is the workflow's own, in any case",
         %{project: project, user: user} do
      workflow = insert(:simple_workflow, project: project)

      assert {:ok, %Workflow{name: "renamed"}} =
               Workflows.update_workflow(
                 workflow,
                 %{
                   "id" => String.upcase(workflow.id),
                   "project_id" => project.id,
                   "name" => "renamed"
                 },
                 user
               )
    end
  end
end
