defmodule LightningWeb.API.Workflows.CreatingDocumentShapeTest do
  @moduledoc """
  What the create document may contain, as its request schema reads it: keys
  at every depth, JSON types, lower-case ids, and one id per record. Each
  refusal is a 422 at the place the request sent it, and creates nothing.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SpecHelpers
  import LightningWeb.ApiWorkflowsHelpers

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

  defp at(document, path),
    do: ["data", "attributes" | path] |> then(&get_in(document, &1))

  defp put_at(document, path, value),
    do: put_in(document, ["data", "attributes" | path], value)

  defp first(key), do: [key, Access.at(0)]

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
end
