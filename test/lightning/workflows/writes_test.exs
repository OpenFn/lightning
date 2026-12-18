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

  # As the API hands a workflow to update_workflow/4: read again, with the
  # lists a body may replace.
  defp loaded(workflow),
    do: workflow |> Repo.reload!() |> Repo.preload([:jobs, :triggers, :edges])

  defp not_by_save,
    do:
      {"can't be turned on by saving the workflow; turn the workflow on instead",
       [code: :not_allowed]}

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

    test "refuses a trigger sent enabled, without asking the plan's limit",
         %{project: project, user: user} do
      test = self()

      Mox.stub(MockUsageLimiter, :limit_action, fn action, _context ->
        send(test, {:limit_asked, action.type})
        :ok
      end)

      %{"triggers" => [trigger]} = attrs = attrs()

      attrs =
        Map.put(attrs, "triggers", [Map.put(trigger, "enabled", true)])

      assert {:error, %Ecto.Changeset{changes: %{triggers: [refused]}}} =
               Workflows.create_workflow(project, attrs, user)

      assert refused.errors == [enabled: not_by_save()]
      assert Repo.all(Workflow) == []

      assert {:ok, %Workflow{}} =
               Workflows.create_workflow(project, attrs(), user)

      refute_received {:limit_asked, _type}
    end

    test "with may_enable, as the 2022-03-01 API saves, enables a trigger under the plan's limit, asked only of a valid changeset",
         %{project: project, user: user} do
      test = self()

      Mox.stub(MockUsageLimiter, :limit_action, fn action, _context ->
        send(test, {:limit_asked, action.type})
        {:error, :too_many_workflows, %Message{text: "upgrade"}}
      end)

      %{"triggers" => [trigger]} = attrs = attrs()

      enabling =
        Map.put(attrs, "triggers", [Map.put(trigger, "enabled", true)])

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Workflows.create_workflow(
                 project,
                 Map.put(enabling, "name", ""),
                 user,
                 may_enable: true
               )

      refute_received {:limit_asked, _type}

      assert {:error, :too_many_workflows, %Message{}} =
               Workflows.create_workflow(project, enabling, user,
                 may_enable: true
               )

      assert_received {:limit_asked, :activate_workflow}
    end
  end

  describe "update_workflow/3" do
    test "refuses turning a stored trigger on, sends a stored enabled one back unchanged, and lets one be turned off",
         %{project: project, user: user} do
      off = insert(:simple_workflow, project: project) |> Repo.preload(:triggers)
      [trigger] = off.triggers
      Repo.update!(Ecto.Changeset.change(trigger, enabled: false))

      assert {:error, %Ecto.Changeset{changes: %{triggers: [refused]}}} =
               Workflows.update_workflow(
                 loaded(off),
                 %{"triggers" => [%{"id" => trigger.id, "enabled" => true}]},
                 user
               )

      assert refused.errors == [enabled: not_by_save()]

      assert [%{enabled: false}] =
               Repo.preload(Repo.reload!(off), :triggers).triggers

      on = insert(:simple_workflow, project: project) |> Repo.preload(:triggers)
      [enabled] = on.triggers
      assert enabled.enabled

      assert {:ok, _workflow} =
               Workflows.update_workflow(
                 on,
                 %{"triggers" => [%{"id" => enabled.id, "enabled" => true}]},
                 user
               )

      assert {:ok, _workflow} =
               Workflows.update_workflow(
                 loaded(on),
                 %{"triggers" => [%{"id" => enabled.id, "enabled" => false}]},
                 user
               )

      assert [%{enabled: false}] =
               Repo.preload(Repo.reload!(on), :triggers).triggers
    end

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
