defmodule LightningWeb.API.ManualRunController do
  @moduledoc """
  Starts a work order by hand, the way the editor's Run button does.

      POST /api/projects/:project_id/workflows/:workflow_id/work_orders

  The body names where the run starts, `job_id` or `trigger_id` (the job the
  trigger leads to), and its input: `dataclip_id` to reuse an input of the
  project, or `body`, a new input object. With neither, the input is `{}`.
  Steps before the starting job don't run.

  The run uses the workflow as last saved. The API has no unsaved changes: a
  client saves the workflow with its own route first.
  """
  use LightningWeb, :controller

  alias Lightning.Invocation
  alias Lightning.Workflows
  alias Lightning.WorkOrders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction, {:runs, :run_workflow}

  @accepted [:job_id, :trigger_id, :dataclip_id, :body]

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:runs, :run_workflow},
             Request.param(conn, "workflow_id"),
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:project, :jobs, :triggers, :edges]
             )
           ),
         {:ok, unknown} <- Request.check(conn, nil, @accepted),
         {:ok, job, input} <- read_body(conn.body_params, workflow, unknown),
         {:ok, work_order} <-
           WorkOrders.run_manually(
             workflow.project,
             workflow,
             job,
             input,
             conn.assigns.current_resource
           ) do
      [run | _] = work_order.runs

      conn
      |> put_status(:created)
      |> put_resp_header("x-meta-work-order-id", work_order.id)
      |> put_resp_header("x-meta-run-id", run.id)
      |> put_view(json: LightningWeb.API.ManualRunJSON)
      |> render(:show, work_order: work_order, conn: conn)
    end
  end

  defp read_body(body, workflow, unknown) do
    {job, start_entries} = start(body, workflow)
    {input, input_entries} = input(body, workflow.project_id)

    case unknown ++ start_entries ++ input_entries do
      [] -> {:ok, job, input}
      entries -> Errors.refuse(entries)
    end
  end

  defp start(%{"job_id" => _, "trigger_id" => _}, _workflow),
    do:
      {nil,
       [
         entry(:trigger_id, "can't be sent with job_id", :exclusive)
       ]}

  defp start(%{"job_id" => job_id}, workflow) do
    case Enum.find(workflow.jobs, &(&1.id == job_id)) do
      nil -> {nil, [entry(:job_id, "is not a job of this workflow", :not_found)]}
      job -> {job, []}
    end
  end

  defp start(%{"trigger_id" => trigger_id}, workflow) do
    with %{} <- Enum.find(workflow.triggers, &(&1.id == trigger_id)),
         %{target_job_id: job_id} <-
           Enum.find(workflow.edges, &(&1.source_trigger_id == trigger_id)),
         %{} = job <- Enum.find(workflow.jobs, &(&1.id == job_id)) do
      {job, []}
    else
      _ ->
        {nil,
         [
           entry(
             :trigger_id,
             "is not a trigger of this workflow that leads to a job",
             :not_found
           )
         ]}
    end
  end

  defp start(_body, _workflow),
    do: {nil, [entry(:job_id, "send job_id or trigger_id", :required)]}

  defp input(%{"dataclip_id" => _, "body" => _}, _project_id),
    do: {nil, [entry(:body, "can't be sent with dataclip_id", :exclusive)]}

  defp input(%{"dataclip_id" => id}, project_id) when is_binary(id) do
    case Invocation.get_dataclip_for_project(project_id, id) do
      {:ok, %{wiped_at: nil} = dataclip} ->
        {%{"dataclip_id" => dataclip.id}, []}

      {:ok, _wiped} ->
        {nil, [entry(:dataclip_id, "has had its body erased", :dataclip_wiped)]}

      {:error, :not_found} ->
        {nil,
         [entry(:dataclip_id, "is not a dataclip of this project", :not_found)]}
    end
  end

  defp input(%{"dataclip_id" => _}, _project_id),
    do: {nil, [entry(:dataclip_id, "is not a UUID", :type)]}

  defp input(%{"body" => body}, _project_id) when is_map(body),
    do: {%{"body" => Jason.encode!(body)}, []}

  defp input(%{"body" => _}, _project_id),
    do: {nil, [entry(:body, "is not an object", :type)]}

  defp input(_body, _project_id), do: {%{"body" => "{}"}, []}

  defp entry(key, detail, code), do: Errors.entry([key], {detail, code: code})
end
