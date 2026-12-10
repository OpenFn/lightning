defmodule LightningWeb.API.Workflows.BuildingTest do
  @moduledoc """
  Building a workflow step by step through the API: jobs, their adaptor,
  credential and code, paths between steps, triggers and the workflow's own
  settings. Each change is a `PATCH` that sends the lists it changes.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories
  import Lightning.AdaptorTestHelpers

  setup :isolated_adaptors

  setup %{conn: conn} do
    ensure_adaptor("@openfn/language-common@latest")
    ensure_adaptor("@openfn/language-http@1.2.3")

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    [editor, viewer] = insert_list(2, :user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    %{
      project: project,
      editor: assign_bearer(conn, editor),
      viewer: assign_bearer(conn, viewer)
    }
  end

  # A workflow can't be saved without one enabled trigger and its edge, so a
  # blank workflow is what the editor starts with: a webhook trigger and one
  # empty job.
  defp create_blank(conn, project) do
    conn
    |> post(
      ~p"/api/projects/#{project.id}/workflows",
      Jason.encode!(%{
        name: "blank",
        triggers: [%{id: "t", type: "webhook", enabled: true}],
        jobs: [%{id: "j", name: "New job", body: "// start here"}],
        edges: [
          %{source_trigger_id: "t", target_job_id: "j", condition_type: "always"}
        ]
      })
    )
    |> json_response(201)
    |> Map.fetch!("workflow")
  end

  defp patch_workflow(conn, project, workflow, body) do
    patch(
      conn,
      ~p"/api/projects/#{project.id}/workflows/#{workflow["id"]}",
      Jason.encode!(body)
    )
  end

  defp graph(trigger_id, jobs, edges, trigger \\ %{}) do
    %{
      triggers: [
        Map.merge(%{id: trigger_id, type: "webhook", enabled: true}, trigger)
      ],
      jobs: jobs,
      edges: edges
    }
  end

  test "an editor creates a blank workflow, and a viewer lists and opens it",
       %{editor: editor, viewer: viewer, project: project} do
    workflow = create_blank(editor, project)

    assert %{"name" => "blank", "jobs" => [%{"name" => "New job"}]} = workflow
    assert [%{"type" => "webhook", "enabled" => true}] = workflow["triggers"]

    assert %{"workflows" => [%{"id" => id}]} =
             viewer
             |> get(~p"/api/projects/#{project.id}/workflows")
             |> json_response(200)

    assert id == workflow["id"]

    assert %{"workflow" => %{"id" => ^id}} =
             viewer
             |> get(~p"/api/projects/#{project.id}/workflows/#{id}")
             |> json_response(200)

    viewer
    |> patch_workflow(project, workflow, %{name: "x"})
    |> assert_problem(403, :forbidden, [])
  end

  test "an editor adds a job with its adaptor, version, credential and code, connects it, then removes it",
       %{editor: conn, project: project} do
    workflow = create_blank(conn, project)
    credential = insert(:project_credential, project: project)
    [%{"id" => trigger_id}] = workflow["triggers"]
    job_id = Ecto.UUID.generate()

    job = %{
      id: job_id,
      name: "Fetch",
      adaptor: "@openfn/language-http@1.2.3",
      body: "get('/patients')",
      project_credential_id: credential.id
    }

    edge = %{
      id: Ecto.UUID.generate(),
      source_trigger_id: trigger_id,
      target_job_id: job_id,
      condition_type: "always"
    }

    added =
      conn
      |> patch_workflow(project, workflow, graph(trigger_id, [job], [edge]))
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [
             %{
               "id" => ^job_id,
               "adaptor" => "@openfn/language-http@1.2.3",
               "body" => "get('/patients')",
               "project_credential_id" => credential_id
             }
           ] = added["jobs"]

    assert credential_id == credential.id

    assert [%{"source_trigger_id" => ^trigger_id, "target_job_id" => ^job_id}] =
             added["edges"]

    other_id = Ecto.UUID.generate()

    removed =
      conn
      |> patch_workflow(project, workflow, %{
        jobs: [%{id: other_id, name: "Other", body: "fn(s => s)"}],
        edges: [
          %{
            source_trigger_id: trigger_id,
            target_job_id: other_id,
            condition_type: "always"
          }
        ]
      })
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [%{"id" => ^other_id}] = removed["jobs"]
    refute Lightning.Repo.get(Lightning.Workflows.Job, job_id)
  end

  test "an editor connects steps on success, on failure, by a JavaScript expression, and switches a path off; a cycle is refused",
       %{editor: conn, project: project} do
    workflow = create_blank(conn, project)
    [%{"id" => t}] = workflow["triggers"]
    [a, b, c, d] = for _ <- 1..4, do: Ecto.UUID.generate()

    jobs =
      for {id, name} <- [{a, "a"}, {b, "b"}, {c, "c"}, {d, "d"}],
          do: %{id: id, name: name, body: "fn(s => s)"}

    edges = [
      %{source_trigger_id: t, target_job_id: a, condition_type: "always"},
      %{source_job_id: a, target_job_id: b, condition_type: "on_job_success"},
      %{source_job_id: a, target_job_id: c, condition_type: "on_job_failure"},
      %{
        source_job_id: a,
        target_job_id: d,
        condition_type: "js_expression",
        condition_expression: "state.data.length > 0",
        condition_label: "has data",
        enabled: false
      }
    ]

    saved =
      conn
      |> patch_workflow(project, workflow, graph(t, jobs, edges))
      |> json_response(200)
      |> Map.fetch!("workflow")

    by_target = Map.new(saved["edges"], &{&1["target_job_id"], &1})
    assert by_target[b]["condition_type"] == "on_job_success"
    assert by_target[c]["condition_type"] == "on_job_failure"

    assert %{
             "condition_type" => "js_expression",
             "condition_expression" => "state.data.length > 0",
             "condition_label" => "has data",
             "enabled" => false
           } = by_target[d]

    cyclic =
      saved["edges"] ++
        [%{source_job_id: b, target_job_id: a, condition_type: "always"}]

    body =
      conn
      |> patch_workflow(project, workflow, %{edges: cyclic})
      |> assert_problem(422, :invalid)

    assert Enum.any?(body["errors"], &(&1["code"] == "cycle"))
  end

  test "an editor configures a webhook trigger: reply after completion with status codes, and a custom path",
       %{editor: conn, project: project} do
    workflow = create_blank(conn, project)
    [%{"id" => t}] = workflow["triggers"]
    a = Ecto.UUID.generate()

    saved =
      conn
      |> patch_workflow(
        project,
        workflow,
        graph(
          t,
          [%{id: a, name: "a", body: "fn(s => s)"}],
          [%{source_trigger_id: t, target_job_id: a, condition_type: "always"}],
          %{
            webhook_reply: "after_completion",
            webhook_response_config: %{success_code: 202, error_code: 422},
            custom_path: "intake"
          }
        )
      )
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [
             %{
               "id" => ^t,
               "type" => "webhook",
               "webhook_reply" => "after_completion",
               "webhook_response_config" => %{
                 "success_code" => 202,
                 "error_code" => 422
               },
               "custom_path" => "intake"
             }
           ] = saved["triggers"]
  end

  test "an editor switches the trigger to cron: the webhook settings are cleared, and a step's output can feed the next run",
       %{editor: conn, project: project} do
    workflow = create_blank(conn, project)
    [%{"id" => t}] = workflow["triggers"]
    a = Ecto.UUID.generate()
    jobs = [%{id: a, name: "a", body: "fn(s => s)"}]
    edges = [%{source_trigger_id: t, target_job_id: a, condition_type: "always"}]

    conn
    |> patch_workflow(
      project,
      workflow,
      graph(t, jobs, edges, %{
        webhook_reply: "after_completion",
        custom_path: "x1"
      })
    )
    |> json_response(200)

    saved =
      conn
      |> patch_workflow(project, workflow, %{
        triggers: [
          %{
            id: t,
            type: "cron",
            enabled: true,
            cron_expression: "*/5 * * * *"
          }
        ]
      })
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [
             %{
               "type" => "cron",
               "cron_expression" => "*/5 * * * *",
               "cron_cursor_job_id" => nil,
               "custom_path" => nil,
               "webhook_reply" => nil,
               "webhook_response_config" => nil
             }
           ] = saved["triggers"]

    cursor =
      conn
      |> patch_workflow(project, workflow, %{
        triggers: [
          %{
            id: t,
            type: "cron",
            cron_expression: "*/5 * * * *",
            cron_cursor_job_id: a
          }
        ]
      })
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [%{"cron_cursor_job_id" => ^a}] = cursor["triggers"]
  end

  test "an editor turns a workflow off and on, sets its concurrency and turns off job logs",
       %{editor: conn, project: project} do
    workflow = create_blank(conn, project)
    [%{"id" => t}] = workflow["triggers"]
    a = Ecto.UUID.generate()

    conn
    |> patch_workflow(
      project,
      workflow,
      graph(t, [%{id: a, name: "a", body: "fn(s => s)"}], [
        %{source_trigger_id: t, target_job_id: a, condition_type: "always"}
      ])
    )
    |> json_response(200)

    off =
      conn
      |> patch_workflow(project, workflow, %{
        triggers: [%{id: t, type: "webhook", enabled: false}],
        concurrency: 2,
        enable_job_logs: false
      })
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [%{"enabled" => false}] = off["triggers"]
    assert off["concurrency"] == 2
    assert off["enable_job_logs"] == false

    on =
      conn
      |> patch_workflow(project, workflow, %{
        triggers: [%{id: t, type: "webhook", enabled: true}]
      })
      |> json_response(200)
      |> Map.fetch!("workflow")

    assert [%{"enabled" => true}] = on["triggers"]
  end
end
