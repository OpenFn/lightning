defmodule Lightning.WebAndWorkerTest do
  use LightningWeb.ConnCase, async: false

  import Ecto.Query
  import Lightning.AdaptorTestHelpers
  import Lightning.Factories
  import Mox

  alias Lightning.Runs
  alias Lightning.Runs.Events
  alias Lightning.Invocation
  alias Lightning.Repo
  alias Lightning.Runtime.RuntimeManager
  alias Lightning.WorkOrders
  alias Lightning.Workflows.Snapshot
  alias Lightning.Workflows.Triggers.WebhookResponseConfig

  setup :set_mox_from_context
  setup :verify_on_exit!

  setup_all do
    Mox.stub_with(Lightning.MockConfig, Lightning.Config.API)
    Mox.stub_with(LightningMock, Lightning.API)

    Mox.stub_with(
      Lightning.Extensions.MockUsageLimiter,
      Lightning.Extensions.UsageLimiter
    )

    # The worker subprocess logs at :debug via RuntimeManager; without this its
    # startup output (adaptor installs, connection failures) is dropped before
    # `capture_log` can hold onto it for a failing test's report.
    level = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: level) end)

    runtime_manager = start_runtime_manager()

    uri = LightningWeb.Endpoint.url()

    %{uri: uri, runtime_manager: runtime_manager}
  end

  describe "webhook triggered runs" do
    setup [
      :isolated_adaptors,
      :register_and_log_in_superuser,
      :stub_rate_limiter_ok,
      :seed_default_adaptor
    ]

    @tag :integration
    @tag timeout: 120_000
    test "complete a run on a complex workflow with parallel jobs", %{
      uri: uri,
      runtime_manager: runtime_manager
    } do
      project = insert(:project)

      %{triggers: [%{id: webhook_trigger_id}], edges: edges} =
        workflow =
        insert(:complex_workflow, project: project)

      # ensure the workflow has parallel jobs. Eliminate the branching edge
      branching_edge =
        Enum.find(edges, fn edge -> edge.condition_type == :on_job_failure end)

      branching_edge
      |> Ecto.Changeset.change(%{condition_type: :on_job_success})
      |> Repo.update!()

      # Create snapshot only after we have made the edge changes
      Snapshot.create(workflow |> Repo.reload!())

      # Post to webhook
      webhook_body = %{"x" => 1}

      response =
        build_tesla_client(uri)
        |> Tesla.post!("/i/#{webhook_trigger_id}", webhook_body)

      assert response.status == 200
      assert %{"work_order_id" => workorder_id} = response.body

      assert %{runs: [run]} =
               WorkOrders.get(workorder_id, include: [:runs])

      # wait to complete
      Events.subscribe(run)

      assert %{id: run_id, steps: []} = Runs.get(run.id, include: [:steps])

      await_run_success(run_id, runtime_manager)

      assert %{state: :success} = WorkOrders.get(workorder_id)

      %{entries: steps} = Invocation.list_steps_for_project(project)

      # steps with unique outputs and all succeed
      assert Enum.count(steps) == 7
      assert Enum.count(steps, & &1.output_dataclip_id) == 7
      assert Enum.all?(steps, fn step -> step.exit_reason == "success" end)

      # first step has the webhook body as input
      [first_step | steps] = Enum.reverse(steps)
      assert webhook_body == select_dataclip_body(first_step.input_dataclip_id)

      # the other 6 steps produce the same input and output on x twice
      # (2 branches that doubles x value three times)
      assert steps
             |> Enum.map(&select_dataclip_body(&1.input_dataclip_id)["x"])
             |> Enum.frequencies()
             |> Enum.all?(fn {_x, count} -> count == 2 end)

      assert steps
             |> Enum.map(&select_dataclip_body(&1.output_dataclip_id)["x"])
             |> Enum.frequencies()
             |> Enum.all?(fn {_x, count} -> count == 2 end)

      assert %{state: :success} = WorkOrders.get(workorder_id)

      # There was an initial http_request dataclip, 7 step_result dataclips,
      # and 1 final_dataclip saved on the run
      assert Repo.all(Lightning.Invocation.Dataclip) |> Enum.count() == 9
    end

    @tag :integration
    @tag timeout: 120_000
    test "the whole thing", %{conn: conn, user: user} do
      Lightning.AdaptorTestHelpers.seed_adaptor_package(
        "@openfn/language-http",
        "3.1.12"
      )

      project = insert(:project)

      # Create credential with body for main environment
      credential_1 =
        insert(:credential,
          name: "test credential",
          user: user,
          schema: "raw"
        )
        |> with_body(%{
          name: "main",
          body: %{"username" => "quux", "password" => "immasecret"}
        })

      project_credential =
        insert(:project_credential,
          credential: credential_1,
          project: project
        )

      # Create credential with body for main environment and external_id
      credential_2 =
        insert(:credential,
          name: "resolved by keychain",
          user: user,
          schema: "raw",
          external_id: "some_string"
        )
        |> with_body(%{
          name: "main",
          body: %{"username" => "foo", "password" => "immasecret"}
        })

      _project_credential_2 =
        insert(:project_credential,
          credential: credential_2,
          project: project
        )

      # Matches the webhook body, resolves to the project_credential_2
      keychain_credential =
        insert(:keychain_credential,
          project: project,
          path: "$.fieldTwo",
          default_credential: credential_2
        )

      # Doesn't match anything, resolves to `nil`
      keychain_credential_2 =
        insert(:keychain_credential, project: project, path: "$.noMatch")

      webhook_trigger = build(:trigger, type: :webhook, enabled: true)

      job_1 =
        build(:job,
          adaptor: "@openfn/language-http@latest",
          body: webhook_expression(),
          name: "1st-job",
          project_credential: project_credential
        )

      job_2 =
        build(:job,
          adaptor: "@openfn/language-http@latest",
          body: flow_expression(),
          name: "2nd-job",
          project_credential: project_credential
        )

      job_3 =
        build(:job,
          adaptor: "@openfn/language-http@7.2.0",
          body: catch_expression(),
          name: "3rd-job",
          keychain_credential: keychain_credential
        )

      job_4 =
        build(:job,
          adaptor: "@openfn/language-common@3.0.2",
          body: on_js_condition_body(),
          name: "4th-job",
          keychain_credential: keychain_credential_2
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(webhook_trigger)
        |> with_job(job_1)
        |> with_edge({webhook_trigger, job_1}, condition_type: :always)
        |> with_job(job_2)
        |> with_edge({job_1, job_2}, condition_type: :on_job_success)
        |> with_job(job_3)
        |> with_edge({job_2, job_3}, condition_type: :on_job_failure)
        |> with_job(job_4)
        |> with_edge({job_3, job_4},
          condition_type: :js_expression,
          condition_label: "less_than_1000",
          condition_expression: "state.x < 1000"
        )
        |> insert()

      Snapshot.create(workflow)

      webhook_body = %{"fieldOne" => 123, "fieldTwo" => "some_string"}

      conn = post(conn, "/i/#{webhook_trigger.id}", webhook_body)

      assert %{"work_order_id" => workorder_id} = json_response(conn, 200)

      assert %{runs: [%{id: run_id} = run]} =
               WorkOrders.get(workorder_id, include: [:runs])

      assert %{steps: []} = Runs.get(run.id, include: [:steps])

      # wait to complete
      Events.subscribe(run)

      assert_receive %Events.RunUpdated{
                       run: %{id: ^run_id, state: :started}
                     },
                     115_000

      assert_receive %Events.RunUpdated{
                       run: %{id: ^run_id, state: :success}
                     },
                     115_000

      assert %{state: :success} = WorkOrders.get(workorder_id)

      run =
        Runs.get(run.id,
          include: [steps: [:job, :log_lines], work_order: :workflow]
        )

      assert run.work_order.workflow.project_id == project.id

      # Alls steps have consistent finish_at, exit_reason and dataclips
      for step <- run.steps do
        assert NaiveDateTime.after?(step.finished_at, run.claimed_at) and
                 NaiveDateTime.before?(step.finished_at, run.finished_at),
               "Expected step #{step.job.name} to finish between the run's claimed_at and finished_at"
      end

      for {a, b} <- Enum.zip(run.steps, Enum.slice(run.steps, 1..-1//1)) do
        assert NaiveDateTime.before?(a.finished_at, b.started_at), """
        Expected #{b.job.name} to start after #{a.job.name} finished.
        """
      end

      version_logs = pick_out_version_logs(run)
      assert version_logs["@openfn/language-http"] =~ "3.1.12"
      assert version_logs["worker"] =~ "1.29"
      assert version_logs["node.js"] =~ "24.22"
      assert version_logs["@openfn/language-common"] == "3.0.2"

      [step_1, step_2, step_3, step_4] = run.steps

      # ------------------------------------------------------------------------

      assert step_1.exit_reason == "success"
      assert step_1.job.name == "1st-job"

      expected_job_x_value = 123 * 2

      assert Enum.any?(
               step_1.log_lines,
               &(&1.source == "R/T" and &1.message =~ "Operation 1 complete in")
             )

      expected_lines =
        MapSet.new([
          {"R/T", "Starting operation 1"},
          {"JOB", "#{expected_job_x_value}"},
          {"JOB", "{\"name\":\"ศผ่องรี มมซึฆเ\"}"},
          {"R/T", "Expression complete!"}
        ])

      assert expected_lines ==
               MapSet.intersection(
                 expected_lines,
                 MapSet.new(step_1.log_lines, &{&1.source, &1.message})
               )

      # input: has only the webhook body
      assert webhook_body == select_dataclip_body(step_1.input_dataclip_id)

      # output: data unchanged by the job and x is updated
      assert %{"data" => ^webhook_body, "x" => ^expected_job_x_value} =
               select_dataclip_body(step_1.output_dataclip_id)

      # ------------------------------------------------------------------------

      # Step 2 should fail but not expose a secret
      assert step_2.exit_reason == "fail"
      assert step_2.job.name == "2nd-job"

      log = Invocation.assemble_logs_for_step(step_2)

      # Testing for how "empty" logs are handled
      # console.log();          => new line
      # console.log('');        => new line
      # console.log(null);      => null
      # console.log(undefined); => new line
      assert log =~ "Starting operation 1\n\nnull\n{"

      assert log =~ ~S[{"password":"***","username":"quux"}]
      assert log =~ ~S"Check state.errors"

      assert select_dataclip_body(step_1.output_dataclip_id) ==
               select_dataclip_body(step_2.input_dataclip_id),
             "Expected step 2 to have the same input as step 1's output"

      # ------------------------------------------------------------------------

      assert step_3.exit_reason == "success"
      assert step_3.job.name == "3rd-job"

      # Is set to use keychain_credential, which matches on the webhook body
      # and resolves to the project_credential_2
      # Get the credential body from the "main" environment
      credential_2_body =
        Lightning.Credentials.get_credential_body(credential_2.id, "main").body

      assert pick_out_config(step_3.log_lines) |> Jason.decode!() ==
               credential_2_body

      assert Enum.any?(
               step_3.log_lines,
               &(&1.source == "R/T" and &1.message =~ "Operation 1 complete in")
             )

      expected_job_x_value = 123 * 6

      expected_lines =
        MapSet.new([
          {"R/T", "Starting operation 1"},
          {"JOB", "#{expected_job_x_value}"},
          # Check to ensure that an inadvertantly exposed secret from job 2 is
          # still scrubbed properly in job 3.
          {"JOB", "quux is on the safelist"},
          {"JOB", "but *** should be scrubbed"},
          {"JOB", "along with its encoded form ***"},
          {"JOB", "and its basic auth form ***"},
          {"R/T", "Expression complete!"}
        ])

      assert expected_lines ==
               MapSet.intersection(
                 expected_lines,
                 MapSet.new(step_3.log_lines, &{&1.source, &1.message})
               )

      # ------------------------------------------------------------------------

      assert step_4.exit_reason == "success"
      assert step_4.job.name == "4th-job"

      # Is set to use keychain_credential_2, which doesn't match anything,
      # so it resolves to `nil`
      assert pick_out_config(step_4.log_lines) |> Jason.decode!() == %{}

      assert select_dataclip_body(step_3.input_dataclip_id) ==
               select_dataclip_body(step_2.output_dataclip_id),
             "Expected step 3 to have the same input as step 2's output"

      assert %{"data" => ^webhook_body, "x" => ^expected_job_x_value} =
               select_dataclip_body(step_3.output_dataclip_id),
             "Expected step 3 to have the same output as step 2's input"

      # Step 4 after the js condition should succeed and log the correct value of x
      expected_job_x_value = expected_job_x_value * 5

      assert Enum.any?(step_4.log_lines, fn line ->
               line.source == "JOB" and line.message =~ "#{expected_job_x_value}"
             end)
    end
  end

  describe "webhook with delayed response (after_completion)" do
    setup [
      :isolated_adaptors,
      :register_and_log_in_superuser,
      :stub_rate_limiter_ok,
      :seed_default_adaptor
    ]

    @tag :integration
    @tag timeout: 120_000
    test "returns final state to webhook caller after workflow completes", %{
      uri: uri
    } do
      project = insert(:project)

      # Create a simple workflow
      webhook_trigger = build(:trigger, type: :webhook, enabled: true)

      job =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            console.log("Processing data...");
            // Add a delay to ensure the webhook request is still waiting
            return new Promise(resolve => {
              setTimeout(() => {
                resolve({ result: "success", data: { value: state.data.x * 2 } });
              }, 1000);
            });
          });
          """,
          name: "process-job"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(webhook_trigger)
        |> with_job(job)
        |> with_edge({webhook_trigger, job}, condition_type: :always)
        |> insert()

      # Update trigger to use after_completion
      [trigger] = workflow.triggers

      trigger =
        trigger
        |> Ecto.Changeset.change(webhook_reply: :after_completion)
        |> Repo.update!()

      # Create snapshot
      Snapshot.create(workflow |> Repo.reload!())

      # Post to webhook - this should wait for completion
      webhook_body = %{"x" => 5}

      # Make request in a task so we can verify it waits
      task =
        Task.async(fn ->
          Tesla.client(
            [
              {Tesla.Middleware.BaseUrl, uri},
              Tesla.Middleware.JSON
            ],
            {Tesla.Adapter.Finch, name: Lightning.Finch}
          )
          |> Tesla.post!("/i/#{trigger.id}", webhook_body)
        end)

      # Give it a moment to create the work order
      Process.sleep(500)

      # Verify work order was created but response not yet returned
      refute Task.yield(task, 50),
             "Expected webhook request to still be waiting"

      # Wait for the workflow to complete (up to 10 seconds)
      response = Task.await(task, 10_000)

      assert response.status == 201

      assert %{
               "data" => %{"data" => %{"value" => 10}, "result" => "success"},
               "meta" => meta
             } = response.body

      assert meta["state"] == "success"
      assert is_binary(meta["run_id"])
      assert is_binary(meta["work_order_id"])

      # Verify the work order completed successfully
      work_order =
        Lightning.Repo.one(
          from wo in Lightning.WorkOrder,
            where: wo.trigger_id == ^trigger.id,
            order_by: [desc: wo.inserted_at],
            limit: 1
        )

      assert work_order.state == :success
    end

    @tag :integration
    @tag timeout: 120_000
    test "returns error state when workflow fails", %{uri: uri} do
      project = insert(:project)

      webhook_trigger = build(:trigger, type: :webhook, enabled: true)

      job =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            console.log("About to fail...");
            throw new Error("Intentional failure");
          });
          """,
          name: "failing-job"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(webhook_trigger)
        |> with_job(job)
        |> with_edge({webhook_trigger, job}, condition_type: :always)
        |> insert()

      [trigger] = workflow.triggers

      trigger =
        trigger
        |> Ecto.Changeset.change(webhook_reply: :after_completion)
        |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      webhook_body = %{"test" => "data"}

      response =
        Tesla.client(
          [
            {Tesla.Middleware.BaseUrl, uri},
            Tesla.Middleware.JSON
          ],
          {Tesla.Adapter.Finch, name: Lightning.Finch}
        )
        |> Tesla.post!("/i/#{trigger.id}", webhook_body)

      # Default status when no error_code is configured
      assert response.status == 201

      assert %{"data" => %{"message" => msg}, "meta" => meta} = response.body
      assert msg =~ "security policy"
      assert meta["state"] == "failed"

      # Verify the work order failed
      work_order =
        Lightning.Repo.one(
          from wo in Lightning.WorkOrder,
            where: wo.trigger_id == ^trigger.id,
            order_by: [desc: wo.inserted_at],
            limit: 1
        )

      assert work_order.state == :failed
    end

    @tag :integration
    @tag timeout: 120_000
    test "returns final state with multiple leaf nodes from a branching workflow",
         %{uri: uri} do
      #
      #        +---+
      #        | T |  (webhook trigger)
      #        +---+
      #          |
      #        +-+-+
      #        | 1 |
      #        +-+-+
      #       /     \
      #      /       \
      #   +-+-+     +-+-+
      #   | 2 |     | 3 |
      #   +-+-+     +-+-+
      #   / \         |
      #  /   \        |
      # +-+-+ +-+-+   |
      # | 4 | | 5 |<--+
      # +---+ +---+
      #
      # Step 5 is reached twice (from step 2 and step 3).
      # Step 4 is reached once (from step 2 only).
      # The final_state payload should have 3 keys.
      #

      project = insert(:project)

      webhook_trigger = build(:trigger, type: :webhook, enabled: true)

      job_1 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            state.x = state.data.x * 2;
            console.log("job1: x=" + state.x);
            return state;
          });
          """,
          name: "step-1"
        )

      job_2 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            state.x = state.x * 3;
            console.log("job2: x=" + state.x);
            return state;
          });
          """,
          name: "step-2"
        )

      job_3 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            state.x = state.x * 5;
            console.log("job3: x=" + state.x);
            return state;
          });
          """,
          name: "step-3"
        )

      job_4 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            state.x = state.x + 1;
            console.log("job4: x=" + state.x);
            return state;
          });
          """,
          name: "step-4"
        )

      job_5 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            state.x = state.x + 100;
            console.log("job5: x=" + state.x);
            return state;
          });
          """,
          name: "step-5"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(webhook_trigger)
        |> with_job(job_1)
        |> with_edge({webhook_trigger, job_1}, condition_type: :always)
        |> with_job(job_2)
        |> with_edge({job_1, job_2}, condition_type: :on_job_success)
        |> with_job(job_3)
        |> with_edge({job_1, job_3}, condition_type: :on_job_success)
        |> with_job(job_4)
        |> with_edge({job_2, job_4}, condition_type: :on_job_success)
        |> with_job(job_5)
        |> with_edge({job_2, job_5}, condition_type: :on_job_success)
        |> with_edge({job_3, job_5}, condition_type: :on_job_success)
        |> insert()

      [trigger] = workflow.triggers

      trigger =
        trigger
        |> Ecto.Changeset.change(webhook_reply: :after_completion)
        |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      # input x=1
      # step 1: x = 1 * 2 = 2
      # step 2: x = 2 * 3 = 6   (from step 1)
      # step 3: x = 2 * 5 = 10  (from step 1)
      # step 4: x = 6 + 1 = 7   (from step 2) — leaf
      # step 5 via step 2: x = 6 + 100 = 106  — leaf
      # step 5 via step 3: x = 10 + 100 = 110 — leaf
      webhook_body = %{"x" => 1}

      response =
        Tesla.client(
          [
            {Tesla.Middleware.BaseUrl, uri},
            Tesla.Middleware.JSON
          ],
          {Tesla.Adapter.Finch, name: Lightning.Finch}
        )
        |> Tesla.post!("/i/#{trigger.id}", webhook_body)

      assert response.status == 201

      assert %{"data" => final_state, "meta" => _meta} = response.body

      # The final_state is keyed by job ID. When the same job is reached
      # twice (step 5), the second entry gets a "-1" suffix.
      assert map_size(final_state) == 3

      job_4_id = job_4.id
      job_5_id = job_5.id

      # job 4 appears once, keyed by its job ID
      assert %{"x" => 7} = final_state[job_4_id]

      # job 5 appears twice: once as job_5_id, once as job_5_id <> "-1"
      assert %{"x" => x5a} = final_state[job_5_id]
      assert %{"x" => x5b} = final_state[job_5_id <> "-1"]

      assert Enum.sort([x5a, x5b]) == [106, 110]

      # Verify all steps completed successfully
      %{entries: steps} = Invocation.list_steps_for_project(project)

      # 1 root + 2 branches from root + 2 from step 2 + 1 from step 3 = 6 steps
      assert Enum.count(steps) == 6
      assert Enum.all?(steps, fn step -> step.exit_reason == "success" end)
    end

    @tag :integration
    @tag timeout: 120_000
    test "uses configured success_code when workflow succeeds", %{uri: uri} do
      project = insert(:project)
      trigger = build(:trigger, type: :webhook, enabled: true)

      job =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: "fn(state => state);",
          name: "job"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(job)
        |> with_edge({trigger, job}, condition_type: :always)
        |> insert()

      [trigger] = workflow.triggers

      trigger
      |> Ecto.Changeset.change(webhook_reply: :after_completion)
      |> Ecto.Changeset.put_embed(
        :webhook_response_config,
        %WebhookResponseConfig{success_code: 200}
      )
      |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      response =
        build_tesla_client(uri)
        |> Tesla.post!("/i/#{trigger.id}", %{"value" => 1})

      assert response.status == 200
    end

    @tag :integration
    @tag timeout: 120_000
    test "uses configured error_code when workflow fails", %{uri: uri} do
      project = insert(:project)
      trigger = build(:trigger, type: :webhook, enabled: true)

      job =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: "fn(state => { throw new Error('forced failure'); });",
          name: "job"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(job)
        |> with_edge({trigger, job}, condition_type: :always)
        |> insert()

      [trigger] = workflow.triggers

      trigger
      |> Ecto.Changeset.change(webhook_reply: :after_completion)
      |> Ecto.Changeset.put_embed(
        :webhook_response_config,
        %WebhookResponseConfig{error_code: 500}
      )
      |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      response =
        build_tesla_client(uri)
        |> Tesla.post!("/i/#{trigger.id}", %{})

      assert response.status == 500
      assert %{"data" => %{"message" => msg}, "meta" => _meta} = response.body
      assert msg =~ "security policy"
    end

    @tag :integration
    @tag timeout: 120_000
    test "honours webhook_response sent on step:complete", %{uri: uri} do
      project = insert(:project)
      trigger = build(:trigger, type: :webhook, enabled: true)

      job =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => ({
            ...state,
            webhookResponse: { status: 200, body: { ack: true, received: state.data.value } }
          }));
          """,
          name: "responding-job"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(job)
        |> with_edge({trigger, job}, condition_type: :always)
        |> insert()

      [trigger] = workflow.triggers

      trigger
      |> Ecto.Changeset.change(webhook_reply: :after_completion)
      |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      response =
        build_tesla_client(uri)
        |> Tesla.post!("/i/#{trigger.id}", %{"value" => 42})

      assert response.status == 200

      assert %{"data" => %{"ack" => true, "received" => 42}, "meta" => _} =
               response.body
    end

    @tag :integration
    @tag timeout: 120_000
    test "honours webhook_response in a branching workflow where one leaf sets it",
         %{uri: uri} do
      project = insert(:project)
      webhook_trigger = build(:trigger, type: :webhook, enabled: true)

      job_1 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: "fn(state => { state.x = state.data.x * 2; return state; });",
          name: "step-1"
        )

      job_2 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: "fn(state => { state.x = state.x * 3; return state; });",
          name: "step-2"
        )

      job_3 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: "fn(state => { state.x = state.x * 5; return state; });",
          name: "step-3"
        )

      job_4 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => {
            state.x = state.x + 1;
            state.webhookResponse = {
              status: 202,
              body: { from: 'step-4', x: state.x }
            };
            return state;
          });
          """,
          name: "step-4"
        )

      job_5 =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: "fn(state => { state.x = state.x + 100; return state; });",
          name: "step-5"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(webhook_trigger)
        |> with_job(job_1)
        |> with_edge({webhook_trigger, job_1}, condition_type: :always)
        |> with_job(job_2)
        |> with_edge({job_1, job_2}, condition_type: :on_job_success)
        |> with_job(job_3)
        |> with_edge({job_1, job_3}, condition_type: :on_job_success)
        |> with_job(job_4)
        |> with_edge({job_2, job_4}, condition_type: :on_job_success)
        |> with_job(job_5)
        |> with_edge({job_2, job_5}, condition_type: :on_job_success)
        |> with_edge({job_3, job_5}, condition_type: :on_job_success)
        |> insert()

      [trigger] = workflow.triggers

      trigger
      |> Ecto.Changeset.change(webhook_reply: :after_completion)
      |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      response =
        build_tesla_client(uri)
        |> Tesla.post!("/i/#{trigger.id}", %{"x" => 1})

      # input x=1 → step 1: x=2 → step 2: x=6 → step 4: x=7
      assert response.status == 202

      assert %{"data" => %{"from" => "step-4", "x" => 7}, "meta" => _} =
               response.body

      %{entries: steps} = Invocation.list_steps_for_project(project)
      assert Enum.count(steps) == 6
      assert Enum.all?(steps, fn step -> step.exit_reason == "success" end)
    end

    @tag :integration
    @tag timeout: 120_000
    test "responds with webhookResponse even when retention_policy is :erase_all",
         %{uri: uri} do
      project = insert(:project, retention_policy: :erase_all)
      trigger = build(:trigger, type: :webhook, enabled: true)

      job =
        build(:job,
          adaptor: "@openfn/language-common@latest",
          body: """
          fn(state => ({
            ...state,
            webhookResponse: {
              status: 200,
              body: { ack: true, received: state.data.value }
            }
          }));
          """,
          name: "responding-job"
        )

      workflow =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(job)
        |> with_edge({trigger, job}, condition_type: :always)
        |> insert()

      [trigger] = workflow.triggers

      trigger
      |> Ecto.Changeset.change(webhook_reply: :after_completion)
      |> Repo.update!()

      Snapshot.create(workflow |> Repo.reload!())

      response =
        build_tesla_client(uri)
        |> Tesla.post!("/i/#{trigger.id}", %{"value" => 42})

      assert response.status == 200

      assert %{"data" => %{"ack" => true, "received" => 42}, "meta" => _} =
               response.body

      # Confirm erase_all actually took effect: the step's output dataclip
      # was persisted with the body wiped. The webhook response made it
      # back to the caller via the in-memory step:complete capture,
      # independently of dataclip persistence.
      %{entries: steps} = Invocation.list_steps_for_project(project)
      assert [step] = steps
      assert step.exit_reason == "success"

      step =
        Repo.preload(step,
          output_dataclip: Invocation.Query.dataclip_with_body()
        )

      assert step.output_dataclip.body == nil
      assert step.output_dataclip.wiped_at != nil
    end
  end

  describe "large worker messages" do
    setup [:isolated_adaptors, :stub_rate_limiter_ok, :seed_default_adaptor]

    # The worker sends a step's output as an escaped string in step:complete
    # and the run's final state as JSON in run:complete. Rows of short strings
    # are the costliest realistic shape to decode.
    @tag :integration
    @tag timeout: 180_000
    test "an output just under the message limit is saved", %{
      uri: uri,
      runtime_manager: runtime_manager
    } do
      run = start_single_job_run!(uri, rows_expression(59_000))
      Events.subscribe(run)
      await_run_success(run.id, runtime_manager)

      %{steps: [step]} = Runs.get(run.id, include: [:steps])
      output = select_dataclip_body(step.output_dataclip_id)

      assert length(output["rows"]) == 59_000
      assert byte_size(Jason.encode!(output)) > 8_800_000
    end

    # run:complete carries the final state as JSON: 9.9 MB of empty objects
    # needs about 74,000,000 words to decode. With :erase_all, step:complete
    # carries no output.
    @tag :integration
    @tag timeout: 180_000
    test "a message over the decode limit loses only its run; the worker reconnects",
         %{uri: uri, runtime_manager: runtime_manager} do
      attach_worker_telemetry()

      refused =
        start_single_job_run!(
          uri,
          "fn(state => ({ data: Array(3300000).fill({}) }));",
          retention_policy: :erase_all
        )

      topic = "run:#{refused.id}"
      Events.subscribe(refused)

      # The worker is connected once it starts the step, so any connection
      # after that is a reconnection: the socket closed with 1009, not 1000.
      assert_receive %Events.StepStarted{}, 60_000
      flush_worker_connections()
      assert_receive {:handled, ^topic, "step:complete"}, 60_000
      assert_receive :worker_connected, 60_000

      next = start_single_job_run!(uri, "fn(state => state);")
      Events.subscribe(next)
      await_run_success(next.id, runtime_manager)

      # The worker gives up on run:complete after its 30-second message
      # timeout rather than resending it, so the worker doesn't reconnect again.
      refute_receive :worker_connected, 35_000
      refute_received {:handled, ^topic, "run:complete"}

      refused = Runs.get(refused.id, include: [:steps])
      assert refused.state == :started
      assert [%{exit_reason: "success"}] = refused.steps

      # The Janitor marks it lost once its run timeout and grace period pass.
      Repo.update_all(
        from(r in Lightning.Run, where: r.id == ^refused.id),
        set: [started_at: DateTime.add(DateTime.utc_now(), -1, :day)]
      )

      Lightning.Janitor.find_and_update_lost()

      assert %{state: :lost, error_type: "LostAfterStart"} =
               Repo.get!(Lightning.Run, refused.id)
    end
  end

  defp start_single_job_run!(uri, body, project_attrs \\ []) do
    trigger = build(:trigger, type: :webhook, enabled: true)
    job = build(:job, body: body)

    workflow =
      build(:workflow, project: insert(:project, project_attrs))
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, condition_type: :always)
      |> insert()

    Snapshot.create(workflow)

    assert %{status: 200, body: %{"work_order_id" => work_order_id}} =
             Tesla.post!(build_tesla_client(uri), "/i/#{trigger.id}", %{"x" => 1})

    assert %{runs: [run]} = WorkOrders.get(work_order_id, include: [:runs])
    run
  end

  defp rows_expression(rows) do
    """
    fn(state => {
      const rows = [];
      for (let i = 0; i < #{rows}; i++) {
        rows.push({
          id: i,
          patient_id: 'P-' + (100000 + i),
          name: 'Person ' + i,
          age: i % 90,
          weight: 60.5 + (i % 30),
          visit: { date: '2026-12-14', facility: 'F-' + (i % 500) },
          tags: ['a', 'b', 'c'],
        });
      }
      return { ...state, rows };
    });
    """
  end

  defp attach_worker_telemetry do
    id = "web-and-worker-#{inspect(self())}"

    :telemetry.attach_many(
      id,
      [[:phoenix, :socket_connected], [:phoenix, :channel_handled_in]],
      &__MODULE__.handle_worker_telemetry/4,
      self()
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  @doc false
  def handle_worker_telemetry(
        [:phoenix, :socket_connected],
        _measurements,
        %{user_socket: LightningWeb.WorkerSocket, result: :ok},
        test_pid
      ),
      do: send(test_pid, :worker_connected)

  def handle_worker_telemetry(
        [:phoenix, :channel_handled_in],
        _measurements,
        %{event: event, socket: socket},
        test_pid
      ),
      do: send(test_pid, {:handled, socket.topic, event})

  def handle_worker_telemetry(_event, _measurements, _metadata, _test_pid),
    do: :ok

  defp flush_worker_connections do
    receive do
      :worker_connected -> flush_worker_connections()
    after
      0 -> :ok
    end
  end

  defp seed_default_adaptor(_context) do
    Lightning.AdaptorTestHelpers.seed_adaptor_package(
      "@openfn/language-common",
      "3.0.2"
    )

    :ok
  end

  # The server side (handle_delayed_response/2) can legitimately wait up to
  # `webhook_response_timeout_ms` (30s by default). Finch's HTTP1 default
  # receive_timeout is 15s, so the client was aborting requests the server
  # was still correctly waiting on. Give the client more room than the server.
  defp build_tesla_client(uri) do
    Tesla.client(
      [{Tesla.Middleware.BaseUrl, uri}, Tesla.Middleware.JSON],
      {Tesla.Adapter.Finch, name: Lightning.Finch, receive_timeout: 35_000}
    )
  end

  defp webhook_expression do
    """
    fn(state => {
      state.x = state.data.fieldOne * 2;
      console.log(state.x);
      console.log({name: 'ศผ่องรี มมซึฆเ'})
      return state;
    });
    """
  end

  defp flow_expression do
    """
    fn(state => {
      console.log();
      console.log('');
      console.log(null);
      console.log(undefined);
      console.log(state.configuration);
      throw 'fail!'
    });
    """
  end

  defp catch_expression do
    """
    fn(state => {
      console.log("config: " + util.encode(state.configuration));
      state.x = state.x * 3;
      console.log(state.x);
      console.log('quux is on the safelist')
      console.log('but immasecret should be scrubbed');
      console.log('along with its encoded form #{Base.encode64("immasecret")}');
      console.log('and its basic auth form #{Base.encode64("quux:immasecret")}');
      return state;
    });
    """
  end

  defp on_js_condition_body do
    """
    fn(state => {
      console.log("config: " + util.encode(state.configuration));
      state.x = state.x * 5;
      console.log(state.x);
      return state;
    });
    """
  end

  defp start_runtime_manager(_context \\ nil) do
    opts =
      Application.get_env(:lightning, RuntimeManager)
      |> Keyword.merge(
        name: E2ETestRuntimeManager,
        start: true,
        endpoint: LightningWeb.Endpoint,
        log: :debug,
        port: Enum.random(2223..3333),
        worker_secret: Lightning.Config.worker_secret()
      )
      # A claim that reaches Lightning between tests, when no test owns the
      # mocks, crashes its channel, and the worker waits for the reply until
      # its claim timeout, an hour by default.
      |> Keyword.update(
        :env,
        [{"WORKER_CLAIM_TIMEOUT_SECONDS", "10"}],
        &[{"WORKER_CLAIM_TIMEOUT_SECONDS", "10"} | &1]
      )

    start_supervised!({RuntimeManager, opts}, restart: :temporary)
  end

  @failure_states Lightning.Run.final_states() -- [:success]

  # A dead RuntimeManager means the Node worker never started (or exited), so
  # fail immediately with its reason instead of blocking for the full window.
  defp await_run_success(run_id, runtime_manager) do
    ref = Process.monitor(runtime_manager)

    receive do
      %Events.RunUpdated{run: %{id: ^run_id, state: :success}} ->
        Process.demonitor(ref, [:flush])

      %Events.RunUpdated{run: %{id: ^run_id, state: state} = run}
      when state in @failure_states ->
        Process.demonitor(ref, [:flush])
        flunk("run #{run_id} finished with state #{state}: #{inspect(run)}")

      {:DOWN, ^ref, :process, _pid, :noproc} ->
        flunk(
          "runtime manager had already exited before the run started - " <>
            "see the captured log for the worker's exit status"
        )

      {:DOWN, ^ref, :process, _pid, reason} ->
        flunk("runtime manager exited: #{inspect(reason)}")
    after
      115_000 ->
        flunk(
          "run #{run_id} did not succeed within 115s. Mailbox: " <>
            inspect(Process.info(self(), :messages))
        )
    end
  end

  defp select_dataclip_body(uuid) do
    from(d in Lightning.Invocation.Dataclip,
      where: d.id == ^uuid,
      select: d.body
    )
    |> Repo.one!()
  end

  defp pick_out_version_logs(run) do
    {:ok, version_logs} =
      Repo.transaction(fn ->
        run
        |> Runs.get_log_lines()
        |> Enum.find(fn l -> l.source == "VER" end)
        |> then(fn %{message: message} ->
          ~r/▸ ([\@\/\-\w\.]+)\s+(\d+\.\d+(?:\.\d+))/
          |> Regex.scan(message)
          |> Enum.into(%{}, fn [_, dependency, version] ->
            {dependency, version}
          end)
        end)
      end)

    version_logs
  end

  # Used to sneakily get the config from the job log lines, so we can check
  # that the expected credential is resolved correctly - specifically
  # the keychain credentials where the credential id does not map 1:1 with the
  # credential body that is resolved.
  defp pick_out_config(log_lines) do
    Enum.reduce_while(log_lines, nil, fn line, _ ->
      if line.source == "JOB" do
        Regex.run(~r/config: (.+)/, line.message)
        |> case do
          nil ->
            {:cont, nil}

          [_, config] ->
            {:halt, config |> Base.decode64!()}
        end
      else
        {:cont, nil}
      end
    end)
    |> tap(fn config ->
      assert config,
             "Expected config to be present in the log lines as a base64 encoded string prefixed with 'config: '"
    end)
  end
end
