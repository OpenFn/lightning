defmodule LightningWeb.ApiWorkflowsHelpers do
  @moduledoc false
  import ExUnit.Assertions

  alias Lightning.Workflows

  def encode_decode(item) do
    item
    |> Jason.encode!()
    |> Jason.decode!()
    |> drop_workflow_state()
  end

  defp drop_workflow_state(%{"state" => _} = workflow),
    do: Map.delete(workflow, "state")

  defp drop_workflow_state(other), do: other

  # Sorted, because the database returns a workflow's jobs, edges and triggers
  # in no particular order.
  def remove_timestamps(list) when is_list(list) do
    list
    |> Enum.map(&Map.drop(&1, ["inserted_at", "updated_at"]))
    |> Enum.sort_by(& &1["id"])
  end

  def remove_timestamps(workflow) do
    Map.merge(workflow, %{
      "inserted_at" => nil,
      "updated_at" => nil,
      "edges" => remove_timestamps(workflow["edges"]),
      "jobs" => remove_timestamps(workflow["jobs"]),
      "triggers" => remove_timestamps(workflow["triggers"])
    })
  end

  @doc """
  A flat workflow, decoded, with its jobs, edges and triggers sorted by id, so
  two reads of one workflow compare equal whatever order the database gave.
  """
  def sort_children(workflow) do
    Enum.reduce(["edges", "jobs", "triggers"], workflow, fn key, workflow ->
      Map.update!(workflow, key, &Enum.sort_by(&1, fn child -> child["id"] end))
    end)
  end

  def get_saved_workflow(%{id: workflow_id}),
    do: get_saved_workflow(workflow_id)

  def get_saved_workflow(workflow_id),
    do: Workflows.get_workflow(workflow_id, include: [:edges, :jobs, :triggers])

  def assert_response(response_workflow) do
    response_workflow = encode_decode(response_workflow)

    saved_workflow =
      response_workflow["id"] |> get_saved_workflow() |> encode_decode()

    assert MapSet.new(response_workflow["jobs"]) ==
             MapSet.new(saved_workflow["jobs"])

    assert MapSet.new(response_workflow["edges"]) ==
             MapSet.new(saved_workflow["edges"])

    assert MapSet.new(response_workflow["triggers"]) ==
             MapSet.new(saved_workflow["triggers"])
  end

  def pluck_to_mapset(map, keys) do
    map
    |> Enum.into(MapSet.new(), fn e ->
      Map.take(e, keys)
    end)
  end

  def graph_body(project_id, edges, opts \\ []) do
    %{
      "name" => Keyword.get(opts, :name, "ordered"),
      "project_id" => project_id,
      "triggers" => [
        %{"id" => "t", "type" => "webhook", "enabled" => true}
      ],
      "jobs" =>
        for(
          id <- ["a", "b", "c"],
          do: %{"id" => id, "name" => "job #{id}", "body" => "fn(s => s)"}
        ),
      "edges" =>
        Enum.map(edges, fn
          {"t", to} ->
            %{
              "source_trigger_id" => "t",
              "target_job_id" => to,
              "condition_type" => "always"
            }

          {from, to} ->
            %{
              "source_job_id" => from,
              "target_job_id" => to,
              "condition_type" => "on_job_success"
            }
        end)
    }
  end

  @doc """
  A whole create document for `2026-12-01`: a webhook trigger, a job and the
  edge between them, each with a fresh id of the client's choosing.
  `attributes` are merged over the workflow's.
  """
  def workflow_document(attributes \\ %{}) do
    [trigger_id, job_id, edge_id] = for _n <- 1..3, do: Ecto.UUID.generate()

    %{
      "data" => %{
        "type" => "workflows",
        "id" => Ecto.UUID.generate(),
        "attributes" =>
          Map.merge(
            %{
              "name" => "new workflow",
              "concurrency" => nil,
              "enable_job_logs" => true,
              "positions" => %{},
              "triggers" => [
                %{"id" => trigger_id, "type" => "webhook", "enabled" => true}
              ],
              "jobs" => [
                %{
                  "id" => job_id,
                  "name" => "Job 1",
                  "adaptor" => "@openfn/language-common@latest",
                  "body" => "fn(state => state);"
                }
              ],
              "edges" => [
                %{
                  "id" => edge_id,
                  "source_trigger_id" => trigger_id,
                  "target_job_id" => job_id,
                  "condition_type" => "always"
                }
              ]
            },
            attributes
          )
      }
    }
  end

  @doc """
  Turns a workflow on (`true`) or off (`false`) with
  `PUT /api/projects/:project_id/workflows/:id/enabled`. Any other `enabled`,
  or `:none` for a document without it, is sent as it is.
  """
  def put_enabled(conn, project_id, workflow_id, enabled) do
    attributes = if enabled == :none, do: %{}, else: %{"enabled" => enabled}

    conn
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Phoenix.ConnTest.dispatch(
      LightningWeb.Endpoint,
      :put,
      "/api/projects/#{project_id}/workflows/#{workflow_id}/enabled",
      Jason.encode!(%{
        "data" => %{"type" => "workflows", "attributes" => attributes}
      })
    )
  end
end
