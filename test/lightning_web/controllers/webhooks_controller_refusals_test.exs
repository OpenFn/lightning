defmodule LightningWeb.WebhooksControllerRefusalsTest do
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import Mox, only: [set_mox_from_context: 1]

  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.WorkOrder

  setup :set_mox_from_context
  setup [:stub_rate_limiter_ok, :stub_usage_limiter_ok]

  setup %{conn: conn} do
    Mox.stub(Lightning.MockConfig, :cors_origin, fn -> "*" end)
    project = insert(:project)

    method =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :basic,
        username: "caller",
        password: "secret-password"
      )

    workflow = insert(:workflow, project: project)

    trigger =
      insert(:trigger,
        workflow: workflow,
        type: :webhook,
        enabled: true,
        webhook_auth_methods: [method]
      )

    job = insert(:job, workflow: workflow)

    insert(:edge,
      workflow: workflow,
      source_trigger: trigger,
      target_job: job,
      condition_type: :always
    )

    with_snapshot(workflow)

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      trigger: trigger,
      job: job
    }
  end

  defp with_basic(conn, user, pass),
    do:
      put_req_header(
        conn,
        "authorization",
        "Basic " <> Base.encode64("#{user}:#{pass}")
      )

  defp counts,
    do: {Repo.aggregate(WorkOrder, :count), Repo.aggregate(Run, :count)}

  describe "starting a workflow by webhook" do
    test "creates a work order and a run with the request body as input", %{
      conn: conn,
      trigger: trigger
    } do
      conn =
        conn
        |> with_basic("caller", "secret-password")
        |> post("/i/#{trigger.id}", %{"patient" => 42})

      assert %{"work_order_id" => wo_id} = json_response(conn, 200)

      work_order =
        WorkOrder |> Repo.get!(wo_id) |> Repo.preload([:dataclip, :runs])

      assert [%Run{id: run_id}] = work_order.runs
      assert get_resp_header(conn, "x-meta-run-id") == [run_id]

      assert Lightning.Invocation.dataclip_body_for_reading(work_order.dataclip)[
               "data"
             ] == %{"patient" => 42}
    end
  end

  describe "refusals" do
    test "a disabled trigger is refused and creates no work order or run", %{
      conn: conn,
      trigger: trigger
    } do
      trigger |> Ecto.Changeset.change(enabled: false) |> Repo.update!()

      conn
      |> with_basic("caller", "secret-password")
      |> post("/i/#{trigger.id}", %{"patient" => 42})
      |> assert_problem(403, :trigger_disabled, [])

      assert counts() == {0, 0}
    end

    test "missing or wrong credentials are refused and create no work order or run",
         %{conn: conn, trigger: trigger} do
      conn
      |> post("/i/#{trigger.id}", %{"patient" => 42})
      |> assert_problem(401, :unauthenticated, [])

      conn
      |> with_basic("caller", "wrong-password")
      |> post("/i/#{trigger.id}", %{"patient" => 42})
      |> assert_problem(404, :not_found, [])

      assert counts() == {0, 0}
    end

    test "a body over the instance's size limit is refused and creates no work order or run",
         %{trigger: trigger} do
      previous = Application.get_env(:lightning, :max_dataclip_size_bytes)
      Application.put_env(:lightning, :max_dataclip_size_bytes, 1_000_000)

      on_exit(fn ->
        Application.put_env(:lightning, :max_dataclip_size_bytes, previous)
      end)

      assert {:ok,
              %Tesla.Env{status: 413, body: %{"code" => "content_too_large"}}} =
               [
                 {Tesla.Middleware.BaseUrl, LightningWeb.Endpoint.url()},
                 Tesla.Middleware.JSON,
                 {Tesla.Middleware.BasicAuth,
                  username: "caller", password: "secret-password"}
               ]
               |> Tesla.client()
               |> Tesla.post("/i/#{trigger.id}", %{
                 "data" => String.duplicate("a", 2_000_000)
               })

      assert counts() == {0, 0}
    end
  end
end
