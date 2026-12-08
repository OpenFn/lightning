defmodule Lightning.InvocationTest do
  use Lightning.DataCase, async: true

  import Lightning.Factories

  alias Lightning.Runs
  alias Lightning.Scope
  alias Lightning.WorkOrders.SearchParams
  alias Lightning.Invocation
  alias Lightning.Repo
  alias Lightning.Workflows.Job

  require SearchParams

  defp build_workflow(opts) do
    job = build(:job)
    trigger = build(:trigger)

    workflow =
      build(:workflow, opts)
      |> with_job(job)
      |> with_trigger(trigger)
      |> with_edge({trigger, job})
      |> insert()

    {:ok, snapshot} =
      Lightning.Workflows.Snapshot.create(workflow)

    %{
      workflow: workflow,
      snapshot: snapshot,
      trigger: trigger |> Repo.reload!(),
      job: job |> Repo.reload!()
    }
  end

  describe "dataclips" do
    alias Lightning.Invocation.Dataclip

    @invalid_attrs %{body: nil, type: nil}

    test "list_dataclips/0 returns all dataclips" do
      dataclip = insert(:dataclip)

      assert Invocation.list_dataclips()
             |> Enum.map(fn dataclip -> dataclip.id end) == [dataclip.id]
    end

    test "list_dataclips/1 returns dataclips for project, desc by inserted_at" do
      project = insert(:project)

      old_dataclip =
        insert(:dataclip, project: project)
        |> shift_inserted_at!(days: -2)

      new_dataclip =
        insert(:dataclip, project: project)
        |> shift_inserted_at!(days: -1)

      assert Invocation.list_dataclips(project)
             |> Enum.map(fn x -> x.id end) ==
               [new_dataclip.id, old_dataclip.id]
    end

    test "get_dataclip!/1 returns the dataclip with given id" do
      dataclip = insert(:dataclip, body: nil)

      assert Invocation.get_dataclip!(dataclip.id) |> Repo.preload(:project) ==
               dataclip

      assert_raise Ecto.NoResultsError, fn ->
        Invocation.get_dataclip!(Ecto.UUID.generate())
      end
    end

    test "get_dataclip/1 returns the dataclip with given id" do
      dataclip = insert(:dataclip, body: nil)

      assert Invocation.get_dataclip(dataclip.id) |> Repo.preload(:project) ==
               dataclip

      assert Invocation.get_dataclip(Ecto.UUID.generate()) == nil

      step = insert(:step, input_dataclip: dataclip)

      assert Invocation.get_dataclip(step) |> Repo.preload(:project) ==
               dataclip
    end

    test "create_dataclip/1 with valid data creates a dataclip" do
      project = insert(:project)
      valid_attrs = %{body: %{}, project_id: project.id, type: :http_request}

      assert {:ok, %Dataclip{} = dataclip} =
               Invocation.create_dataclip(valid_attrs)

      assert dataclip.body == %{}
      assert dataclip.type == :http_request
    end

    test "create_dataclip/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} =
               Invocation.create_dataclip(@invalid_attrs)
    end

    test "huge dataclips can get saved" do
      project = insert(:project)

      body =
        Map.new(1..20_000, fn _n ->
          {Ecto.UUID.generate(), Ecto.UUID.generate()}
        end)

      assert {:ok, _dataclip} =
               Dataclip.new(%{
                 id: Ecto.UUID.generate(),
                 project_id: project.id,
                 body: body,
                 type: :step_result
               })
               |> Repo.insert()
    end

    test "update_dataclip/2 with valid data updates the dataclip" do
      dataclip = insert(:dataclip)
      update_attrs = %{body: %{}, type: :global}

      assert {:ok, %Dataclip{} = dataclip} =
               Invocation.update_dataclip(dataclip, update_attrs)

      assert dataclip.body == %{}
      assert dataclip.type == :global
    end

    test "update_dataclip/2 with invalid data returns error changeset" do
      dataclip = insert(:dataclip, body: nil)

      assert {:error, %Ecto.Changeset{}} =
               Invocation.update_dataclip(dataclip, @invalid_attrs)

      assert dataclip ==
               Invocation.get_dataclip!(dataclip.id)
               |> Repo.preload(:project)
    end

    test "delete_dataclip/1 sets the body to nil" do
      dataclip = insert(:dataclip)
      assert {:ok, %Dataclip{}} = Invocation.delete_dataclip(dataclip)

      assert %{body: nil} = Invocation.get_dataclip!(dataclip.id)
    end

    test "change_dataclip/1 returns a dataclip changeset" do
      dataclip = insert(:dataclip)
      assert %Ecto.Changeset{} = Invocation.change_dataclip(dataclip)
    end

    test "get_dataclip_with_body!/1 returns dataclip with body as JSON text" do
      project = insert(:project)

      # Test with http_request type - should wrap body in {"data": ..., "request": ...}
      http_dataclip =
        insert(:dataclip,
          body: %{"foo" => "bar"},
          request: %{"headers" => "list"},
          type: :http_request,
          project: project
        )

      result = Invocation.get_dataclip_with_body!(http_dataclip.id)

      assert result.id == http_dataclip.id
      assert result.type == :http_request
      assert result.updated_at == http_dataclip.updated_at
      # Body should be JSON text string, not Elixir map
      assert is_binary(result.body_json)
      # Should be wrapped structure for http_request
      parsed = Jason.decode!(result.body_json)
      assert parsed["data"] == %{"foo" => "bar"}
      assert parsed["request"] == %{"headers" => "list"}

      # Test with step_result type - should NOT wrap body
      step_dataclip =
        insert(:dataclip,
          body: %{"baz" => "qux"},
          type: :step_result,
          project: project
        )

      result = Invocation.get_dataclip_with_body!(step_dataclip.id)

      assert result.id == step_dataclip.id
      assert result.type == :step_result
      assert is_binary(result.body_json)
      parsed = Jason.decode!(result.body_json)
      assert parsed == %{"baz" => "qux"}

      # Test that it raises when dataclip doesn't exist
      assert_raise Ecto.NoResultsError, fn ->
        Invocation.get_dataclip_with_body!(Ecto.UUID.generate())
      end
    end
  end

  describe "list_dataclips_for_job/2" do
    test "returns empty list if there are no input dataclips" do
      assert [] =
               Invocation.list_dataclips_for_job(
                 %Job{id: Ecto.UUID.generate()},
                 5
               )
    end

    test "returns a list up to a limit of dataclips" do
      %{jobs: [job | _rest]} = insert(:simple_workflow)

      [_dataclip1, dataclip2, dataclip3] =
        Enum.map(1..3, fn i ->
          insert(:dataclip,
            body: %{"field" => "value"},
            request: %{"headers" => "list"},
            type: :http_request,
            inserted_at: DateTime.add(DateTime.utc_now(), i, :millisecond)
          )
          |> tap(&insert(:step, input_dataclip: &1, job: job))
        end)

      # string limit works too
      assert_dataclips_list(
        [dataclip3, dataclip2],
        Invocation.list_dataclips_for_job(%Job{id: job.id}, "2")
      )
    end

    test "returns latest dataclips for a job selecting the body as input" do
      %{jobs: [job1, job2 | _rest]} = insert(:complex_workflow)

      insert(:step,
        input_dataclip:
          build(:dataclip,
            body: %{"field" => "value"},
            request: %{"headers" => "list"},
            type: :http_request
          ),
        job: job2
      )

      inserted_at = DateTime.utc_now()

      dataclips =
        Enum.map(1..6, fn i ->
          insert(:dataclip,
            body: %{"foo#{i}" => "bar#{i}"},
            request: %{"headers" => "list#{i}"},
            inserted_at: DateTime.add(inserted_at, i, :millisecond)
          )
          |> tap(fn dataclip ->
            insert(:step, input_dataclip: dataclip, job: job1)

            assert dataclip.body == %{"foo#{i}" => "bar#{i}"}
          end)
        end)
        |> Enum.drop(1)
        |> Enum.sort_by(& &1.inserted_at, :desc)

      assert_dataclips_list(
        dataclips,
        Invocation.list_dataclips_for_job(job1, 5)
      )
    end

    test "filters out wiped dataclips" do
      %{jobs: [job1 | _rest]} = insert(:simple_workflow)

      insert(:step,
        input_dataclip:
          build(:dataclip, body: nil, wiped_at: DateTime.utc_now()),
        job: job1
      )

      dataclip =
        insert(:dataclip,
          body: %{"foo" => "bar"},
          request: %{"headers" => "list"}
        )

      insert(:step, input_dataclip: dataclip, job: job1)

      assert_dataclips_list(
        [dataclip],
        Invocation.list_dataclips_for_job(job1, 5)
      )
    end
  end

  describe "list_dataclips_for_job/3" do
    test "returns empty list if there are no input dataclips" do
      assert [] =
               Invocation.list_dataclips_for_job(
                 %Job{id: Ecto.UUID.generate()},
                 %{},
                 limit: 5
               )
    end

    test "offers a named project dataclip the job has never run against" do
      %{project: project, jobs: [job | _]} = insert(:complex_workflow)

      named =
        insert(:dataclip,
          project: project,
          name: "known good input",
          type: :saved_input,
          body: %{"a" => 1}
        )

      assert [%{id: id}] =
               Invocation.list_dataclips_for_job(job, %{},
                 limit: 5,
                 named_dataclips: true
               )

      assert id == named.id
    end

    test "honours an offset" do
      %{project: project, jobs: [job | _]} = insert(:complex_workflow)

      for n <- 1..3 do
        insert(:dataclip,
          project: project,
          name: "named #{n}",
          type: :saved_input,
          inserted_at: DateTime.utc_now() |> DateTime.add(n, :second)
        )
      end

      first =
        Invocation.list_dataclips_for_job(job, %{},
          limit: 1,
          named_dataclips: true
        )

      second =
        Invocation.list_dataclips_for_job(job, %{},
          limit: 1,
          offset: 1,
          named_dataclips: true
        )

      assert [%{id: first_id}] = first
      assert [%{id: second_id}] = second
      refute first_id == second_id
    end

    test "keeps the job's own inputs ahead of the project's named ones" do
      %{project: project, jobs: [job | _]} = insert(:complex_workflow)

      consumed =
        insert(:dataclip, project: project, name: nil, type: :http_request)

      insert(:step, input_dataclip: consumed, job: job)

      for n <- 1..3 do
        insert(:dataclip,
          project: project,
          name: "named #{n}",
          type: :saved_input,
          inserted_at: DateTime.utc_now() |> DateTime.add(n, :second)
        )
      end

      assert [%{id: first_id} | _] =
               Invocation.list_dataclips_for_job(job, %{},
                 limit: 2,
                 named_dataclips: true
               )

      assert first_id == consumed.id
    end

    test "leaves an unnamed dataclip out unless the job has consumed it" do
      %{project: project, jobs: [job | _]} = insert(:complex_workflow)

      insert(:dataclip, project: project, name: nil, type: :saved_input)

      assert [] =
               Invocation.list_dataclips_for_job(job, %{},
                 limit: 5,
                 named_dataclips: true
               )
    end

    test "offers only the job's own inputs by default" do
      %{project: project, jobs: [job | _]} = insert(:complex_workflow)

      insert(:dataclip,
        project: project,
        name: "known good input",
        type: :saved_input,
        body: %{"a" => 1}
      )

      consumed = insert(:dataclip, project: project, type: :http_request)
      insert(:step, input_dataclip: consumed, job: job)

      assert [%{id: id}] = Invocation.list_dataclips_for_job(job, %{}, limit: 5)

      assert id == consumed.id
    end

    test "returns dataclips without the body" do
      %{jobs: [job1, job2 | _rest]} = insert(:complex_workflow)

      insert(:step,
        input_dataclip:
          build(:dataclip,
            body: %{"field" => "value"},
            request: %{"headers" => "list"},
            type: :http_request
          ),
        job: job2
      )

      insert(:step,
        input_dataclip:
          build(:dataclip,
            body: %{"field" => "value"},
            request: %{"headers" => "list"},
            type: :saved_input
          ),
        job: job1
      )

      inserted_at = DateTime.utc_now()

      dataclips =
        Enum.map(1..6, fn i ->
          dataclip =
            insert(:dataclip,
              body: %{"foo#{i}" => "bar#{i}"},
              request: %{"headers" => "list#{i}"},
              type: :http_request,
              inserted_at: DateTime.add(inserted_at, i, :millisecond)
            )
            |> Map.delete(:project)

          insert(:step, input_dataclip: dataclip, job: job1)

          assert dataclip.body == %{"foo#{i}" => "bar#{i}"}

          dataclip
          |> Map.put(:request, nil)
        end)
        |> Enum.drop(1)
        |> Enum.sort_by(& &1.inserted_at, :desc)

      assert Enum.map(dataclips, &Map.merge(&1, %{body: nil, project: nil})) ==
               Invocation.list_dataclips_for_job(
                 job1,
                 %{type: "http_request"},
                 limit: 5
               )
               |> Enum.map(&Map.merge(&1, %{project: nil}))
    end

    test "returns latest dataclips for a job filtering by type" do
      %{jobs: [job1, job2 | _rest]} = insert(:complex_workflow)

      insert(:step,
        input_dataclip:
          build(:dataclip,
            body: %{"field" => "value"},
            request: %{"headers" => "list"},
            type: :http_request
          ),
        job: job2
      )

      insert(:step,
        input_dataclip:
          build(:dataclip,
            body: %{"field" => "value"},
            request: %{"headers" => "list"},
            type: :saved_input
          ),
        job: job1
      )

      inserted_at = DateTime.utc_now()

      dataclips =
        Enum.map(1..6, fn i ->
          dataclip =
            insert(:dataclip,
              body: %{"foo#{i}" => "bar#{i}"},
              request: %{"headers" => "list#{i}"},
              type: :http_request,
              inserted_at: DateTime.add(inserted_at, i, :millisecond)
            )
            |> Map.delete(:project)

          insert(:step, input_dataclip: dataclip, job: job1)

          assert dataclip.body == %{"foo#{i}" => "bar#{i}"}

          dataclip
          |> Map.update(:body, nil, fn body ->
            %{"data" => body, "request" => dataclip.request}
          end)
          |> Map.put(:request, nil)
        end)
        |> Enum.drop(1)
        |> Enum.sort_by(& &1.inserted_at, :desc)

      assert_dataclips_list(
        dataclips,
        Invocation.list_dataclips_for_job(job1, %{type: "http_request"},
          limit: 5
        )
      )
    end

    test "returns latest dataclips for a job filtering by id" do
      %{jobs: [job1 | _rest]} = insert(:complex_workflow)

      [%{id: dataclip_id} | _ignored] =
        Enum.map(1..10, fn _i ->
          insert(:dataclip) |> tap(&insert(:step, input_dataclip: &1, job: job1))
        end)

      Enum.each(1..8, fn i ->
        prefix = String.slice(dataclip_id, 0, i)

        dataclips =
          Invocation.list_dataclips_for_job(
            job1,
            %{id_prefix: prefix},
            limit: 10
          )

        assert Enum.any?(dataclips, &(&1.id == dataclip_id))
      end)
    end

    test "doesn't return a dataclip if the wrong text is entered" do
      %{jobs: [job1 | _rest]} = insert(:complex_workflow)

      dataclip = insert(:dataclip, id: "11111111-1111-1111-1111-111111111111")
      insert(:step, input_dataclip: dataclip, job: job1)

      dataclips =
        Invocation.list_dataclips_for_job(
          job1,
          %{id_prefix: "222"},
          limit: 10
        )

      refute Enum.any?(dataclips, &(&1.id == dataclip.id))
    end

    test "filters out wiped dataclips" do
      %{jobs: [job1 | _rest]} = insert(:simple_workflow)

      insert(:step,
        input_dataclip:
          build(:dataclip, body: nil, wiped_at: DateTime.utc_now()),
        job: job1
      )

      dataclip =
        insert(:dataclip,
          body: %{"foo" => "bar"},
          request: %{"headers" => "list"},
          type: :http_request
        )
        |> then(
          &Map.update(&1, :body, nil, fn body ->
            %{"data" => body, "request" => &1.request}
          end)
        )
        |> Map.drop([:project, :request])

      insert(:step, input_dataclip: dataclip, job: job1)

      assert_dataclips_list(
        [dataclip],
        Invocation.list_dataclips_for_job(
          job1,
          %{type: "http_request"},
          limit: 5
        )
      )
    end

    test "filters dataclips by name prefix case-insensitively" do
      project = insert(:project)
      %{jobs: [job1 | _rest]} = insert(:complex_workflow, project: project)

      # Create dataclips with different names
      named_dataclip =
        insert(:dataclip,
          name: "My Test Dataclip",
          body: %{"foo" => "bar"},
          type: :http_request,
          project: project
        )

      other_named_dataclip =
        insert(:dataclip,
          name: "Another Dataclip",
          body: %{"baz" => "qux"},
          type: :http_request,
          project: project
        )

      # Create dataclip without name
      insert(:dataclip,
        name: nil,
        body: %{"without" => "name"},
        type: :http_request
      )
      |> tap(&insert(:step, input_dataclip: &1, job: job1))

      # Associate named dataclips with job
      insert(:step, input_dataclip: named_dataclip, job: job1)
      insert(:step, input_dataclip: other_named_dataclip, job: job1)

      # Test case-insensitive search for "my"
      assert_dataclips_list(
        [named_dataclip],
        Invocation.list_dataclips_for_job(
          job1,
          %{name_part: "my"},
          limit: 10
        )
      )

      # Test case-insensitive search for "MY"
      assert_dataclips_list(
        [named_dataclip],
        Invocation.list_dataclips_for_job(
          job1,
          %{name_part: "MY"},
          limit: 10
        )
      )

      # Test partial match "anoth"
      assert_dataclips_list(
        [other_named_dataclip],
        Invocation.list_dataclips_for_job(
          job1,
          %{name_part: "anoth"},
          limit: 10
        )
      )

      # Test no matches
      assert [] =
               Invocation.list_dataclips_for_job(
                 job1,
                 %{name_part: "nonexistent"},
                 limit: 10
               )
    end

    test "filters dataclips to only named ones" do
      project = insert(:project)
      %{jobs: [job1 | _rest]} = insert(:complex_workflow, project: project)

      # Create named dataclips
      named_dataclip1 =
        insert(:dataclip,
          name: "First Named",
          body: %{"foo" => "bar"},
          type: :http_request,
          project: project
        )

      named_dataclip2 =
        insert(:dataclip,
          name: "Second Named",
          body: %{"baz" => "qux"},
          type: :http_request,
          project: project
        )

      # Create dataclips without names
      insert(:dataclip,
        name: nil,
        body: %{"without" => "name1"},
        type: :http_request
      )
      |> tap(&insert(:step, input_dataclip: &1, job: job1))

      insert(:dataclip,
        name: nil,
        body: %{"without" => "name2"},
        type: :http_request
      )
      |> tap(&insert(:step, input_dataclip: &1, job: job1))

      # Associate named dataclips with job
      insert(:step, input_dataclip: named_dataclip1, job: job1)
      insert(:step, input_dataclip: named_dataclip2, job: job1)

      # Test named_only filter
      results =
        Invocation.list_dataclips_for_job(
          job1,
          %{named_only: true},
          limit: 10
        )

      assert length(results) == 2
      assert_dataclips_list([named_dataclip2, named_dataclip1], results)

      # Test without named_only filter - should return all dataclips
      all_results =
        Invocation.list_dataclips_for_job(
          job1,
          %{},
          limit: 10
        )

      assert length(all_results) == 4
    end
  end

  describe "get_next_cron_run_dataclip/1" do
    test "returns nil when successful run has no final_dataclip_id (pre-feature data)" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project)

      wo =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      # A successful run without final_dataclip_id (simulates pre-feature data)
      insert(:run,
        work_order: wo,
        dataclip: dataclip,
        starting_trigger: trigger,
        snapshot: snapshot,
        state: :success,
        finished_at: DateTime.utc_now(),
        final_dataclip: nil
      )

      # Should return nil since the inner join on final_dataclip won't match
      assert Invocation.get_next_cron_run_dataclip(trigger) == nil
    end

    test "returns the final dataclip from the last successful run" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project)

      final_dataclip =
        insert(:dataclip,
          project: project,
          body: %{"final" => "state"},
          type: :step_result
        )

      wo =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      insert(:run,
        work_order: wo,
        dataclip: dataclip,
        starting_trigger: trigger,
        snapshot: snapshot,
        state: :success,
        finished_at: DateTime.utc_now(),
        final_dataclip: final_dataclip
      )

      result = Invocation.get_next_cron_run_dataclip(trigger)
      assert result.id == final_dataclip.id
    end

    test "returns the final dataclip from a manual run (no trigger on work order)" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project)

      final_dataclip =
        insert(:dataclip,
          project: project,
          body: %{"manual_final" => "state"},
          type: :step_result
        )

      [job] = workflow.jobs

      # Manual run: work order has no trigger, run has starting_job instead
      wo =
        insert(:workorder,
          workflow: workflow,
          trigger: nil,
          dataclip: dataclip,
          snapshot: snapshot
        )

      insert(:run,
        work_order: wo,
        dataclip: dataclip,
        starting_job: job,
        snapshot: snapshot,
        state: :success,
        finished_at: DateTime.utc_now(),
        final_dataclip: final_dataclip
      )

      result = Invocation.get_next_cron_run_dataclip(trigger)
      assert result.id == final_dataclip.id
    end

    test "prefers the most recent successful run regardless of trigger" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      [job] = workflow.jobs

      old_dataclip = insert(:dataclip, project: project)

      old_final =
        insert(:dataclip,
          project: project,
          body: %{"old" => "state"},
          type: :step_result
        )

      # Older cron-triggered run
      old_wo =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: old_dataclip,
          snapshot: snapshot
        )

      insert(:run,
        work_order: old_wo,
        dataclip: old_dataclip,
        starting_trigger: trigger,
        snapshot: snapshot,
        state: :success,
        finished_at: ~U[2025-01-01 00:00:00Z],
        final_dataclip: old_final
      )

      # Newer manual run
      new_dataclip = insert(:dataclip, project: project)

      new_final =
        insert(:dataclip,
          project: project,
          body: %{"new" => "state"},
          type: :step_result
        )

      new_wo =
        insert(:workorder,
          workflow: workflow,
          trigger: nil,
          dataclip: new_dataclip,
          snapshot: snapshot
        )

      insert(:run,
        work_order: new_wo,
        dataclip: new_dataclip,
        starting_job: job,
        snapshot: snapshot,
        state: :success,
        finished_at: ~U[2025-06-01 00:00:00Z],
        final_dataclip: new_final
      )

      # Should use the newer manual run's final dataclip
      result = Invocation.get_next_cron_run_dataclip(trigger)
      assert result.id == new_final.id
    end

    test "skips wiped dataclips and returns nil" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project)

      wiped_dataclip =
        insert(:dataclip,
          project: project,
          body: nil,
          type: :step_result,
          wiped_at: DateTime.utc_now()
        )

      wo =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      insert(:run,
        work_order: wo,
        dataclip: dataclip,
        starting_trigger: trigger,
        snapshot: snapshot,
        state: :success,
        finished_at: DateTime.utc_now(),
        final_dataclip: wiped_dataclip
      )

      assert Invocation.get_next_cron_run_dataclip(trigger) == nil
    end
  end

  describe "steps" do
    test "list_steps/0 returns all steps" do
      step = insert(:step)
      assert Invocation.list_steps() |> Enum.map(fn s -> s.id end) == [step.id]
    end

    test "get_step!/1 returns the step with given id" do
      step = insert(:step)

      actual_step = Invocation.get_step!(step.id)

      assert actual_step.id == step.id
      assert actual_step.input_dataclip_id == step.input_dataclip_id
      assert actual_step.job_id == step.job_id
    end

    test "change_step/1 returns a step changeset" do
      step = insert(:step)
      assert %Ecto.Changeset{} = Invocation.change_step(step)
    end
  end

  defp actual_filter_by_status(project, status) do
    Invocation.search_workorders(
      %Lightning.Projects.Project{
        id: project.id
      },
      SearchParams.new(status),
      %{"page" => 1, "page_size" => 10}
    ).entries
  end

  defp create_work_order(project, snapshot, workflow, job, trigger, now, seconds) do
    dataclip = insert(:dataclip, project: project)

    wo =
      insert(
        :workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: dataclip,
        snapshot: snapshot
      )

    run =
      insert(:run,
        work_order: wo,
        dataclip: dataclip,
        starting_trigger: trigger,
        snapshot: snapshot
      )

    {:ok, step} =
      Runs.start_step(run, %{
        "job_id" => job.id,
        "input_dataclip_id" => dataclip.id,
        "started_at" => now |> Timex.shift(seconds: seconds),
        "finished_at" =>
          now
          |> Timex.shift(seconds: seconds + 10),
        "step_id" => Ecto.UUID.generate()
      })

    %{work_order: wo, step: step}
  end

  defp get_simplified_page(project, page, filter) do
    Invocation.search_workorders(
      %Lightning.Projects.Project{
        id: project.id
      },
      filter,
      page
    ).entries
  end

  describe "search_workorders_for_retry/2" do
    test "returns workorders without preloading and without wiped dataclips" do
      project = insert(:project)
      dataclip = insert(:dataclip)
      wiped_dataclip = insert(:dataclip, wiped_at: Timex.now())

      %{workflow: workflow, trigger: trigger} =
        build_workflow(project: project)

      workorders =
        insert_list(2, :workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      insert_list(2, :workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: wiped_dataclip
      )

      assert found_workorders =
               Invocation.search_workorders_for_retry(
                 project,
                 SearchParams.new(%{"status" => SearchParams.status_list()})
               )

      assert MapSet.new(workorders, & &1.id) ==
               MapSet.new(found_workorders, & &1.id)

      refute Enum.any?(found_workorders, &Ecto.assoc_loaded?(&1.dataclip))
      refute Enum.any?(found_workorders, &Ecto.assoc_loaded?(&1.snapshot))
      refute Enum.any?(found_workorders, &Ecto.assoc_loaded?(&1.workflow))
      refute Enum.any?(found_workorders, &Ecto.assoc_loaded?(&1.runs))
    end
  end

  describe "search_workorders_for_cancel/2" do
    test "returns workorders that have available runs" do
      project = insert(:project)
      dataclip = insert(:dataclip)

      %{workflow: workflow, trigger: trigger} =
        build_workflow(project: project)

      # Work order with available run — should be returned
      wo_available =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      insert(:run,
        work_order: wo_available,
        dataclip: dataclip,
        starting_trigger: trigger,
        state: :available
      )

      # Work order with claimed run — should NOT be returned
      wo_claimed =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      insert(:run,
        work_order: wo_claimed,
        dataclip: dataclip,
        starting_trigger: trigger,
        state: :claimed,
        claimed_at: build(:timestamp)
      )

      found =
        Invocation.search_workorders_for_cancel(
          project,
          SearchParams.new(%{"status" => SearchParams.status_list()})
        )

      assert [wo_available.id] == Enum.map(found, & &1.id)
    end

    test "includes workorders with wiped dataclips (unlike retry)" do
      project = insert(:project)
      wiped_dataclip = insert(:dataclip, wiped_at: Timex.now())

      %{workflow: workflow, trigger: trigger} =
        build_workflow(project: project)

      wo =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: wiped_dataclip
        )

      insert(:run,
        work_order: wo,
        dataclip: wiped_dataclip,
        starting_trigger: trigger,
        state: :available
      )

      found =
        Invocation.search_workorders_for_cancel(
          project,
          SearchParams.new(%{"status" => SearchParams.status_list()})
        )

      assert [wo.id] == Enum.map(found, & &1.id)
    end
  end

  # The triage row's "View" button: `filter_by_error_signature/2` inside
  # `search_workorders_query/2`. Exercised through `search_workorders_for_export_query/2`
  # since it applies no destructive-action side filter of its own.
  describe "filter_by_error_signature/2" do
    defp signature_params(exit_reason, error_type, job_id) do
      SearchParams.new(%{
        "status" => SearchParams.status_list(),
        "error_signature_exit_reason" => exit_reason,
        "error_signature_error_type" => error_type,
        "error_signature_job_id" => job_id
      })
    end

    defp signature_matches(project, exit_reason, error_type, job_id \\ nil) do
      project
      |> Invocation.search_workorders_for_export_query(
        signature_params(exit_reason, error_type, job_id)
      )
      |> Repo.all()
      |> Enum.map(& &1.id)
      |> MapSet.new()
    end

    defp workorder(workflow, trigger, state) do
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: insert(:dataclip),
        state: state
      )
    end

    # The run carries the work order's own state: every case here is a work
    # order that ran once and stopped there.
    defp ran_wo(workflow, trigger, state, steps \\ []) do
      wo = workorder(workflow, trigger, state)

      insert(:run,
        work_order: wo,
        starting_trigger: trigger,
        dataclip: insert(:dataclip),
        state: state,
        steps: steps
      )

      wo
    end

    defp failing_step(job, error_type) do
      build(:step, job: job, exit_reason: "fail", error_type: error_type)
    end

    test "matches exactly the work orders behind a step-level signature, and none of a rejected or lost row" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, job: job} =
        build_workflow(project: project)

      other_job = insert(:job, workflow: workflow)

      crashed_wo =
        ran_wo(workflow, trigger, :crashed, [failing_step(job, "RuntimeError")])

      failed_wo =
        ran_wo(workflow, trigger, :failed, [failing_step(job, "RuntimeError")])

      # Same reason and error type, different job — must not match.
      ran_wo(workflow, trigger, :failed, [
        failing_step(other_job, "RuntimeError")
      ])

      workorder(workflow, trigger, :rejected)

      lost_wo = ran_wo(workflow, trigger, :lost)

      assert signature_matches(project, "fail", "RuntimeError", job.id) ==
               MapSet.new([crashed_wo.id, failed_wo.id])

      # `"rejected"` is `to_signature/2`'s own literal, not a worker reason —
      # not present in `Run.state_reasons/0`, so the run-level branch fails
      # closed rather than matching the rejected work order.
      assert signature_matches(project, "rejected", "RunLimitExceeded") ==
               MapSet.new()

      # The run-level branch, for a work order whose latest run never
      # reached a step.
      assert signature_matches(project, "lost", nil) == MapSet.new([lost_wo.id])
    end

    # Mirrors `stats_test.exs`, "treats an empty error type on the run the
    # same as a missing one": the row reports `nil`, so the filter has to
    # read `""` as `nil` too or the View button lands on an empty page.
    test "reads an empty error type on the run as a missing one" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger} = build_workflow(project: project)

      wo = workorder(workflow, trigger, :crashed)

      insert(:run,
        work_order: wo,
        starting_trigger: trigger,
        dataclip: insert(:dataclip),
        state: :crashed,
        error_type: ""
      )

      assert signature_matches(project, "crash", nil) == MapSet.new([wo.id])
    end

    # Guards every unfiltered history search, not just the View button: the
    # signature filter sits in the query behind search, bulk retry, bulk cancel
    # and export, and its run-level branch fails closed. A nil signature that
    # stopped being a no-op would empty the history page for everyone.
    test "with all three fields nil is a no-op" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger} = build_workflow(project: project)

      wo = workorder(workflow, trigger, :failed)

      params = SearchParams.new(%{"status" => SearchParams.status_list()})

      assert %{
               error_signature_exit_reason: nil,
               error_signature_error_type: nil,
               error_signature_job_id: nil
             } = params

      found =
        project
        |> Invocation.search_workorders_for_export_query(params)
        |> Repo.all()
        |> Enum.map(& &1.id)

      assert found == [wo.id]
    end

    test "search_workorders_for_retry/2 scopes a bulk retry to the signature" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, job: job} =
        build_workflow(project: project)

      matching_wo =
        ran_wo(workflow, trigger, :failed, [failing_step(job, "RuntimeError")])

      ran_wo(workflow, trigger, :failed, [failing_step(job, "CompileError")])

      found =
        Invocation.search_workorders_for_retry(
          project,
          signature_params("fail", "RuntimeError", job.id)
        )

      assert [matching_wo.id] == Enum.map(found, & &1.id)
    end

    test "a nil error_type filter matches a step whose own error_type is the empty string" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, job: job} =
        build_workflow(project: project)

      wo = ran_wo(workflow, trigger, :failed, [failing_step(job, "")])

      assert signature_matches(project, "fail", nil, job.id) ==
               MapSet.new([wo.id])
    end

    test "a successful work order is not matched, even when its latest run holds a failing step" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, job: job} =
        build_workflow(project: project)

      ran_wo(workflow, trigger, :success, [failing_step(job, "RuntimeError")])

      assert signature_matches(project, "fail", "RuntimeError", job.id) ==
               MapSet.new()
    end
  end

  describe "search_workorders/1" do
    test "returns workorders ordered inserted at desc, with nulls first" do
      project = insert(:project)
      dataclip = insert(:dataclip)

      %{workflow: workflow, trigger: trigger, job: job} =
        build_workflow(project: project, name: "chw-help")

      workorders =
        insert_list(4, :workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      now = Timex.now()

      runs =
        Enum.map(workorders, fn workorder ->
          insert(:run,
            work_order: workorder,
            dataclip: dataclip,
            starting_trigger: trigger
          )
        end)

      runs
      |> Enum.with_index()
      |> Enum.each(fn {run, index} ->
        started_shift = -50 - index * 10
        finished_shift = -40 - index * 10

        Runs.start_step(run, %{
          "job_id" => job.id,
          "input_dataclip_id" => dataclip.id,
          "started_at" => now |> Timex.shift(seconds: started_shift),
          "finished_at" => now |> Timex.shift(seconds: finished_shift),
          "step_id" => Ecto.UUID.generate()
        })
      end)

      found_workorders =
        Invocation.search_workorders(%Lightning.Projects.Project{
          id: workflow.project_id
        })

      assert found_workorders.page_number == 1
      assert found_workorders.total_pages == 1

      assert workorders
             |> Enum.reverse()
             |> Enum.map(fn workorder -> workorder.id end) ==
               found_workorders.entries
               |> Enum.map(fn workorder -> workorder.id end)
    end
  end

  describe "search_workorders/3" do
    test "filters workorders by two statuses" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)

      insert_list(3, :workorder, workflow: workflow, state: :pending)
      insert_list(2, :workorder, workflow: workflow, state: :crashed)
      insert_list(2, :workorder, workflow: workflow, state: :failed)
      insert_list(1, :workorder, workflow: workflow, state: :pending)
      insert_list(1, :workorder, workflow: workflow, state: :crashed)

      assert %{
               page_number: 1,
               page_size: 10,
               total_entries: 7,
               total_pages: 1,
               entries: entries
             } =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{"status" => ["pending", "crashed"]}),
                 %{
                   page: 1,
                   page_size: 10
                 }
               )

      assert %{
               :pending => 4,
               :crashed => 3
             } = Enum.map(entries, & &1.state) |> Enum.frequencies()
    end

    test "filters workorders by all statuses" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)

      count =
        SearchParams.status_list()
        |> Enum.map(fn status ->
          insert(:workorder, workflow: workflow, state: status)
        end)
        |> Enum.count()

      assert %{
               page_number: 1,
               page_size: 10,
               total_entries: ^count,
               total_pages: 1,
               entries: entries
             } =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{"status" => SearchParams.status_list()}),
                 %{
                   page: 1,
                   page_size: 10
                 }
               )

      assert SearchParams.status_list() |> Enum.frequencies() ==
               Enum.map(entries, & &1.state)
               |> Enum.frequencies()
               |> Map.new(fn {status, count} ->
                 {Atom.to_string(status), count}
               end)
    end

    test "returns a sequence of workorders pages" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)

      insert_list(10, :workorder, workflow: workflow, state: :crashed)

      %{
        page_number: page_number,
        page_size: page_size,
        total_entries: total_entries,
        total_pages: total_pages,
        entries: entries
      } =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"status" => ["crashed"]}),
          %{
            page: 1,
            page_size: 4
          }
        )

      assert {page_number, page_size, total_entries, total_pages,
              length(entries)} == {1, 4, 10, 3, 4}

      %{
        page_number: page_number,
        page_size: page_size,
        total_entries: total_entries,
        total_pages: total_pages,
        entries: entries
      } =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"status" => ["crashed"]}),
          %{
            page: 2,
            page_size: 4
          }
        )

      assert {page_number, page_size, total_entries, total_pages,
              length(entries)} == {2, 4, 10, 3, 4}

      %{
        page_number: page_number,
        page_size: page_size,
        total_entries: total_entries,
        total_pages: total_pages,
        entries: entries
      } =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"status" => ["crashed"]}),
          %{
            page: 3,
            page_size: 4
          }
        )

      assert {page_number, page_size, total_entries, total_pages,
              length(entries)} == {3, 4, 10, 3, 2}
    end

    test "returns paginated workorders with ordering" do
      project = insert(:project)

      %{workflow: workflow1, trigger: trigger1, job: job1, snapshot: snapshot} =
        build_workflow(project: project, name: "workflow-1")

      now = Timex.now()

      %{work_order: wf1_wo1, step: _wf1_step1} =
        create_work_order(project, snapshot, workflow1, job1, trigger1, now, 10)

      %{work_order: wf1_wo2, step: _wf1_step2} =
        create_work_order(project, snapshot, workflow1, job1, trigger1, now, 20)

      %{work_order: wf1_wo3, step: _wf1_step3} =
        create_work_order(project, snapshot, workflow1, job1, trigger1, now, 30)

      %{workflow: workflow2, trigger: trigger2, job: job2, snapshot: snapshot} =
        build_workflow(project: project, name: "workflow-2")

      %{work_order: wf2_wo1, step: _wf2_step1} =
        create_work_order(project, snapshot, workflow2, job2, trigger2, now, 40)

      %{work_order: wf2_wo2, step: _wf2_step2} =
        create_work_order(project, snapshot, workflow2, job2, trigger2, now, 50)

      %{work_order: wf2_wo3, step: _wf2_step3} =
        create_work_order(project, snapshot, workflow2, job2, trigger2, now, 60)

      %{workflow: workflow3, trigger: trigger3, job: job3, snapshot: snapshot} =
        build_workflow(project: project, name: "workflow-3")

      %{work_order: wf3_wo1, step: _wf3_step1} =
        create_work_order(project, snapshot, workflow3, job3, trigger3, now, 70)

      %{work_order: wf3_wo2, step: _wf3_step2} =
        create_work_order(project, snapshot, workflow3, job3, trigger3, now, 80)

      %{work_order: wf3_wo3, step: _wf3_step3} =
        create_work_order(project, snapshot, workflow3, job3, trigger3, now, 90)

      ### PAGE 1 -----------------------------------------------------------------------

      page_one_result =
        get_simplified_page(
          project,
          %{"page" => 1, "page_size" => 3},
          SearchParams.new(%{
            "crash" => "true",
            "failure" => "true",
            "pending" => "true",
            "timeout" => "true",
            "success" => "true"
          })
        )

      # all work_orders in page_one are ordered by finished_at

      expected_order = [wf3_wo3.id, wf3_wo2.id, wf3_wo1.id]

      assert expected_order ==
               page_one_result |> Enum.map(fn workorder -> workorder.id end)

      ### PAGE 2 -----------------------------------------------------------------------

      page_two_result =
        get_simplified_page(
          project,
          %{"page" => 2, "page_size" => 3},
          SearchParams.new(%{
            "crash" => "true",
            "failure" => "true",
            "pending" => "true",
            "timeout" => "true",
            "success" => "true"
          })
        )

      # all work_orders in page_two are ordered by finished_at
      expected_order = [wf2_wo3.id, wf2_wo2.id, wf2_wo1.id]

      assert expected_order ==
               page_two_result |> Enum.map(fn workorder -> workorder.id end)

      ### PAGE 3 -----------------------------------------------------------------------

      page_three_result =
        get_simplified_page(
          project,
          %{"page" => 3, "page_size" => 3},
          SearchParams.new(%{
            "crash" => "true",
            "failure" => "true",
            "pending" => "true",
            "timeout" => "true",
            "success" => "true"
          })
        )

      # all work_orders in page_three are ordered by finished_at
      expected_order = [wf1_wo3.id, wf1_wo2.id, wf1_wo1.id]

      assert expected_order ==
               page_three_result |> Enum.map(fn workorder -> workorder.id end)
    end

    test "filters workorders by state" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)

      pending_workorder = insert(:workorder, workflow: workflow, state: :pending)
      running_workorder = insert(:workorder, workflow: workflow, state: :running)
      success_workorder = insert(:workorder, workflow: workflow, state: :success)
      crashed_workorder = insert(:workorder, workflow: workflow, state: :crashed)
      failed_workorder = insert(:workorder, workflow: workflow, state: :failed)
      killed_workorder = insert(:workorder, workflow: workflow, state: :killed)

      [found_pending_workorder] =
        actual_filter_by_status(project, %{"status" => ["pending"]})

      [found_running_workorder] =
        actual_filter_by_status(project, %{"status" => ["running"]})

      [found_success_workorder] =
        actual_filter_by_status(project, %{"status" => ["success"]})

      [found_crashed_workorder] =
        actual_filter_by_status(project, %{"status" => ["crashed"]})

      [found_failed_workorder] =
        actual_filter_by_status(project, %{"status" => ["failed"]})

      [found_killed_workorder] =
        actual_filter_by_status(project, %{"status" => ["killed"]})

      assert found_pending_workorder.id == pending_workorder.id
      assert found_running_workorder.id == running_workorder.id
      assert found_success_workorder.id == success_workorder.id
      assert found_crashed_workorder.id == crashed_workorder.id
      assert found_failed_workorder.id == failed_workorder.id
      assert found_killed_workorder.id == killed_workorder.id
    end

    test "filters workorders by workflow id" do
      project = insert(:project)

      workflow1 = insert(:workflow, project: project, name: "workflow-1")
      workflow2 = insert(:workflow, project: project, name: "workflow-2")

      insert_list(5, :workorder, workflow: workflow1, state: :success)
      insert_list(3, :workorder, workflow: workflow2, state: :crashed)

      workflow1_results =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"workflow_id" => workflow1.id})
        ).entries

      assert length(workflow1_results) == 5

      assert Enum.all?(workflow1_results, fn wo ->
               wo.workflow_id == workflow1.id
             end)

      workflow2_results =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"workflow_id" => workflow2.id})
        ).entries

      assert length(workflow2_results) == 3

      assert Enum.all?(workflow2_results, fn wo ->
               wo.workflow_id == workflow2.id
             end)
    end

    test "filters workorders by workorder id" do
      project = insert(:project)

      workflow = insert(:workflow, project: project, name: "workflow-1")

      workorder_1 = insert(:workorder, workflow: workflow, state: :success)

      workorder_2 = insert(:workorder, workflow: workflow, state: :success)

      page_result =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"workorder_id" => workorder_1.id})
        )

      assert [entry] = page_result.entries
      assert entry.id == workorder_1.id

      page_result =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"workorder_id" => workorder_2.id})
        )

      assert [entry] = page_result.entries
      assert entry.id == workorder_2.id
    end

    test "filters workorders by last_activity" do
      project = insert(:project)
      _dataclip = insert(:dataclip)

      %{workflow: workflow} =
        build_workflow(project: project, name: "chw-help")

      now = Timex.now()
      past_time = Timex.shift(now, days: -1)
      future_time = Timex.shift(now, days: 1)

      _wo_past =
        insert(:workorder,
          workflow: workflow,
          inserted_at: past_time,
          last_activity: past_time
        )

      wo_now =
        insert(:workorder,
          workflow: workflow,
          inserted_at: past_time,
          last_activity: now
        )

      _wo_future =
        insert(:workorder,
          workflow: workflow,
          inserted_at: past_time,
          last_activity: future_time
        )

      [found_workorder] =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "date_after" => Timex.shift(now, minutes: -1),
            "date_before" => Timex.shift(now, minutes: 1)
          })
        ).entries

      assert found_workorder.id == wo_now.id
    end

    test "filters workorders by workorder inserted_at" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)

      now = Timex.now()
      past_time = Timex.shift(now, days: -1)
      future_time = Timex.shift(now, days: 1)

      insert(:workorder, workflow: workflow, inserted_at: past_time)
      wo_now = insert(:workorder, workflow: workflow, inserted_at: now)
      insert(:workorder, workflow: workflow, inserted_at: future_time)

      [found_workorder] =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "wo_date_after" => Timex.shift(now, minutes: -1),
            "wo_date_before" => Timex.shift(now, minutes: 1)
          })
        ).entries

      assert found_workorder.id == wo_now.id
    end

    # The runs chart's bar link. Not expressible with either date filter above:
    # both work orders here arrived and last moved at the same times, and only
    # their runs differ.
    test "filters workorders by when a run was created, half-open on the end" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow)

      bar_start = ~U[2026-09-08T02:00:00.000000Z]
      bar_end = ~U[2026-09-08T04:00:00.000000Z]

      run_at = fn at ->
        work_order =
          insert(:workorder,
            workflow: workflow,
            trigger: trigger,
            inserted_at: bar_start,
            last_activity: bar_end
          )

        insert(:run,
          work_order: work_order,
          dataclip: build(:dataclip),
          starting_trigger: trigger,
          inserted_at: at
        )

        work_order.id
      end

      before_bar = run_at.(DateTime.add(bar_start, -1, :second))
      inside_bar = run_at.(DateTime.add(bar_start, 30, :minute))
      on_start = run_at.(bar_start)
      # The chart puts a run landing exactly on a boundary in the *later* bar,
      # so the bar that closes here must not claim it.
      on_end = run_at.(bar_end)

      found =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "run_date_after" => bar_start,
            "run_date_before" => bar_end
          })
        ).entries
        |> Enum.map(& &1.id)

      assert Enum.sort(found) == Enum.sort([inside_bar, on_start])
      refute before_bar in found
      refute on_end in found
    end

    # A band of that bar. `run_status` and not `status`, which is the work
    # order's *current* state: the retried work order here is a success now,
    # and the red band that counted its failed run still has to reach it.
    test "filters workorders by the run's own state, not the work order's" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow)

      bar_start = ~U[2026-09-08T02:00:00.000000Z]
      bar_end = ~U[2026-09-08T04:00:00.000000Z]

      run_at = fn wo_state, run_status ->
        work_order =
          insert(:workorder,
            workflow: workflow,
            trigger: trigger,
            state: wo_state,
            last_activity: bar_end
          )

        insert(:run,
          work_order: work_order,
          dataclip: build(:dataclip),
          starting_trigger: trigger,
          state: run_status,
          inserted_at: DateTime.add(bar_start, 30, :minute)
        )

        work_order.id
      end

      retried = run_at.(:success, :failed)
      still_failed = run_at.(:failed, :failed)
      succeeded = run_at.(:success, :success)

      failures =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "run_date_after" => bar_start,
            "run_date_before" => bar_end,
            "run_status" => ["failed", "crashed", "killed", "exception", "lost"]
          })
        ).entries
        |> Enum.map(& &1.id)

      assert Enum.sort(failures) == Enum.sort([retried, still_failed])
      refute succeeded in failures
    end

    # The newest bar is still filling, so its link carries no upper bound.
    test "filters workorders by an open-ended run window" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow)

      now = DateTime.utc_now()

      work_order = insert(:workorder, workflow: workflow, trigger: trigger)

      # Two runs, one either side of the bound: the work order matches on the
      # newer one, and is listed once rather than twice.
      for at <- [DateTime.add(now, -1, :hour), now] do
        insert(:run,
          work_order: work_order,
          dataclip: build(:dataclip),
          starting_trigger: trigger,
          inserted_at: at
        )
      end

      assert [found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "run_date_after" => DateTime.add(now, -1, :minute)
                 })
               ).entries

      assert found.id == work_order.id
    end

    # to be replaced by paginator unit tests
    @tag :skip
    test "filters workorders sets timeout" do
      project = insert(:project)
      workflow = insert(:workflow, project: project)

      SearchParams.status_list()
      |> Enum.map(fn status ->
        insert_list(1_000, :workorder, workflow: workflow, state: status)
      end)

      try do
        Invocation.search_workorders(
          project,
          SearchParams.new(%{"status" => SearchParams.status_list()}),
          %{
            page: 1,
            page_size: 10,
            options: [timeout: 30]
          }
        )
      rescue
        e in [DBConnection.ConnectionError] ->
          assert e.message =~ "timeout"
      end
    end
  end

  describe "searching across workorders" do
    setup do
      project = insert(:project)

      dataclip =
        insert(:dataclip,
          body: %{
            "player" => "Sadio Mane",
            "date_of_birth" => "1992-04-10",
            "fav_color" => "vert foncé"
          },
          type: :global,
          project: project
        )

      %{workflow: workflow, trigger: trigger, job: job, snapshot: snapshot} =
        build_workflow(project: project, name: "chw-help")

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          dataclip: dataclip,
          snapshot: snapshot,
          starting_trigger: trigger
        )

      {:ok, step} =
        Runs.start_step(run, %{
          "job_id" => job.id,
          "input_dataclip_id" => dataclip.id,
          "step_id" => Ecto.UUID.generate()
        })

      insert(:log_line,
        run: run,
        step: step,
        message: "Sadio Mane is playing for Senegal",
        timestamp: Timex.now()
      )

      insert(:log_line,
        run: run,
        step: step,
        message: "Bukayo Saka is playing for England",
        timestamp: Timex.now()
      )

      flush_log_search_index()
      flush_dataclip_search_index()

      %{
        project: project,
        dataclip: dataclip,
        workorder: workorder,
        run: run,
        step: step
      }
    end

    @tag skip: "Ooops. We don't support this yet."
    test "search on UUIDs can find partial string matches at any point in the dataclip UUID",
         %{project: project, dataclip: dataclip} do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => dataclip.id,
                   "search_fields" => ["id"]
                 })
               ).entries

      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => String.slice(dataclip.id, 4, 3),
                   "search_fields" => ["id"]
                 })
               ).entries
    end

    test "search on UUIDs can find partial string matches at any point in the work_order UUID",
         %{project: project, workorder: workorder} do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => workorder.id,
                   "search_fields" => ["id"]
                 })
               ).entries

      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => String.slice(workorder.id, 4, 3),
                   "search_fields" => ["id"]
                 })
               ).entries
    end

    test "search on UUIDs can find partial string matches at any point in the run UUID",
         %{project: project, run: run} do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => run.id,
                   "search_fields" => ["id"]
                 })
               ).entries

      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => String.slice(run.id, 4, 3),
                   "search_fields" => ["id"]
                 })
               ).entries
    end

    test "search on UUIDs can find partial string matches at any point in the step UUID",
         %{project: project, step: step} do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => step.id,
                   "search_fields" => ["id"]
                 })
               ).entries

      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => String.slice(step.id, 7, 2),
                   "search_fields" => ["id"]
                 })
               ).entries
    end

    test "search on logs does NOT return 'stem' matches... only exact matches",
         %{project: project} do
      # Positive control: the log vector is populated, so an exact token matches.
      # Without this, a regression that leaves search_vector NULL would make the
      # negative assertions below pass vacuously.
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "playing",
                   "search_fields" => ["log"]
                 })
               ).entries

      assert [] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "played",
                   "search_fields" => ["log"]
                 })
               ).entries

      assert [] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "playings",
                   "search_fields" => ["log"]
                 })
               ).entries
    end

    test "search on logs can find partial string matches at the start of words",
         %{project: project} do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "Buka",
                   "search_fields" => ["log"]
                 })
               ).entries
    end

    @tag skip: "Ooops. We don't support this yet."
    test "search on logs can find partial string matches at the end of words", %{
      project: project
    } do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "ngland",
                   "search_fields" => ["log"]
                 })
               ).entries
    end

    test "search on logs can find partial string matches across words", %{
      project: project
    } do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "Bukayo Sa",
                   "search_fields" => ["log"]
                 })
               ).entries
    end

    test "search on dataclips can find partial string matches at the start of keys",
         %{
           project: project
         } do
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "date_of",
                   "search_fields" => ["body"]
                 })
               ).entries

      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "bir",
                   "search_fields" => ["body"]
                 })
               ).entries

      assert [] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "irth",
                   "search_fields" => ["body"]
                 })
               ).entries
    end

    test "search on dataclips can find partial string matches at the start of values",
         %{
           project: project
         } do
      # Positive control: the dataclip body vector is populated, so a known body
      # token matches. Without this, a regression that leaves search_vector NULL
      # would make the negative assertion below pass vacuously.
      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "vert",
                   "search_fields" => ["body"]
                 })
               ).entries

      assert [] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "ncé",
                   "search_fields" => ["body"]
                 })
               ).entries

      assert [_found] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "199",
                   "search_fields" => ["body"]
                 })
               ).entries
    end

    test "filters workorders by search term on body and/or run logs and/or workorder, run, or step ID",
         %{project: project, workorder: workorder, run: run, step: step} do
      assert Invocation.search_workorders(
               project,
               SearchParams.new(%{
                 "search_term" => "won't match anything",
                 "search_fields" => ["body", "log"]
               })
             ).entries == []

      assert [found_workorder] =
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "senegal",
                   "search_fields" => ["body", "log"]
                 })
               ).entries

      assert found_workorder.id == workorder.id

      assert [] ==
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "senegal",
                   "search_fields" => ["body"]
                 })
               ).entries

      assert [] ==
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "liverpool",
                   "search_fields" => ["log"]
                 })
               ).entries

      # By ID
      assert [] ==
               Invocation.search_workorders(
                 project,
                 SearchParams.new(%{
                   "search_term" => "nonexistentid",
                   "search_fields" => ["id"]
                 })
               ).entries

      # Search by Workorder, Run, or Step IDs and their parts
      search_ids =
        [workorder.id, run.id, step.id]
        |> Enum.map(fn uuid ->
          [part | _t] = String.split(uuid, "-")
          [part, uuid]
        end)
        |> List.flatten()

      for search_id <- search_ids do
        assert [found_workorder] =
                 Invocation.search_workorders(
                   project,
                   SearchParams.new(%{
                     "search_term" => search_id,
                     "search_fields" =>
                       ["id"] ++
                         Enum.take(["body", "log"], Enum.random([0, 1, 2]))
                   })
                 ).entries

        assert found_workorder.id == workorder.id
      end
    end
  end

  describe "search_workorders with UNION queries" do
    setup do
      project = insert(:project)

      dataclips =
        insert_list(3, :dataclip,
          body: %{
            "search_term" => "findme",
            "body_only" => "unique_body_value",
            "date" => "2024-01-01"
          },
          type: :global,
          project: project
        )

      dataclip = hd(dataclips)

      %{workflow: workflow, trigger: trigger, job: job, snapshot: snapshot} =
        build_workflow(project: project)

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          dataclip: dataclip,
          snapshot: snapshot,
          starting_trigger: trigger
        )

      {:ok, step} =
        Runs.start_step(run, %{
          "job_id" => job.id,
          "input_dataclip_id" => dataclip.id,
          "step_id" => Ecto.UUID.generate()
        })

      # Log lines contains the same "findme" term plus a log-only term
      insert_list(3, :log_line,
        run: run,
        step: step,
        message: "Processing findme with log_only_value",
        timestamp: Timex.now()
      )

      flush_log_search_index()
      flush_dataclip_search_index()

      %{
        project: project,
        workorder: workorder,
        run: run,
        step: step,
        dataclip: dataclip
      }
    end

    test "deduplicates work orders matching both body AND log",
         %{project: project, workorder: workorder} do
      # Search for "findme" which appears in BOTH body and log
      # Body: "search_term" => "findme"
      # Log: "Processing findme with log_only_value"

      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "findme",
            "search_fields" => ["body", "log"]
          })
        )

      # Should return exactly one work order, not duplicates
      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id
    end

    test "handles body-only, log-only, and body+log searches correctly",
         %{project: project, workorder: workorder} do
      # Body contains: "unique_body_value" (only in body, not in log)
      # Log contains: "log_only_value" (only in log, not in body)

      # Test 1: Body-only search finds the work order
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "unique_body",
            "search_fields" => ["body"]
          })
        )

      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id

      # Test 2: Log-only search finds the work order
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "log_only",
            "search_fields" => ["log"]
          })
        )

      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id

      # Test 3: Body+log search with body-only term finds it
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "unique_body",
            "search_fields" => ["body", "log"]
          })
        )

      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id

      # Test 4: Body+log search with log-only term finds it
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "log_only",
            "search_fields" => ["body", "log"]
          })
        )

      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id

      # Test 5: Body+log search with non-matching term finds nothing
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "nonexistent",
            "search_fields" => ["body", "log"]
          })
        )

      assert page.entries == []
    end

    test "with ID search field works correctly",
         %{project: project, workorder: workorder} do
      # Test 1: Search by ID with body+log fields using the work order ID
      [id_part | _] = String.split(workorder.id, "-")

      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => id_part,
            "search_fields" => ["id", "body", "log"]
          })
        )

      # Should find the work order by ID
      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id

      # Test 2: Search by term that's in body AND log with ID field present
      # "findme" appears in both body and log
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "findme",
            "search_fields" => ["id", "body", "log"]
          })
        )

      # Should find by body/log (ID won't match "findme")
      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id

      # Test 3: Verify no duplicates when ID + body + log all enabled
      # and term matches both body and log (not ID)
      page =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "findme",
            "search_fields" => ["id", "body", "log"]
          })
        )

      # Should still return only one result (UNION deduplicates)
      assert length(page.entries) == 1
      assert hd(page.entries).id == workorder.id
    end

    test "preserves all work order associations and preloads",
         %{project: project} do
      [workorder] =
        Invocation.search_workorders(
          project,
          SearchParams.new(%{
            "search_term" => "findme",
            "search_fields" => ["body", "log"]
          })
        ).entries

      # Verify all expected associations are loaded
      assert Ecto.assoc_loaded?(workorder.dataclip)
      assert Ecto.assoc_loaded?(workorder.workflow)
      assert Ecto.assoc_loaded?(workorder.snapshot)
      assert Ecto.assoc_loaded?(workorder.runs)

      # Verify nested associations
      assert [loaded_run] = workorder.runs
      assert Ecto.assoc_loaded?(loaded_run.steps)
      assert [loaded_step] = loaded_run.steps
      assert Ecto.assoc_loaded?(loaded_step.job)
      assert Ecto.assoc_loaded?(loaded_step.input_dataclip)
      assert Ecto.assoc_loaded?(loaded_step.snapshot)
    end
  end

  describe "search_workorders by dataclip_name" do
    test "finds case-insensitive substring matches on workorder input dataclip name" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project, name: "My Test Dataclip")

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      for term <- ["test", "TEST", "clip"] do
        params =
          SearchParams.new(%{
            "search_term" => term,
            "search_fields" => ["dataclip_name"]
          })

        page = Invocation.search_workorders(project, params)
        assert Enum.any?(page.entries, &(&1.id == workorder.id))
      end
    end

    test "does not match when dataclip_name is not enabled" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project, name: "Label Only")

      _workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      params =
        SearchParams.new(%{
          "search_term" => "Label",
          "search_fields" => ["log"]
        })

      page = Invocation.search_workorders(project, params)
      assert length(page.entries) == 0
    end

    test "does not match unnamed workorder dataclip" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip = insert(:dataclip, project: project, name: nil)

      _workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      params =
        SearchParams.new(%{
          "search_term" => "anything",
          "search_fields" => ["dataclip_name"]
        })

      page = Invocation.search_workorders(project, params)
      assert length(page.entries) == 0
    end

    test "matches wiped dataclip names (body/request wiped, name retained)" do
      project = insert(:project)

      %{workflow: workflow, trigger: trigger, snapshot: snapshot} =
        build_workflow(project: project)

      dataclip =
        insert(:dataclip,
          project: project,
          name: "Wiped Name",
          wiped_at: Timex.now()
        )

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      params =
        SearchParams.new(%{
          "search_term" => "Wiped",
          "search_fields" => ["dataclip_name"]
        })

      page = Invocation.search_workorders(project, params)
      assert Enum.any?(page.entries, &(&1.id == workorder.id))
    end
  end

  describe "step logs" do
    test "logs_for_step/1 returns an array of the logs for a given step" do
      step =
        insert(:step,
          log_lines: ["Hello", "I am a", "log"] |> Enum.map(&build_log_map/1)
        )

      log_lines = Invocation.logs_for_step(step)

      assert Enum.count(log_lines) == 3

      assert log_lines |> Enum.map(fn log_line -> log_line.message end) == [
               "Hello",
               "I am a",
               "log"
             ]
    end

    test "assemble_logs_for_step/1 returns a string representation of the logs for a step" do
      step =
        insert(:step,
          log_lines: ["Hello", "I am a", "log"] |> Enum.map(&build_log_map/1)
        )

      log_string = Invocation.assemble_logs_for_step(step)

      assert log_string == "Hello\nI am a\nlog"
    end

    test "assemble_logs_for_step/1 returns nil when given a nil step" do
      assert Invocation.assemble_logs_for_step(nil) == nil
    end

    defp build_log_map(message) do
      %{id: Ecto.UUID.generate(), message: message, timestamp: build(:timestamp)}
    end
  end

  describe "export_workorders/3" do
    setup do
      project = insert(:project)
      user = insert(:user)
      search_params = SearchParams.new(%{})

      {:ok, project: project, user: user, search_params: search_params}
    end

    test "initiates a work orders export successfully and logs the audit event",
         %{
           project: project,
           user: user,
           search_params: search_params
         } do
      Oban.Testing.with_testing_mode(:manual, fn ->
        result =
          Lightning.Invocation.export_workorders(project, user, search_params)

        assert {:ok, %{audit: audit, project_file: project_file}} =
                 result

        assert audit.event == "requested"
        assert audit.item_type == "history_export"
        assert audit.actor_id == user.id
        assert audit.metadata == %{search_params: search_params}

        assert project_file.status == :enqueued
        assert project_file.type == :export
      end)
    end
  end

  describe "get_step_with_dataclips" do
    setup do
      project = insert(:project)
      workflow = insert(:workflow, project: project)
      job = insert(:job, workflow: workflow)
      snapshot = insert(:snapshot, workflow: workflow)

      step =
        insert(:step,
          job: job,
          snapshot: snapshot,
          input_dataclip: build(:dataclip, project: project, body: %{"a" => 1}),
          output_dataclip: build(:dataclip, project: project, body: %{"b" => 2})
        )

      other_project = insert(:project)
      other_workflow = insert(:workflow, project: other_project)
      other_job = insert(:job, workflow: other_workflow)
      other_snapshot = insert(:snapshot, workflow: other_workflow)

      insert(:step,
        job: other_job,
        snapshot: other_snapshot,
        input_dataclip:
          build(:dataclip, project: other_project, body: %{"c" => 1}),
        output_dataclip:
          build(:dataclip, project: other_project, body: %{"d" => 2})
      )

      %{other_project: other_project, project: project, step: step}
    end

    test "returns the step with its input and output dataclips preloaded", %{
      project: project,
      step: step
    } do
      fetched_step = Invocation.get_step_with_dataclips(step.id, project.id)

      assert fetched_step.id == step.id
      assert fetched_step.input_dataclip.body == %{"a" => 1}
      assert fetched_step.output_dataclip.body == %{"b" => 2}
    end

    test "returns nil if the step does not belong to the project", %{
      other_project: other_project,
      step: step
    } do
      assert Invocation.get_step_with_dataclips(step.id, other_project.id) == nil
    end
  end

  describe "logs_for_run/2" do
    setup do
      project = insert(:project)
      dataclip = insert(:dataclip, project: project)

      %{workflow: workflow, trigger: trigger, job: job, snapshot: snapshot} =
        build_workflow(project: project, name: "logs-for-run")

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          dataclip: dataclip,
          snapshot: snapshot,
          starting_trigger: trigger
        )

      {:ok, step} =
        Runs.start_step(run, %{
          "job_id" => job.id,
          "input_dataclip_id" => dataclip.id,
          "step_id" => Ecto.UUID.generate()
        })

      %{project: project, run: run, step: step, job: job}
    end

    test "returns nothing rather than raising without a project", %{run: run} do
      # A session created for an unsaved job carries no project_id, and the
      # comparison raises rather than returning empty. The step sibling has
      # guarded this since it was written.
      assert Invocation.logs_for_run(run.id, nil) == []
    end

    test "returns nothing when the run id is not a uuid", %{project: project} do
      assert Invocation.logs_for_run("not-a-uuid", project.id) == []
    end

    test "counts what each line costs on the wire, not just its text", %{
      project: project,
      run: run,
      step: step
    } do
      # Short messages are the case the bound exists for, and the ids and level
      # ride along with every one of them.
      for n <- 1..2100 do
        insert(:log_line,
          run: run,
          step: step,
          message: "x",
          timestamp: DateTime.add(~U[2026-08-25 10:00:00Z], n, :second)
        )
      end

      assert length(Invocation.logs_for_run(run.id, project.id)) < 2100
    end

    test "keeps the tail of a long log and says how much was left out", %{
      project: project,
      run: run,
      step: step
    } do
      # The failure is usually at the end, and a reader told nothing takes the
      # tail for the whole log.
      for n <- 1..2100 do
        insert(:log_line,
          run: run,
          step: step,
          message: "line #{n}",
          timestamp: DateTime.add(~U[2026-08-25 10:00:00Z], n, :second)
        )
      end

      [omitted | kept] = Invocation.logs_for_run(run.id, project.id)

      assert %{step_id: nil, job_id: nil, level: nil} = omitted
      assert omitted.message =~ "first #{2100 - length(kept)} lines omitted"
      assert List.last(kept).message == "line 2100"
      assert hd(kept).message == "line #{2100 - length(kept) + 1}"
    end

    test "keeps the start of the line that crosses the budget", %{
      project: project,
      run: run,
      step: step
    } do
      # 479 lines of 100 characters and 150 overhead leave 250 for the
      # crossing line, which is under the per-line cap.
      messages =
        ["very first", "start" <> String.duplicate("x", 7_000)] ++
          List.duplicate(String.duplicate("y", 100), 479)

      for {message, n} <- Enum.with_index(messages) do
        insert(:log_line,
          run: run,
          step: step,
          message: message,
          timestamp: DateTime.add(~U[2026-08-25 10:00:00Z], n, :second)
        )
      end

      assert [omitted, crossing | rest] =
               Invocation.logs_for_run(run.id, project.id)

      assert omitted.message =~ "[first 1 line omitted"
      assert crossing.message =~ ~r/^startx* \[rest of this line cut/
      assert length(rest) == 479
    end

    test "a huge line keeps its start without pushing out the lines before it",
         %{project: project, run: run, step: step} do
      for {message, n} <- [
            {"Starting operation", 1},
            {String.duplicate("x", 300_000), 2},
            {"Error: 401 Unauthorized", 3}
          ] do
        insert(:log_line,
          run: run,
          step: step,
          message: message,
          timestamp: DateTime.add(~U[2026-08-25 10:00:00Z], n, :second)
        )
      end

      assert [first, dump, error] = Invocation.logs_for_run(run.id, project.id)
      assert first.message == "Starting operation"
      assert dump.message =~ ~r/^x+ \[rest of this line cut/
      assert byte_size(dump.message) < 9_000
      assert error.message == "Error: 401 Unauthorized"
    end

    test "measures non-Latin text as Apollo renders it, escaped", %{
      project: project,
      run: run,
      step: step
    } do
      # Each of these is three bytes but six characters once escaped as
      # \uXXXX, so the line is under the cap in bytes and over it as sent.
      insert(:log_line,
        run: run,
        step: step,
        message: String.duplicate("ሰ", 2_000),
        timestamp: ~U[2026-08-25 10:00:00Z]
      )

      assert [line] = Invocation.logs_for_run(run.id, project.id)

      assert line.message ==
               String.duplicate("ሰ", 1_333) <>
                 " [rest of this line cut, it ran past what can be sent]"
    end

    test "returns lines oldest first with the step's job attributed", %{
      project: project,
      run: run,
      step: step,
      job: job
    } do
      insert(:log_line,
        run: run,
        step: step,
        message: "second",
        level: :error,
        timestamp: ~U[2026-08-25 10:00:01Z]
      )

      insert(:log_line,
        run: run,
        step: step,
        message: "first",
        level: :info,
        timestamp: ~U[2026-08-25 10:00:00Z]
      )

      assert [
               %{
                 message: "first",
                 level: :info,
                 job_id: first_job_id,
                 step_id: first_step_id
               },
               %{message: "second", level: :error}
             ] = Invocation.logs_for_run(run.id, project.id)

      assert first_job_id == job.id
      assert first_step_id == step.id
    end

    test "returns nil ids for a run-level line with no step", %{
      project: project,
      run: run
    } do
      insert(:log_line,
        run: run,
        step: nil,
        message: "starting worker",
        timestamp: ~U[2026-08-25 10:00:00Z]
      )

      assert [%{message: "starting worker", job_id: nil, step_id: nil}] =
               Invocation.logs_for_run(run.id, project.id)
    end

    test "returns an empty list when the run has no lines", %{
      project: project,
      run: run
    } do
      assert Invocation.logs_for_run(run.id, project.id) == []
    end

    test "excludes lines from other runs", %{
      project: project,
      run: run,
      step: step
    } do
      other_run =
        insert(:run,
          work_order: insert(:workorder),
          dataclip: insert(:dataclip),
          starting_trigger: build(:trigger)
        )

      insert(:log_line, run: run, step: step, message: "mine")
      insert(:log_line, run: other_run, message: "theirs")

      assert [%{message: "mine"}] = Invocation.logs_for_run(run.id, project.id)
    end

    test "returns nothing for a run outside the project", %{
      run: run,
      step: step
    } do
      insert(:log_line, run: run, step: step, message: "mine")

      assert Invocation.logs_for_run(run.id, insert(:project).id) == []
    end
  end

  describe "paginate_log_lines_for/3" do
    test "pages the log lines of the user's projects, narrowed by the filters" do
      user = insert(:user)
      project = insert(:project, project_users: [%{user_id: user.id}])

      %{triggers: [trigger]} =
        workflow = insert(:simple_workflow, project: project)

      %{runs: [run]} =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: build(:dataclip),
          runs: [
            %{
              state: :started,
              dataclip: build(:dataclip),
              starting_trigger: trigger
            }
          ]
        )

      info = insert(:log_line, run: run, level: :info)
      error = insert(:log_line, run: run, level: :error)

      insert(:log_line,
        run:
          insert(:run,
            work_order: insert(:workorder, dataclip: build(:dataclip)),
            dataclip: build(:dataclip),
            starting_trigger: build(:trigger)
          ),
        level: :error
      )

      assert %Scrivener.Page{entries: [%{id: id}], total_entries: 1} =
               Invocation.paginate_log_lines_for(
                 Scope.new(user),
                 %{level: "error"},
                 []
               )

      assert id == error.id

      page =
        Invocation.paginate_log_lines_for(Scope.new(user), %{}, page_size: 1)

      assert %Scrivener.Page{
               page_number: 1,
               page_size: 1,
               total_entries: 2,
               total_pages: 2
             } = page

      assert MapSet.new(
               Invocation.paginate_log_lines_for(Scope.new(user), %{}, []).entries,
               & &1.id
             ) == MapSet.new([info.id, error.id])
    end
  end

  describe "scrubbed_io_for_run/2" do
    setup do
      project = insert(:project)
      workflow = insert(:workflow, project: project)
      snapshot = insert(:snapshot, workflow: workflow)

      work_order =
        insert(:workorder, workflow: workflow, snapshot: snapshot)

      run =
        insert(:run,
          work_order: work_order,
          snapshot: snapshot,
          dataclip: build(:dataclip, project: project),
          starting_job: build(:job, workflow: workflow)
        )

      %{project: project, workflow: workflow, snapshot: snapshot, run: run}
    end

    defp add_step(ctx, name, opts) do
      step =
        insert(
          :step,
          Keyword.merge(
            [
              job: insert(:job, workflow: ctx.workflow, name: name),
              snapshot: ctx.snapshot
            ],
            opts
          )
        )

      insert(:run_step, run: ctx.run, step: step)
      step
    end

    defp clip(project, body), do: build(:dataclip, project: project, body: body)

    test "replaces values with their types", ctx do
      add_step(ctx, "one",
        input_dataclip: clip(ctx.project, %{"n" => 1, "s" => "secret"}),
        output_dataclip: clip(ctx.project, %{"ok" => true})
      )

      assert [
               %{
                 step_name: "one",
                 input: %{"n" => "number", "s" => "string"},
                 output: %{"ok" => "boolean"}
               }
             ] = Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)
    end

    test "returns every step in the run, in the order it ran", ctx do
      # Inserted back to front, so row order cannot stand in for run order.
      add_step(ctx, "second",
        started_at: ~U[2026-09-01 10:00:05Z],
        input_dataclip: clip(ctx.project, %{"b" => 2})
      )

      add_step(ctx, "first",
        started_at: ~U[2026-09-01 10:00:00Z],
        input_dataclip: clip(ctx.project, %{"a" => 1})
      )

      # A step that never started has no time to sort on and belongs last.
      add_step(ctx, "never ran",
        started_at: nil,
        input_dataclip: clip(ctx.project, %{"c" => 3})
      )

      assert ["first", "second", "never ran"] =
               ctx.run.id
               |> Invocation.scrubbed_io_for_run(ctx.project.id)
               |> Enum.map(& &1.step_name)
    end

    test "says so rather than lying when a dataclip was erased", ctx do
      add_step(ctx, "wiped",
        input_dataclip:
          clip(ctx.project, nil) |> Map.put(:wiped_at, DateTime.utc_now())
      )

      assert [%{input: input}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      assert input =~ "erased"
    end

    test "describes a body too large to read instead of reading it", ctx do
      # Incompressible, so it is over the cap by the measure Postgres uses.
      big = for i <- 1..40_000, into: %{}, do: {"k#{i}", Ecto.UUID.generate()}

      add_step(ctx, "huge", input_dataclip: clip(ctx.project, big))

      assert [%{input: input}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      assert input =~ "too large"
    end

    test "measures the body rather than the compressed row", ctx do
      # Over the cap as JSON and well under it once Postgres has compressed
      # it, which is the shape these workflows carry and the case a cap on
      # pg_column_size lets straight through.
      compressible =
        for i <- 1..60_000, into: %{}, do: {"key-#{i}", "the same value"}

      add_step(ctx, "compressible",
        input_dataclip: clip(ctx.project, compressible)
      )

      assert [%{input: input}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      assert input =~ "too large"
    end

    test "says nothing about a dataclip whose body was removed", ctx do
      step =
        add_step(ctx, "emptied", input_dataclip: clip(ctx.project, %{"a" => 1}))

      # Not wiped, just no body: what Invocation.delete_dataclip/1 leaves.
      Lightning.Repo.query!(
        "UPDATE dataclips SET body = NULL WHERE id = $1",
        [Ecto.UUID.dump!(step.input_dataclip_id)]
      )

      assert [%{input: nil}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)
    end

    test "calls a null body null rather than too large", ctx do
      step =
        add_step(ctx, "null output",
          output_dataclip: clip(ctx.project, %{"a" => 1})
        )

      # A body of JSON null, which is a value, not an absent one. Ecto writes
      # SQL NULL for a nil map, so it has to be set as jsonb directly.
      Lightning.Repo.query!(
        "UPDATE dataclips SET body = 'null'::jsonb WHERE id = $1",
        [Ecto.UUID.dump!(step.output_dataclip_id)]
      )

      assert [%{output: output}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      assert output == "null"
    end

    test "says nothing about a step that had no data to read", ctx do
      add_step(ctx, "no input", input_dataclip: nil)

      assert [%{input: nil}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)
    end

    test "keeps the latest steps once the budget is spent", ctx do
      # As much as one dataclip can carry once the key budget has had its say,
      # repeated until the run's own budget runs out.
      dense =
        for i <- 1..50,
            into: %{},
            do:
              {"a-long-enough-key-name-#{i}",
               for(
                 j <- 1..10,
                 into: %{},
                 do: {"another-long-key-name-#{j}", "v"}
               )}

      for n <- 1..8 do
        add_step(ctx, "step-#{n}",
          started_at: DateTime.add(~U[2026-09-01 10:00:00Z], n),
          input_dataclip: clip(ctx.project, dense),
          output_dataclip: clip(ctx.project, dense)
        )
      end

      # Past the budget and with nothing to read either way.
      add_step(ctx, "nothing to read",
        started_at: ~U[2026-09-01 10:00:59Z],
        input_dataclip: nil
      )

      entries = Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      # Every step is still named, and the ones past the budget say why they
      # are not there rather than going missing.
      assert length(entries) == 9

      assert List.last(entries) == %{
               step_name: "nothing to read",
               input: nil,
               output: nil
             }

      assert %{step_name: "step-8", input: %{}} = Enum.at(entries, 7)
      assert %{step_name: "step-1", input: earliest} = hd(entries)
      assert earliest =~ "ran past"
    end

    test "marks a step too large to fit rather than sending it whole", ctx do
      # Long keys up to the scrubber's key budget, so the shape alone is over
      # the run's budget.
      long = String.duplicate("k", 190)

      wide =
        for i <- 1..10, into: %{} do
          {"group-#{i}", for(j <- 1..50, into: %{}, do: {"#{long}-#{j}", "v"})}
        end

      add_step(ctx, "too wide",
        started_at: ~U[2026-09-01 10:00:00Z],
        input_dataclip: clip(ctx.project, wide),
        output_dataclip: clip(ctx.project, wide)
      )

      add_step(ctx, "after",
        started_at: ~U[2026-09-01 10:00:01Z],
        input_dataclip: clip(ctx.project, %{"a" => 1})
      )

      assert [
               %{step_name: "too wide", input: input, output: output},
               %{step_name: "after", input: %{"a" => "number"}}
             ] = Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      for marked <- [input, output], do: assert(marked =~ "ran past")
    end

    test "measures non-Latin keys as Apollo renders them, escaped and pretty",
         ctx do
      # Sized to fit escaped but compact, and not once indented too, so it
      # fails if either half of Apollo's rendering is dropped.
      accented = String.duplicate("\u00e9", 39)

      body =
        for i <- 1..8, into: %{} do
          {"g#{i}", for(j <- 1..50, into: %{}, do: {"#{j}-#{accented}", "v"})}
        end

      entry = %{
        step_name: "accented",
        input: Lightning.Scrubber.scrub_values(body),
        output: nil
      }

      assert byte_size(Jason.encode!(entry, escape: :unicode_safe)) < 100_000

      add_step(ctx, "accented", input_dataclip: clip(ctx.project, body))

      assert [%{input: "[not read" <> _}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)
    end

    test "caps how many keys a wide map carries out", ctx do
      wide = for i <- 1..500, into: %{}, do: {"patient-#{i}", "name"}

      add_step(ctx, "wide", input_dataclip: clip(ctx.project, wide))

      assert [%{input: input}] =
               Invocation.scrubbed_io_for_run(ctx.run.id, ctx.project.id)

      assert map_size(input) < 500
      assert input["..."] =~ "more keys"
    end

    test "returns nothing for a run outside the project", ctx do
      add_step(ctx, "one", input_dataclip: clip(ctx.project, %{"a" => 1}))

      assert Invocation.scrubbed_io_for_run(ctx.run.id, insert(:project).id) ==
               []
    end

    test "returns nothing without a project", ctx do
      add_step(ctx, "one", input_dataclip: clip(ctx.project, %{"a" => 1}))

      assert Invocation.scrubbed_io_for_run(ctx.run.id, nil) == []
    end

    test "returns nothing for a run id that is not a uuid", ctx do
      assert Invocation.scrubbed_io_for_run("not-a-uuid", ctx.project.id) == []
    end
  end

  defp assert_dataclips_list(expected, returned) do
    assert expected
           |> Enum.map(&format_listed/1)
           |> Enum.map(&Map.delete(&1, :project)) ==
             Enum.map(returned, &Map.delete(&1, :project))
  end

  defp format_listed(dataclip) do
    dataclip
    |> Map.put(:body, nil)
    |> Map.put(:request, nil)
  end
end
