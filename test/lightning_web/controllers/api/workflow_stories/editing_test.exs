defmodule LightningWeb.API.WorkflowStories.EditingTest do
  @moduledoc """
  WORKFLOW-01, -02, -05, -07, -10 to -18, -21 to -23, -28 to -31: the stories
  the public workflow routes already carry, held to the spec.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.AdaptorTestHelpers
  import Lightning.Factories
  import LightningWeb.WorkflowStoriesHelpers

  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  setup do
    project = insert(:project)
    %{project: project, editor: member(project, :editor)}
  end

  defp patch_workflow(conn, user, workflow, body),
    do:
      conn
      |> as(user)
      |> patch(
        ~p"/api/projects/#{workflow.project_id}/workflows/#{workflow.id}",
        Jason.encode!(body)
      )

  defp graph(workflow) do
    %{
      "jobs" =>
        Enum.map(workflow.jobs, &Map.take(&1, [:id, :name, :body, :adaptor])),
      "triggers" =>
        Enum.map(workflow.triggers, &Map.take(&1, [:id, :type, :enabled])),
      "edges" =>
        Enum.map(
          workflow.edges,
          &Map.take(&1, [
            :id,
            :source_trigger_id,
            :source_job_id,
            :target_job_id,
            :condition_type,
            :enabled
          ])
        )
    }
  end

  describe "WORKFLOW-01 viewer lists a project's workflows" do
    test "a viewer sees the project's workflows, and a stranger is refused",
         %{conn: conn, project: project} do
      workflow = workflow_in(project, name: "listed")
      viewer = member(project, :viewer)

      assert %{"workflows" => [%{"id" => id, "name" => "listed"}]} =
               conn
               |> as(viewer)
               |> get(~p"/api/projects/#{project.id}/workflows")
               |> json_response(200)

      assert id == workflow.id

      assert %{"code" => "forbidden"} =
               conn
               |> as(insert(:user))
               |> get(~p"/api/projects/#{project.id}/workflows")
               |> json_response(403)
    end
  end

  describe "WORKFLOW-02 editor creates a blank workflow" do
    test "an editor creates one with a webhook trigger and one empty step; a viewer is refused",
         %{conn: conn, project: project, editor: editor} do
      blank = %{
        name: "blank",
        triggers: [%{id: "webhook", type: "webhook", enabled: false}],
        jobs: [
          %{id: "first", name: "First step", body: "// Add operations here"}
        ],
        edges: [
          %{
            source_trigger_id: "webhook",
            target_job_id: "first",
            condition_type: "always"
          }
        ]
      }

      assert %{
               "workflow" => %{
                 "name" => "blank",
                 "jobs" => [%{"body" => "// Add operations here"}],
                 "triggers" => [%{"type" => "webhook", "enabled" => false}]
               }
             } =
               conn
               |> as(editor)
               |> post(
                 ~p"/api/projects/#{project.id}/workflows",
                 Jason.encode!(blank)
               )
               |> json_response(201)

      assert %{"code" => "forbidden"} =
               conn
               |> as(member(project, :viewer))
               |> post(
                 ~p"/api/projects/#{project.id}/workflows",
                 Jason.encode!(%{blank | name: "nope"})
               )
               |> json_response(403)
    end
  end

  describe "WORKFLOW-05 and -07 viewer opens a workflow and inspects a step" do
    test "a viewer reads the workflow with each step's code and settings, but can't change it",
         %{conn: conn, project: project} do
      workflow = workflow_in(project)
      viewer = member(project, :viewer)
      [job] = workflow.jobs

      assert %{"workflow" => %{"jobs" => [read_job]}} =
               conn
               |> as(viewer)
               |> get(~p"/api/projects/#{project.id}/workflows/#{workflow.id}")
               |> json_response(200)

      assert read_job["body"] == job.body
      assert read_job["adaptor"] == job.adaptor
      assert Map.has_key?(read_job, "project_credential_id")

      assert %{"code" => "forbidden"} =
               conn
               |> patch_workflow(viewer, workflow, %{name: "renamed"})
               |> json_response(403)
    end
  end

  describe "WORKFLOW-10 to -14 editor manages jobs" do
    setup :isolated_adaptors

    test "adds a job with an adaptor, version, credential and code, then removes it",
         %{conn: conn, project: project, editor: editor} do
      seed_adaptor_package("@openfn/language-http", "6.4.0")
      workflow = workflow_in(project)
      [job] = workflow.jobs
      credential = insert(:project_credential, project: project)
      new_id = Ecto.UUID.generate()

      body =
        graph(workflow)
        |> Map.update!("jobs", fn jobs ->
          jobs ++
            [
              %{
                id: new_id,
                name: "second",
                adaptor: "@openfn/language-http@6.4.0",
                body: "get('/patients')",
                project_credential_id: credential.id
              }
            ]
        end)
        |> Map.update!("edges", fn edges ->
          edges ++
            [
              %{
                source_job_id: job.id,
                target_job_id: new_id,
                condition_type: "on_job_success"
              }
            ]
        end)

      assert %{"workflow" => %{"jobs" => jobs}} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(200)

      added = Enum.find(jobs, &(&1["id"] == new_id))
      assert added["adaptor"] == "@openfn/language-http@6.4.0"
      assert added["body"] == "get('/patients')"
      assert added["project_credential_id"] == credential.id

      assert %{"workflow" => %{"jobs" => [%{"id" => kept}], "edges" => edges}} =
               conn
               |> patch_workflow(editor, workflow, graph(workflow))
               |> json_response(200)

      assert kept == job.id
      assert length(edges) == 1
    end

    test "a credential from another project is refused",
         %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)
      foreign = insert(:project_credential)

      body =
        graph(workflow)
        |> Map.update!("jobs", fn [job] ->
          [Map.put(job, :project_credential_id, foreign.id)]
        end)

      assert %{"code" => "invalid"} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(422)
    end
  end

  describe "WORKFLOW-15 and -16 editor connects steps and switches off a path" do
    setup %{project: project} do
      %{workflow: workflow_in(project)}
    end

    for condition <- ~w(on_job_success on_job_failure js_expression) do
      test "a #{condition} path", %{
        conn: conn,
        workflow: workflow,
        editor: editor
      } do
        [job] = workflow.jobs
        next_id = Ecto.UUID.generate()

        body =
          graph(workflow)
          |> Map.update!(
            "jobs",
            &(&1 ++ [%{id: next_id, name: "next", body: "fn(s => s)"}])
          )
          |> Map.update!("edges", fn edges ->
            edges ++
              [
                %{
                  source_job_id: job.id,
                  target_job_id: next_id,
                  condition_type: unquote(condition),
                  condition_expression:
                    if(unquote(condition) == "js_expression",
                      do: "!state.errors"
                    )
                }
              ]
          end)

        assert %{"workflow" => %{"edges" => edges}} =
                 conn
                 |> patch_workflow(editor, workflow, body)
                 |> json_response(200)

        assert Enum.any?(edges, &(&1["condition_type"] == unquote(condition)))
      end
    end

    test "a path that makes a cycle is refused", %{
      conn: conn,
      workflow: workflow,
      editor: editor
    } do
      [job] = workflow.jobs
      next_id = Ecto.UUID.generate()

      body =
        graph(workflow)
        |> Map.update!(
          "jobs",
          &(&1 ++ [%{id: next_id, name: "next", body: "fn(s => s)"}])
        )
        |> Map.update!("edges", fn edges ->
          edges ++
            [
              %{
                source_job_id: job.id,
                target_job_id: next_id,
                condition_type: "always"
              },
              %{
                source_job_id: next_id,
                target_job_id: job.id,
                condition_type: "always"
              }
            ]
        end)

      assert %{"code" => "invalid", "errors" => errors} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(422)

      assert Enum.any?(errors, &(&1["code"] == "cycle"))
    end

    test "a path can be switched off and stays so", %{
      conn: conn,
      workflow: workflow,
      editor: editor
    } do
      [job] = workflow.jobs
      next_id = Ecto.UUID.generate()

      body =
        graph(workflow)
        |> Map.update!(
          "jobs",
          &(&1 ++ [%{id: next_id, name: "next", body: "fn(s => s)"}])
        )
        |> Map.update!("edges", fn edges ->
          edges ++
            [
              %{
                source_job_id: job.id,
                target_job_id: next_id,
                condition_type: "on_job_success",
                enabled: false
              }
            ]
        end)

      assert %{"workflow" => %{"edges" => edges}} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(200)

      assert %{"enabled" => false} =
               Enum.find(edges, &(&1["target_job_id"] == next_id))
    end
  end

  describe "WORKFLOW-17 and -18 editor configures a webhook trigger" do
    test "sets the reply mode, response codes and a custom path",
         %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)

      body =
        graph(workflow)
        |> Map.update!("triggers", fn [trigger] ->
          [
            Map.merge(trigger, %{
              webhook_reply: "after_completion",
              webhook_response_config: %{success_code: 201, error_code: 500},
              custom_path: "patients-in"
            })
          ]
        end)

      assert %{"workflow" => %{"triggers" => [trigger]}} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(200)

      assert trigger["webhook_reply"] == "after_completion"
      assert trigger["custom_path"] == "patients-in"

      assert trigger["webhook_response_config"]["success_code"] == 201
      assert trigger["webhook_response_config"]["error_code"] == 500

      assert conn
             |> get("/i/#{project.id}/patients-in")
             |> json_response(200)
             |> Map.has_key?("message")
    end

    test "the reply can go before the run starts", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      workflow = workflow_in(project)

      body =
        graph(workflow)
        |> Map.update!("triggers", fn [t] ->
          [Map.put(t, :webhook_reply, "before_start")]
        end)

      assert %{
               "workflow" => %{
                 "triggers" => [%{"webhook_reply" => "before_start"}]
               }
             } =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(200)
    end
  end

  describe "WORKFLOW-21 to -23 editor configures a cron trigger" do
    test "switching to cron clears the webhook settings and takes a cursor step",
         %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)
      [job] = workflow.jobs

      to_cron =
        graph(workflow)
        |> Map.update!("triggers", fn [t] ->
          [
            Map.merge(t, %{
              type: "cron",
              cron_expression: "0 6 * * *",
              cron_cursor_job_id: job.id
            })
          ]
        end)

      assert %{"workflow" => %{"triggers" => [trigger]}} =
               conn
               |> patch_workflow(editor, workflow, to_cron)
               |> json_response(200)

      assert trigger["type"] == "cron"
      assert trigger["cron_expression"] == "0 6 * * *"
      assert trigger["cron_cursor_job_id"] == job.id
      assert trigger["webhook_reply"] == nil
      assert trigger["custom_path"] == nil

      back_to_webhook =
        graph(workflow)
        |> Map.update!("triggers", fn [t] -> [Map.put(t, :type, "webhook")] end)

      assert %{"workflow" => %{"triggers" => [trigger]}} =
               conn
               |> patch_workflow(editor, workflow, back_to_webhook)
               |> json_response(200)

      assert trigger["cron_expression"] == nil
      assert trigger["cron_cursor_job_id"] == nil
    end

    test "with no cursor step, the next run takes the final state (null)",
         %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)

      body =
        graph(workflow)
        |> Map.update!("triggers", fn [t] ->
          [Map.merge(t, %{type: "cron", cron_expression: "*/5 * * * *"})]
        end)

      assert %{"workflow" => %{"triggers" => [%{"cron_cursor_job_id" => nil}]}} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(200)
    end

    test "a bad cron expression is refused", %{
      conn: conn,
      project: project,
      editor: editor
    } do
      workflow = workflow_in(project)

      body =
        graph(workflow)
        |> Map.update!("triggers", fn [t] ->
          [Map.merge(t, %{type: "cron", cron_expression: "not cron"})]
        end)

      assert %{"code" => "invalid"} =
               conn
               |> patch_workflow(editor, workflow, body)
               |> json_response(422)
    end
  end

  describe "WORKFLOW-28 and -29 editor turns a workflow on and off" do
    test "turning off disables the triggers; turning on enables them",
         %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)

      off =
        graph(workflow)
        |> Map.update!("triggers", fn [t] -> [Map.put(t, :enabled, false)] end)

      assert %{"workflow" => %{"triggers" => [%{"enabled" => false}]}} =
               conn
               |> patch_workflow(editor, workflow, off)
               |> json_response(200)

      assert %{"code" => "trigger_disabled"} =
               conn
               |> put_req_header("content-type", "application/json")
               |> post("/i/#{hd(workflow.triggers).id}", "{}")
               |> json_response(403)

      on =
        graph(workflow)
        |> Map.update!("triggers", fn [t] -> [Map.put(t, :enabled, true)] end)

      assert %{"workflow" => %{"triggers" => [%{"enabled" => true}]}} =
               conn |> patch_workflow(editor, workflow, on) |> json_response(200)
    end
  end

  describe "WORKFLOW-30 and -31 editor sets concurrency and job logs" do
    test "sets both", %{conn: conn, project: project, editor: editor} do
      workflow = workflow_in(project)

      assert %{"workflow" => %{"concurrency" => 2, "enable_job_logs" => false}} =
               conn
               |> patch_workflow(editor, workflow, %{
                 concurrency: 2,
                 enable_job_logs: false
               })
               |> json_response(200)

      assert %Workflow{concurrency: 2, enable_job_logs: false} =
               Repo.get(Workflow, workflow.id)
    end
  end
end
