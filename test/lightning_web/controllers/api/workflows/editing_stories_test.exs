defmodule LightningWeb.API.Workflows.EditingStoriesTest do
  @moduledoc """
  The editing a person does in the workflow editor, done through
  `PATCH /api/projects/:project_id/workflows/:id`: each test reads the
  workflow, changes it and sends it back.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{conn: conn, project: project} do
    workflow = insert(:simple_workflow, project: project)

    body =
      conn
      |> get(~p"/api/projects/#{project.id}/workflows/#{workflow.id}")
      |> json_response(200)
      |> Map.fetch!("workflow")

    %{workflow: workflow, body: body}
  end

  defp patch_workflow(conn, project, workflow, changes) do
    patch(
      conn,
      ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
      Jason.encode!(changes)
    )
  end

  test "adds a job with code, connected on success", %{
    conn: conn,
    project: project,
    workflow: workflow,
    body: body
  } do
    [job] = body["jobs"]
    new_id = Ecto.UUID.generate()

    conn =
      patch_workflow(conn, project, workflow, %{
        jobs: body["jobs"] ++ [%{id: new_id, name: "load", body: "fn(s => s)"}],
        edges:
          body["edges"] ++
            [
              %{
                id: Ecto.UUID.generate(),
                source_job_id: job["id"],
                target_job_id: new_id,
                condition_type: "on_job_success"
              }
            ]
      })

    assert %{"workflow" => %{"jobs" => jobs, "edges" => edges}} =
             json_response(conn, 200)

    assert %{"body" => "fn(s => s)"} = Enum.find(jobs, &(&1["id"] == new_id))

    assert %{"condition_type" => "on_job_success"} =
             Enum.find(edges, &(&1["target_job_id"] == new_id))
  end

  test "removes a job with its edges", %{
    conn: conn,
    project: project,
    workflow: workflow,
    body: body
  } do
    [trigger] = body["triggers"]
    replacement = Ecto.UUID.generate()
    edge_id = Ecto.UUID.generate()

    conn =
      patch_workflow(conn, project, workflow, %{
        jobs: [%{id: replacement, name: "other", body: "fn(s => s)"}],
        edges: [
          %{
            id: edge_id,
            source_trigger_id: trigger["id"],
            target_job_id: replacement,
            condition_type: "always"
          }
        ]
      })

    assert %{
             "workflow" => %{
               "jobs" => [%{"id" => ^replacement}],
               "edges" => [%{"id" => ^edge_id}]
             }
           } = json_response(conn, 200)
  end

  test "edges take a JavaScript condition and can be switched off", %{
    conn: conn,
    project: project,
    workflow: workflow,
    body: body
  } do
    [job] = body["jobs"]
    second = Ecto.UUID.generate()

    conn =
      patch_workflow(conn, project, workflow, %{
        jobs: body["jobs"] ++ [%{id: second, name: "two", body: "fn(s => s)"}],
        edges:
          body["edges"] ++
            [
              %{
                id: Ecto.UUID.generate(),
                source_job_id: job["id"],
                target_job_id: second,
                condition_type: "js_expression",
                condition_expression: "state.ok",
                enabled: false
              }
            ]
      })

    assert %{"workflow" => %{"edges" => edges}} = json_response(conn, 200)

    assert %{
             "condition_type" => "js_expression",
             "condition_expression" => "state.ok",
             "enabled" => false
           } = Enum.find(edges, &(&1["target_job_id"] == second))
  end

  test "a cycle is refused", %{
    conn: conn,
    project: project,
    workflow: workflow,
    body: body
  } do
    [job] = body["jobs"]

    conn =
      patch_workflow(conn, project, workflow, %{
        edges:
          body["edges"] ++
            [
              %{
                id: Ecto.UUID.generate(),
                source_job_id: job["id"],
                target_job_id: job["id"],
                condition_type: "always"
              }
            ]
      })

    assert conn.status == 422
    assert %{"code" => "invalid", "errors" => errors} = json_response(conn, 422)
    assert Enum.any?(errors, &(&1["code"] == "cycle"))
  end

  test "a webhook replies after completion with its own status codes and custom path",
       %{conn: conn, project: project, workflow: workflow, body: body} do
    [trigger] = body["triggers"]

    conn =
      patch_workflow(conn, project, workflow, %{
        triggers: [
          Map.merge(trigger, %{
            "webhook_reply" => "after_completion",
            "webhook_response_config" => %{
              "success_code" => 202,
              "error_code" => 500
            },
            "custom_path" => "intake"
          })
        ]
      })

    assert %{"workflow" => %{"triggers" => [saved]}} = json_response(conn, 200)

    assert %{
             "webhook_reply" => "after_completion",
             "webhook_response_config" => %{
               "success_code" => 202,
               "error_code" => 500
             },
             "custom_path" => "intake"
           } = saved
  end

  test "changing a webhook to cron clears the webhook's settings and sets the cursor",
       %{conn: conn, project: project, workflow: workflow, body: body} do
    [trigger] = body["triggers"]
    [job] = body["jobs"]

    conn =
      patch_workflow(conn, project, workflow, %{
        triggers: [
          Map.merge(trigger, %{
            "type" => "cron",
            "cron_expression" => "0 6 * * *",
            "cron_cursor_job_id" => job["id"]
          })
        ]
      })

    assert %{"workflow" => %{"triggers" => [saved]}} = json_response(conn, 200)

    assert %{
             "type" => "cron",
             "cron_expression" => "0 6 * * *",
             "cron_cursor_job_id" => cursor,
             "webhook_reply" => nil,
             "custom_path" => nil
           } = saved

    assert cursor == job["id"]
  end

  test "turns a workflow off and on through its triggers", %{
    conn: conn,
    project: project,
    workflow: workflow,
    body: body
  } do
    [trigger] = body["triggers"]

    conn1 =
      patch_workflow(conn, project, workflow, %{
        triggers: [Map.put(trigger, "enabled", false)]
      })

    assert %{"workflow" => %{"triggers" => [%{"enabled" => false}]}} =
             json_response(conn1, 200)

    conn2 =
      patch_workflow(conn, project, workflow, %{
        triggers: [Map.put(trigger, "enabled", true)]
      })

    assert %{"workflow" => %{"triggers" => [%{"enabled" => true}]}} =
             json_response(conn2, 200)
  end

  test "sets concurrency and turns off job logs", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    conn =
      patch_workflow(conn, project, workflow, %{
        concurrency: 2,
        enable_job_logs: false
      })

    assert %{"workflow" => %{"concurrency" => 2, "enable_job_logs" => false}} =
             json_response(conn, 200)
  end

  test "attaches a project credential to a job", %{
    conn: conn,
    project: project,
    workflow: workflow,
    body: body,
    user: user
  } do
    project_credential =
      insert(:project_credential,
        project: project,
        credential: build(:credential, user: user)
      )

    [job] = body["jobs"]

    conn =
      patch_workflow(conn, project, workflow, %{
        jobs: [Map.put(job, "project_credential_id", project_credential.id)]
      })

    assert %{"workflow" => %{"jobs" => [saved]}} = json_response(conn, 200)
    assert saved["project_credential_id"] == project_credential.id
  end

  @tag role: :viewer
  test "a viewer reads the workflow but can't edit it", %{
    conn: conn,
    project: project,
    workflow: workflow
  } do
    conn = patch_workflow(conn, project, workflow, %{name: "nope"})

    assert_problem(conn, 403, :forbidden, [])
  end

  test "v3 shows a webhook trigger's URL", %{
    conn: conn,
    project: project,
    body: body
  } do
    [trigger] = body["triggers"]

    conn =
      get(conn, ~p"/api/v3/projects/#{project.id}/workflows?include=triggers")

    assert %{"included" => [%{"attributes" => %{"webhook_url" => url}}]} =
             json_response(conn, 200)

    assert url == LightningWeb.Endpoint.url() <> "/i/#{trigger["id"]}"
  end
end
