defmodule LightningWeb.API.RunRetryController do
  @moduledoc """
  Retries a run from one of its steps.

      POST /api/runs/:id/retries

  The new run joins the same work order and starts from the step's job with
  the step's original input. Steps that don't depend on it are carried over
  rather than run again. A step whose input has been erased can't be retried,
  and in a project that keeps no inputs or outputs none can.
  """
  use LightningWeb, :controller

  alias Lightning.Runs
  alias Lightning.WorkOrders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction, {:runs, :run_workflow}

  @wiped {"has had its input erased", code: :dataclip_wiped}

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    with {:ok, run} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:runs, :run_workflow},
             &Runs.get_project_id/1,
             &Runs.get_for_project(&1, &2,
               include: [work_order: [workflow: :project]]
             )
           ),
         {:ok, unknown} <- Request.check(conn, nil, [:step_id]),
         {:ok, step_id} <- read_body(conn.body_params, run, unknown),
         :ok <- WorkOrders.limit_run_creation(run.work_order.workflow.project_id),
         {:ok, new_run} <- retry(run, step_id, conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> put_view(json: LightningWeb.API.RunActionJSON)
      |> render(:show, run: new_run, conn: conn)
    end
  end

  defp read_body(body, run, unknown) do
    case unknown ++ step_entries(body, run) do
      [] -> {:ok, body["step_id"]}
      entries -> Errors.refuse(entries)
    end
  end

  defp step_entries(%{"step_id" => step_id}, run) when is_binary(step_id) do
    cond do
      not Runs.step_in_run?(run.id, step_id) ->
        [
          Errors.entry(
            [:step_id],
            {"is not a step of this run", code: :not_found}
          )
        ]

      run.work_order.workflow.project.retention_policy == :erase_all ->
        [Errors.entry([:step_id], @wiped)]

      true ->
        []
    end
  end

  defp step_entries(%{"step_id" => _}, _run),
    do: [Errors.entry([:step_id], {"is not a UUID", code: :type})]

  defp step_entries(_body, _run),
    do: [Errors.entry([:step_id], {"can't be blank", code: :required})]

  defp retry(run, step_id, actor) do
    case WorkOrders.retry(run.id, step_id, created_by: actor) do
      {:ok, new_run} ->
        {:ok, new_run}

      {:error, :workflow_deleted} ->
        {:error, :scheduled_for_deletion}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{input_dataclip_id: :step_id})}
    end
  end
end
