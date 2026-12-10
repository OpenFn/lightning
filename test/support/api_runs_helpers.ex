defmodule LightningWeb.ApiRunsHelpers do
  @moduledoc """
  Builders for the API tests of running workflows: starting a work order by
  hand, cancelling and retrying runs, reading steps and dataclips.
  """
  import Lightning.Factories
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  @doc """
  A saved workflow in `project`: a webhook trigger leading to `first`, which
  leads to `second`. Returns the records in a map.
  """
  def ran_workflow(project) do
    workflow = insert(:workflow, project: project)
    trigger = insert(:trigger, workflow: workflow, type: :webhook)
    first = insert(:job, workflow: workflow, name: "first")
    second = insert(:job, workflow: workflow, name: "second")

    insert(:edge,
      workflow: workflow,
      source_trigger: trigger,
      target_job: first,
      condition_type: :always
    )

    insert(:edge,
      workflow: workflow,
      source_job: first,
      target_job: second,
      condition_type: :on_job_success
    )

    workflow = with_snapshot(workflow)

    %{workflow: workflow, trigger: trigger, first: first, second: second}
  end

  @doc """
  A finished run of `ran_workflow/1`'s workflow, with a step for each job.
  `state` is the run's state.
  """
  def finished_run(project, records, state \\ :success) do
    %{workflow: workflow, trigger: trigger, first: first, second: second} =
      records

    input = insert(:dataclip, project: project, body: %{"n" => 1})
    middle = insert(:dataclip, project: project, type: :step_result)

    work_order =
      insert(:workorder, workflow: workflow, trigger: trigger, dataclip: input)

    run =
      insert(:run,
        work_order: work_order,
        dataclip: input,
        starting_trigger: trigger,
        state: state
      )

    step_one =
      insert(:step,
        job: first,
        input_dataclip: input,
        output_dataclip: middle,
        started_at: ~U[2024-01-01 10:00:00.000000Z],
        finished_at: ~U[2024-01-01 10:00:01.000000Z],
        exit_reason: "success",
        runs: [run]
      )

    step_two =
      insert(:step,
        job: second,
        input_dataclip: middle,
        started_at: ~U[2024-01-01 10:00:02.000000Z],
        finished_at: ~U[2024-01-01 10:00:03.000000Z],
        exit_reason: "success",
        runs: [run]
      )

    %{
      run: run,
      work_order: work_order,
      input: input,
      middle: middle,
      step_one: step_one,
      step_two: step_two
    }
  end

  @doc """
  Conns for callers of a project's run routes, each `{label, conn}`: a viewer,
  a stranger, and the service account. `member` is a conn bearing any person's token.
  """
  def refused_callers(member, project) do
    viewer = insert(:user)
    insert(:project_user, project: project, user: viewer, role: :viewer)
    stranger = insert(:user)

    {service_account, _account} =
      with_service_account(member, ["projects:write"])

    [
      viewer: assign_bearer(member, viewer),
      stranger: assign_bearer(member, stranger),
      service_account: service_account
    ]
  end

  @doc "A conn bearing the token of a project `role` on `project`."
  def as_role(conn, project, role) do
    user = insert(:user)
    insert(:project_user, project: project, user: user, role: role)
    {assign_bearer(conn, user), user}
  end
end
