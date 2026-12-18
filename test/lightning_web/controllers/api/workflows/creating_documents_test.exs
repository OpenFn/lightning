defmodule LightningWeb.API.Workflows.CreatingDocumentsTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers
  import LightningWeb.ApiWorkflowsHelpers
  import Lightning.Factories

  alias Lightning.Auditing.Audit
  alias Lightning.Extensions.Message
  alias Lightning.Workflows.Edge
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Trigger
  alias Lightning.Workflows.Workflow

  @moduletag api_version: "2026-12-01"

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn}
  end

  # Every answer is held to the spec, success and refusal alike.
  defp create(conn, project, body) do
    conn =
      post(conn, ~p"/api/projects/#{project}/workflows", Jason.encode!(body))

    assert_spec_response(conn, conn.status)
    conn
  end

  defp entry(pointer, code, detail),
    do: %{"pointer" => pointer, "code" => code, "detail" => detail}

  defp attributes(body), do: body["data"]["attributes"]

  defp at(document, path),
    do: ["data", "attributes" | path] |> then(&get_in(document, &1))

  defp put_at(document, path, value),
    do: put_in(document, ["data", "attributes" | path], value)

  defp first(key), do: [key, Access.at(0)]

  # Rows under any of the document's ids: none means nothing was created.
  defp stored_rows(body) do
    %{"triggers" => [t], "jobs" => [j], "edges" => [e]} = attributes(body)

    for {schema, id} <- [
          {Workflow, body["data"]["id"]},
          {Trigger, t["id"]},
          {Job, j["id"]},
          {Edge, e["id"]}
        ],
        row = Repo.get(schema, id),
        do: row
  end

  describe "creating" do
    test "stores the workflow, its trigger, job and edge under the ids sent, a draft with its trigger off, and answers it as the list gives it",
         %{conn: conn, project: project} do
      body =
        workflow_document(%{
          "concurrency" => 2,
          "enable_job_logs" => false
        })

      %{"triggers" => [t], "jobs" => [j], "edges" => [e]} = attributes(body)
      id = body["data"]["id"]
      positions = %{j["id"] => %{"x" => 10, "y" => 20}}
      body = put_in(body, ["data", "attributes", "positions"], positions)

      created = create(conn, project, body)
      answer = json_response(created, 201)

      assert get_resp_header(created, "location") == [
               "/api/projects/#{project.id}/workflows/#{id}"
             ]

      assert %Workflow{
               name: "new workflow",
               project_id: project_id,
               concurrency: 2,
               enable_job_logs: false,
               positions: ^positions,
               state: :draft,
               lock_version: 1,
               deleted_at: nil
             } = workflow = Repo.get!(Workflow, id)

      assert project_id == project.id

      assert %Trigger{type: :webhook, enabled: false, workflow_id: ^id} =
               Repo.get!(Trigger, t["id"])

      assert %Job{
               name: "Job 1",
               adaptor: "@openfn/language-common@latest",
               body: "fn(state => state);",
               workflow_id: ^id
             } = Repo.get!(Job, j["id"])

      assert %Edge{
               source_trigger_id: source,
               target_job_id: target,
               condition_type: :always,
               enabled: true,
               workflow_id: ^id
             } = Repo.get!(Edge, e["id"])

      assert {source, target} == {t["id"], j["id"]}

      listed =
        conn
        |> get(
          ~p"/api/projects/#{project}/workflows?include=triggers,jobs,edges"
        )
        |> json_response(200)

      assert answer == %{
               "data" => Enum.find(listed["data"], &(&1["id"] == id)),
               "included" => listed["included"]
             }

      refute "enabled" in Repo.all(
               from a in Audit, where: a.item_id == ^workflow.id, select: a.event
             )
    end

    test "gives the workflow an id when the document leaves it out",
         %{conn: conn, project: project} do
      body = update_in(workflow_document(), ["data"], &Map.delete(&1, "id"))

      assert %{"data" => %{"id" => id}} =
               conn |> create(project, body) |> json_response(201)

      assert Repo.get!(Workflow, id).project_id == project.id
    end

    test "a workflow id already in use, by a workflow in any project or a deleted one, is 409 id_taken, and nothing is created",
         %{conn: conn, project: project} do
      for taken <- [
            insert(:workflow, project: project),
            insert(:workflow),
            insert(:workflow, project: project, deleted_at: DateTime.utc_now())
          ] do
        body = put_in(workflow_document(), ["data", "id"], taken.id)

        conn
        |> create(project, body)
        |> assert_problem(409, :id_taken, [])

        assert [%Workflow{}] = stored_rows(body)

        assert Map.take(Repo.reload!(taken), [:name, :lock_version, :deleted_at]) ==
                 Map.take(taken, [:name, :lock_version, :deleted_at])
      end
    end

    test "a trigger, job or edge id already in use is a taken entry at the id, and nothing is created",
         %{conn: conn, project: project} do
      other = insert(:simple_workflow)
      [trigger] = other.triggers
      [job] = other.jobs
      [edge] = other.edges

      for {key, id} <- [
            {"triggers", trigger.id},
            {"jobs", job.id},
            {"edges", edge.id}
          ] do
        body = workflow_document()

        body =
          update_in(body, ["data", "attributes", key], fn [item] ->
            [Map.put(item, "id", id)]
          end)

        # An edge names its trigger and job by their ids.
        body =
          case key do
            "triggers" ->
              put_in(
                body,
                [
                  "data",
                  "attributes",
                  "edges",
                  Access.at(0),
                  "source_trigger_id"
                ],
                id
              )

            "jobs" ->
              put_in(
                body,
                ["data", "attributes", "edges", Access.at(0), "target_job_id"],
                id
              )

            "edges" ->
              body
          end

        conn
        |> create(project, body)
        |> assert_problem(422, :invalid, [
          entry(
            "#/data/attributes/#{key}/0/id",
            "taken",
            "has already been taken"
          )
        ])

        refute Repo.get(Workflow, body["data"]["id"])
      end
    end

    test "an id that isn't a UUID is an entry where it was sent",
         %{conn: conn, project: project} do
      body =
        workflow_document()
        |> put_in(["data", "id"], "wf-1")
        |> put_in(["data", "attributes", "jobs", Access.at(0), "id"], "job-1")

      conn
      |> create(project, body)
      |> assert_problem(422, :invalid, [
        entry("#/data/id", "type", "is not a UUID"),
        entry("#/data/attributes/jobs/0/id", "format", "is not a valid UUID")
      ])
    end

    test "a workflow missing its trigger, its job or its edge is refused at that place, and nothing is created",
         %{conn: conn, project: project} do
      missing_trigger_edge =
        entry(
          "#/data/attributes/edges",
          "missing_trigger_edge",
          "needs an enabled edge from a trigger"
        )

      for {key, entries} <- [
            {"triggers", [missing_trigger_edge]},
            {"jobs",
             [
               entry(
                 "#/data/attributes/edges/0/target_job_id",
                 "not_found",
                 "job doesn't exist, or is not in the same workflow"
               )
             ]},
            {"edges", [missing_trigger_edge]}
          ] do
        body = workflow_document()

        conn
        |> create(project, put_in(body, ["data", "attributes", key], []))
        |> assert_problem(422, :invalid, entries)

        assert stored_rows(body) == []
      end
    end

    test "an edge with no job to lead to is refused, though the edge changeset allows it",
         %{conn: conn, project: project} do
      body =
        workflow_document(%{"jobs" => []})
        |> update_in(
          ["data", "attributes", "edges", Access.at(0)],
          &Map.delete(&1, "target_job_id")
        )

      conn
      |> create(project, body)
      |> assert_problem(422, :invalid, [
        entry(
          "#/data/attributes/edges/0/target_job_id",
          "required",
          "can't be blank"
        )
      ])

      refute Repo.get(Workflow, body["data"]["id"])
    end

    test "refuses keys it doesn't read, state included, with the fields' own errors in one answer",
         %{conn: conn, project: project} do
      body =
        workflow_document(%{"state" => "live", "project_id" => project.id})
        |> update_in(["data", "attributes"], &Map.delete(&1, "name"))
        |> update_in(
          ["data", "attributes", "jobs", Access.at(0)],
          &(&1 |> Map.delete("body") |> Map.put("bogus", 1))
        )
        |> put_in(["data", "relationships"], %{})

      conn
      |> create(project, body)
      |> assert_problem(422, :invalid, [
        entry("#/data/relationships", "unknown_key", "is not accepted"),
        entry("#/data/attributes/project_id", "unknown_key", "is not accepted"),
        entry("#/data/attributes/state", "unknown_key", "is not accepted"),
        entry(
          "#/data/attributes/jobs/0/bogus",
          "unknown_key",
          "is not accepted"
        ),
        entry("#/data/attributes/name", "required", "can't be blank"),
        entry("#/data/attributes/jobs/0/body", "required", "can't be blank")
      ])

      assert stored_rows(body) == []
    end

    test "a list that isn't a list of objects is a type entry, answered alone",
         %{conn: conn, project: project} do
      for {jobs, pointer} <- [
            {"x", "#/data/attributes/jobs"},
            {["x"], "#/data/attributes/jobs/0"}
          ] do
        conn
        |> create(project, workflow_document(%{"jobs" => jobs}))
        |> assert_problem(422, :invalid, [entry(pointer, "type", "is invalid")])
      end
    end

    test "reads only a resource document: a flat body, or one that isn't an object, is refused",
         %{conn: conn, project: project} do
      conn
      |> create(project, graph_body(project.id, [{"t", "a"}]))
      |> assert_problem(422, :invalid, [
        entry("#/data", "required", "can't be blank")
      ])

      conn
      |> create(project, [workflow_document()])
      |> assert_problem(400, :malformed, [])
    end

    test "never asks the plan's limit, since a new workflow's triggers start off",
         %{conn: conn, project: project} do
      test = self()

      Mox.stub(
        Lightning.Extensions.MockUsageLimiter,
        :limit_action,
        fn action, _context ->
          send(test, {:limit_asked, action.type})
          {:error, :too_many_workflows, %Message{text: "upgrade"}}
        end
      )

      conn |> create(project, workflow_document()) |> json_response(201)

      refute_received {:limit_asked, _type}
    end
  end

  describe "creating: the document's shape" do
    test "a trigger's webhook_response_config that isn't an object of integers is a type entry where it was sent",
         %{conn: conn, project: project} do
      config = first("triggers") ++ ["webhook_response_config"]
      pointer = "#/data/attributes/triggers/0/webhook_response_config"

      for {value, expected} <- [
            {%{"success_code" => "abc"},
             entry(pointer <> "/success_code", "type", "is invalid")},
            {%{"error_code" => 500.5},
             entry(pointer <> "/error_code", "type", "is invalid")},
            {[1], entry(pointer, "type", "is invalid")},
            {"x", entry(pointer, "type", "is invalid")}
          ] do
        body = put_at(workflow_document(), config, value)

        conn
        |> create(project, body)
        |> assert_problem(422, :invalid, [expected])

        refute Repo.get(Workflow, body["data"]["id"])
      end
    end

    test "refuses a key it doesn't read at any depth, a trigger's webhook_response_config included",
         %{conn: conn, project: project} do
      body =
        workflow_document()
        |> put_at(first("triggers") ++ ["webhook_reply"], "after_completion")
        |> put_at(first("triggers") ++ ["webhook_response_config"], %{
          "success_code" => 200,
          "bogus" => 1
        })
        |> put_at(first("edges") ++ ["weight"], 2)

      conn
      |> create(project, body)
      |> assert_problem(422, :invalid, [
        entry(
          "#/data/attributes/triggers/0/webhook_response_config/bogus",
          "unknown_key",
          "is not accepted"
        ),
        entry(
          "#/data/attributes/edges/0/weight",
          "unknown_key",
          "is not accepted"
        )
      ])

      refute Repo.get(Workflow, body["data"]["id"])
    end

    test "a value of another type is a type entry; a boolean or an integer written as a string reads as one, as the spec casts it",
         %{conn: conn, project: project} do
      body = put_at(workflow_document(), ["name"], 5)

      conn
      |> create(project, body)
      |> assert_problem(422, :invalid, [
        entry("#/data/attributes/name", "type", "is invalid")
      ])

      refute Repo.get(Workflow, body["data"]["id"])

      body =
        workflow_document(%{"enable_job_logs" => "false", "concurrency" => "5"})
        |> put_at(first("edges") ++ ["enabled"], "true")

      conn |> create(project, body) |> json_response(201)

      assert %Workflow{
               enable_job_logs: false,
               concurrency: 5,
               triggers: [%{enabled: false}],
               edges: [%{enabled: true}]
             } =
               Workflow
               |> Repo.get!(body["data"]["id"])
               |> Repo.preload([:triggers, :edges])
    end

    test "an id in upper case is refused where it was sent, since Lightning would store it lowered",
         %{conn: conn, project: project} do
      body = workflow_document()
      job = first("jobs") ++ ["id"]

      for {document, pointer} <- [
            {update_in(body, ["data", "id"], &String.upcase/1), "#/data/id"},
            {put_at(body, job, String.upcase(at(body, job))),
             "#/data/attributes/jobs/0/id"}
          ] do
        conn
        |> create(project, document)
        |> assert_problem(422, :invalid, [
          entry(pointer, "format", "must be written in lower case")
        ])

        refute Repo.get(Workflow, String.downcase(document["data"]["id"]))
      end
    end

    test "one id names one record: a second use of an id across the workflow, its triggers, jobs and edges is a duplicate entry",
         %{conn: conn, project: project} do
      body = workflow_document()
      trigger_id = at(body, first("triggers") ++ ["id"])
      job_id = at(body, first("jobs") ++ ["id"])
      edge_target = first("edges") ++ ["target_job_id"]

      for {document, pointer, earlier} <- [
            # A job under the trigger's id, which the edge leads to.
            {body
             |> put_at(first("jobs") ++ ["id"], trigger_id)
             |> put_at(edge_target, trigger_id), "jobs/0/id",
             "#/data/attributes/triggers/0"},
            {put_at(body, first("edges") ++ ["id"], job_id), "edges/0/id",
             "#/data/attributes/jobs/0"},
            {body
             |> put_at(first("jobs") ++ ["id"], body["data"]["id"])
             |> put_at(edge_target, body["data"]["id"]), "jobs/0/id",
             "#/data/id"},
            {update_in(body, ["data", "attributes", "jobs"], fn [job] ->
               [job, %{job | "name" => "Job 2"}]
             end), "jobs/1/id", "#/data/attributes/jobs/0"}
          ] do
        conn
        |> create(project, document)
        |> assert_problem(422, :invalid, [
          entry(
            "#/data/attributes/" <> pointer,
            "duplicate",
            "names the same id as " <> earlier
          )
        ])

        refute Repo.get(Workflow, body["data"]["id"])
      end
    end

    test "takes no trigger enabled: a save never turns a workflow on",
         %{conn: conn, project: project} do
      for value <- [true, false] do
        body =
          put_at(workflow_document(), first("triggers") ++ ["enabled"], value)

        conn
        |> create(project, body)
        |> assert_problem(422, :invalid, [
          entry(
            "#/data/attributes/triggers/0/enabled",
            "unknown_key",
            "is not accepted"
          )
        ])

        refute Repo.get(Workflow, body["data"]["id"])
      end
    end

    test "a key sent as null reads as left out, so its default applies",
         %{conn: conn, project: project} do
      body =
        workflow_document(%{"enable_job_logs" => nil, "concurrency" => nil})
        |> put_at(first("jobs") ++ ["adaptor"], nil)
        |> put_at(first("edges") ++ ["enabled"], nil)

      conn |> create(project, body) |> json_response(201)

      assert %Workflow{
               enable_job_logs: true,
               concurrency: nil,
               triggers: [%{enabled: false}],
               jobs: [%{adaptor: "@openfn/language-common@latest"}],
               edges: [%{enabled: true}]
             } =
               Workflow
               |> Repo.get!(body["data"]["id"])
               |> Repo.preload([:triggers, :jobs, :edges])
    end
  end

  describe "who may reach it" do
    setup :write_callers

    test "a refused caller gets 403 before the body is read, and nothing is inserted",
         context do
      %{project: project, mfa_project: mfa_project} = context
      unknown = Ecto.UUID.generate()

      rows =
        for(
          pid <- [project.id, unknown, "not-a-uuid"],
          do: {context.stranger, pid}
        ) ++
          [
            {context.viewer, project.id},
            {context.short_of_mfa, mfa_project.id},
            {context.superuser, project.id}
          ]

      for {caller, pid} <- rows,
          body <- [workflow_document(%{"name" => "created"}), [], %{}] do
        caller
        |> post(~p"/api/projects/#{pid}/workflows", Jason.encode!(body))
        |> assert_problem(403, :forbidden, [])
      end

      refute Repo.get_by(Workflow, name: "created")
    end

    test "admins, editors, owners, support staff with no membership and the service account may",
         %{project: project, permitted: permitted} do
      for {who, caller} <- permitted do
        %{"data" => %{"id" => id}} =
          body = workflow_document(%{"name" => "#{who}"})

        assert caller
               |> post(
                 ~p"/api/projects/#{project}/workflows",
                 Jason.encode!(body)
               )
               |> json_response(201),
               "#{who} couldn't create"

        assert Repo.get(Workflow, id).name == "#{who}"
      end
    end
  end

  describe "stale writes" do
    test "a workflow id another request takes mid-create is 409 id_taken, and leaves that request's workflow as it is",
         %{conn: conn, project: project} do
      body = workflow_document()
      id = body["data"]["id"]

      Lightning.RaceHelpers.after_first_query("workflows", id, fn dumped ->
        Repo.query!(
          "INSERT INTO workflows (id, name, project_id, inserted_at, updated_at) VALUES ($1, 'first', $2, now(), now())",
          [dumped, Ecto.UUID.dump!(project.id)]
        )
      end)

      conn
      |> create(project, body)
      |> assert_problem(409, :id_taken, [])

      assert %Workflow{name: "first"} = Repo.get!(Workflow, id)
      assert [%Workflow{}] = stored_rows(body)
    end
  end
end
