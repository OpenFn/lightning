defmodule Lightning.WorkerLargeOutputTest do
  @moduledoc """
  A real worker sends each step's output to Lightning over the worker socket,
  by default as an escaped JSON string. Decoding a message can need many times
  its size in memory, which Phoenix caps per socket with
  `:max_parse_heap_size` (see `LightningWeb.WorkerSocket`). At Phoenix's
  default cap, a 3.65 MB message closed the socket and the run never finished.
  """
  use LightningWeb.ConnCase, async: false

  import Ecto.Query
  import Lightning.AdaptorTestHelpers
  import Lightning.Factories
  import Mox

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo
  alias Lightning.Runs
  alias Lightning.Runs.Events
  alias Lightning.Runtime.RuntimeManager
  alias Lightning.WorkOrders
  alias Lightning.Workflows.Snapshot

  setup :set_mox_from_context
  setup :verify_on_exit!

  setup_all do
    Mox.stub_with(Lightning.MockConfig, Lightning.Config.API)
    Mox.stub_with(LightningMock, Lightning.API)

    Mox.stub_with(
      Lightning.Extensions.MockUsageLimiter,
      Lightning.Extensions.UsageLimiter
    )

    opts =
      Application.get_env(:lightning, RuntimeManager)
      |> Keyword.merge(
        name: LargeOutputTestRuntimeManager,
        start: true,
        endpoint: LightningWeb.Endpoint,
        log: :debug,
        port: Enum.random(3334..4444),
        worker_secret: Lightning.Config.worker_secret()
      )

    runtime_manager =
      start_supervised!({RuntimeManager, opts}, restart: :temporary)

    %{uri: LightningWeb.Endpoint.url(), runtime_manager: runtime_manager}
  end

  setup [
    :isolated_adaptors,
    :register_and_log_in_superuser,
    :stub_rate_limiter_ok
  ]

  setup do
    seed_adaptor_package(
      "@openfn/language-common",
      "3.0.2"
    )

    :ok
  end

  # 20,000 rows: 3.0 MB of output, sent as a 3.65 MB message.
  @tag :integration
  @tag timeout: 300_000
  test "a 3.65 MB step:complete message is saved, and the next run succeeds",
       context do
    assert byte_size(run_rows!(context, 20_000)) > 2_900_000
    assert byte_size(run_rows!(context, 100)) < 50_000
  end

  # 42,000 rows: 6.3 MB of output, sent as a 7.7 MB message. The largest of
  # this shape the worker socket's limit decodes is about 47,500 rows.
  @tag :integration
  @tag timeout: 300_000
  test "a 7.7 MB step:complete message is saved, and the next run succeeds",
       context do
    assert byte_size(run_rows!(context, 42_000)) > 6_000_000
    assert byte_size(run_rows!(context, 100)) < 50_000
  end

  # Runs a one-step workflow whose step returns `rows` synthetic records,
  # waits for it to succeed, checks every record was saved, and returns the
  # saved output as JSON.
  defp run_rows!(%{uri: uri, runtime_manager: runtime_manager}, rows) do
    trigger = build(:trigger, type: :webhook, enabled: true)
    job = build(:job, body: rows_expression(rows))

    workflow =
      build(:workflow, project: insert(:project))
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, condition_type: :always)
      |> insert()

    Snapshot.create(workflow)

    client =
      Tesla.client(
        [{Tesla.Middleware.BaseUrl, uri}, Tesla.Middleware.JSON],
        {Tesla.Adapter.Finch, name: Lightning.Finch, receive_timeout: 35_000}
      )

    assert %{status: 200, body: %{"work_order_id" => work_order_id}} =
             Tesla.post!(client, "/i/#{trigger.id}", %{"x" => 1})

    assert %{runs: [run]} = WorkOrders.get(work_order_id, include: [:runs])

    Events.subscribe(run)
    await_run_success(run.id, runtime_manager)

    assert [%{output_dataclip_id: dataclip_id}] =
             Runs.get(run.id, include: [:steps]).steps

    assert dataclip_id, "the step's output was not saved"

    body =
      from(d in Dataclip, where: d.id == ^dataclip_id, select: d.body)
      |> Repo.one!()

    assert length(body["rows"]) == rows

    Jason.encode!(body)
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

  @failure_states Lightning.Run.final_states() -- [:success]

  # A closed socket leaves the run `started`, so a bounded wait turns that
  # into a failure instead of a hang.
  defp await_run_success(run_id, runtime_manager) do
    ref = Process.monitor(runtime_manager)

    receive do
      %Events.RunUpdated{run: %{id: ^run_id, state: :success}} ->
        Process.demonitor(ref, [:flush])

      %Events.RunUpdated{run: %{id: ^run_id, state: state}}
      when state in @failure_states ->
        Process.demonitor(ref, [:flush])
        flunk("run #{run_id} finished with state #{state}")

      {:DOWN, ^ref, :process, _pid, reason} ->
        flunk("runtime manager exited: #{inspect(reason)}")
    after
      90_000 ->
        Process.demonitor(ref, [:flush])

        flunk(
          "run #{run_id} did not finish within 90s; it is " <>
            "#{inspect(Runs.get(run_id).state)}"
        )
    end
  end
end
