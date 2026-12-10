defmodule LightningWeb.WebhooksControllerRefusalsTest do
  @moduledoc """
  A webhook caller starts a workflow by sending a request, and a refused
  request leaves nothing behind: no work order, no run and no dataclip.
  """
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Mox

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.WorkOrder

  @moduletag capture_log: true

  setup :set_mox_from_context
  setup :verify_on_exit!
  setup [:stub_rate_limiter_ok, :stub_usage_limiter_ok]

  setup do
    Mox.stub(Lightning.MockConfig, :cors_origin, fn -> "*" end)

    project = insert(:project)

    %{triggers: [trigger]} =
      insert(:simple_workflow, project: project)
      |> Repo.preload(:triggers)
      |> with_snapshot()

    %{trigger: trigger, project: project}
  end

  defp nothing_created do
    assert Repo.aggregate(WorkOrder, :count) == 0
    assert Repo.aggregate(Run, :count) == 0
    assert Repo.aggregate(Dataclip, :count) == 0
  end

  test "a request creates a work order and a run with its body as input", %{
    conn: conn,
    trigger: trigger
  } do
    conn = post(conn, "/i/#{trigger.id}", %{"patient" => 7})

    [work_order_id] = get_resp_header(conn, "x-meta-work-order-id")
    [run_id] = get_resp_header(conn, "x-meta-run-id")
    assert json_response(conn, 200) == %{"work_order_id" => work_order_id}

    run = Repo.get!(Run, run_id)
    assert run.work_order_id == work_order_id
    assert Lightning.Runs.get_dataclip_body(run) == ~s({"patient": 7})
  end

  test "a disabled trigger is refused and creates nothing", %{
    conn: conn,
    trigger: trigger
  } do
    trigger |> Ecto.Changeset.change(enabled: false) |> Repo.update!()

    conn
    |> post("/i/#{trigger.id}", %{"patient" => 7})
    |> assert_problem(403, :trigger_disabled, [])

    nothing_created()
  end

  test "missing or wrong webhook credentials are refused and create nothing",
       %{conn: conn, trigger: trigger, project: project} do
    auth_method =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :api,
        api_key: "the-right-key"
      )

    trigger
    |> Repo.preload(:webhook_auth_methods)
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_assoc(:webhook_auth_methods, [auth_method])
    |> Repo.update!()

    conn
    |> post("/i/#{trigger.id}", %{"patient" => 7})
    |> assert_problem(401, :unauthenticated, [])

    build_conn()
    |> put_req_header("x-api-key", "the-wrong-key")
    |> post("/i/#{trigger.id}", %{"patient" => 7})
    |> assert_problem(404, :not_found, [])

    nothing_created()
  end

  test "a body over the instance's size limit is refused and creates nothing",
       %{trigger: trigger} do
    previous = Application.get_env(:lightning, :max_dataclip_size_bytes)
    Application.put_env(:lightning, :max_dataclip_size_bytes, 1_000_000)

    on_exit(fn ->
      Application.put_env(:lightning, :max_dataclip_size_bytes, previous)
    end)

    assert {:ok,
            %Tesla.Env{
              status: 413,
              body: %{"status" => 413, "code" => "content_too_large"}
            }} =
             [
               {Tesla.Middleware.BaseUrl, LightningWeb.Endpoint.url()},
               Tesla.Middleware.JSON
             ]
             |> Tesla.client()
             |> Tesla.post("/i/#{trigger.id}", %{
               "a" => String.duplicate("a", 2_000_000)
             })

    nothing_created()
  end
end
