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
        "triggers" => [%{"id" => t, "type" => "webhook"}],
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

  # As the API hands a workflow to update_workflow/3: read again, with the
  # lists a body may replace.
  defp loaded(workflow),
    do: workflow |> Repo.reload!() |> Repo.preload([:jobs, :triggers, :edges])

  # Answers `limit` and tells the test each time the limit is asked.
  defp limit(answer) do
    test = self()

    Mox.stub(MockUsageLimiter, :limit_action, fn action, _context ->
      send(test, {:limit_asked, action.type})
      answer
    end)
  end

  defp refused, do: {:error, :too_many_workflows, %Message{text: "upgrade"}}

  defp enabled(%{"triggers" => [trigger]} = attrs),
    do: Map.put(attrs, "triggers", [Map.put(trigger, "enabled", true)])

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
                 {"does not match the id of the project", [code: :mismatch]}
             ]

      assert Repo.all(Workflow) == []
    end

    test "a trigger sent enabled asks the plan's limit and makes the workflow live; none enabled leaves it a draft",
         %{project: project, user: user} do
      limit(:ok)

      assert {:ok, %Workflow{state: :draft}} =
               Workflows.create_workflow(project, attrs(), user)

      refute_received {:limit_asked, _type}

      assert {:ok, %Workflow{state: :live} = workflow} =
               Workflows.create_workflow(
                 project,
                 enabled(attrs(%{"name" => "on"})),
                 user
               )

      assert_received {:limit_asked, :activate_workflow}
      assert [%{enabled: true}] = Repo.preload(workflow, :triggers).triggers
    end

    test "the plan's limit is asked only of a valid changeset, and its refusal writes nothing",
         %{project: project, user: user} do
      limit(refused())

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Workflows.create_workflow(
                 project,
                 enabled(attrs(%{"name" => ""})),
                 user
               )

      refute_received {:limit_asked, _type}

      assert refused() ==
               Workflows.create_workflow(project, enabled(attrs()), user)

      assert_received {:limit_asked, :activate_workflow}
      assert Repo.all(Workflow) == []
    end
  end

  describe "update_workflow/3" do
    test "turning a stored trigger on asks the plan's limit and makes the workflow live; sending it back unchanged asks nothing; turning it off makes it a draft",
         %{project: project, user: user} do
      limit(refused())

      workflow =
        insert(:simple_workflow, project: project) |> Repo.preload(:triggers)

      [trigger] = workflow.triggers
      Repo.update!(Ecto.Changeset.change(trigger, enabled: false))
      turn_on = %{"triggers" => [%{"id" => trigger.id, "enabled" => true}]}

      assert refused() ==
               Workflows.update_workflow(loaded(workflow), turn_on, user)

      assert_received {:limit_asked, :activate_workflow}

      assert [%{enabled: false}] =
               Repo.preload(Repo.reload!(workflow), :triggers).triggers

      limit(:ok)

      assert {:ok, %Workflow{state: :live}} =
               Workflows.update_workflow(loaded(workflow), turn_on, user)

      assert_received {:limit_asked, :activate_workflow}

      assert {:ok, %Workflow{state: :live}} =
               Workflows.update_workflow(loaded(workflow), turn_on, user)

      refute_received {:limit_asked, _type}

      assert {:ok, %Workflow{state: :draft}} =
               Workflows.update_workflow(
                 loaded(workflow),
                 %{"triggers" => [%{"id" => trigger.id, "enabled" => false}]},
                 user
               )

      assert [%{enabled: false}] =
               Repo.preload(Repo.reload!(workflow), :triggers).triggers
    end

    test "refuses a stated id or project other than the workflow's own, and leaves it as it was",
         %{project: project, user: user} do
      workflow = insert(:simple_workflow, project: project)

      for {key, value, message} <- [
            {"project_id", insert(:project).id,
             "does not match the project id of the workflow"},
            {"id", Ecto.UUID.generate(), "does not match the id of the workflow"}
          ] do
        assert {:error, changeset} =
                 Workflows.update_workflow(
                   workflow,
                   %{key => value, "name" => "moved"},
                   user
                 )

        assert changeset.errors == [
                 {String.to_existing_atom(key), {message, [code: :mismatch]}}
               ]

        assert %Workflow{name: name, project_id: project_id} =
                 Repo.reload!(workflow)

        assert {name, project_id} == {workflow.name, project.id}
      end
    end

    test "takes a stated id or project that is the workflow's own, compared as sent, as v2.20.1 did",
         %{project: project, user: user} do
      workflow = insert(:simple_workflow, project: project)

      assert {:error, %{errors: [id: {_message, [code: :mismatch]}]}} =
               Workflows.update_workflow(
                 workflow,
                 %{"id" => String.upcase(workflow.id)},
                 user
               )

      assert {:ok, %Workflow{name: "renamed"}} =
               Workflows.update_workflow(
                 workflow,
                 %{
                   "id" => workflow.id,
                   "project_id" => project.id,
                   "name" => "renamed"
                 },
                 user
               )
    end
  end
end
