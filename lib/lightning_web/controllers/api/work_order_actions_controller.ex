defmodule LightningWeb.API.WorkOrderActionsController do
  @moduledoc """
  Acts on many of a project's work orders at once: retrying them and
  cancelling the runs no worker has claimed yet.

  Both take either `filter`, the filters of the work order list, or
  `work_order_ids`, never both. With `filter` the set is what matches when the
  request arrives. Ids outside the project match nothing.

  Only a person may act, since each retry records who started it, so the
  service account is refused before anything is read.
  """
  use LightningWeb, :controller

  alias Lightning.Jobs
  alias Lightning.Scope
  alias Lightning.WorkOrders
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction, {:project_users, :run_workflow}

  @max_ids 100

  @doc """
  Retries every work order in the set, from the start or from `job_id`. Work
  orders whose input has been wiped, or whose workflow has been deleted, are
  skipped and counted as `discarded`.

  ## Examples

      POST /api/projects/:project_id/work_orders/retries
      {"filter": {"state": "failed"}, "job_id": "…"}
  """
  @spec retry(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def retry(conn, _params) do
    with {:ok, project} <- project(conn),
         {:ok, filters, job_id} <-
           bulk_body(conn, [:filter, :work_order_ids, :job_id]),
         {:ok, job} <- job(project, job_id),
         work_orders = WorkOrders.list_for_project(project, filters),
         :ok <- same_workflow(work_orders, job),
         {:ok, enqueued, discarded} <-
           do_retry(work_orders, job, project, conn.assigns.scope.actor) do
      conn
      |> put_status(202)
      |> json(%{enqueued: enqueued, discarded: discarded})
    end
  end

  @doc """
  Cancels every run of the set's work orders that no worker has claimed yet.
  Runs already started are left alone.

  ## Examples

      POST /api/projects/:project_id/work_orders/cancellations
      {"work_order_ids": ["…", "…"]}
  """
  @spec cancel(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def cancel(conn, _params) do
    with {:ok, project} <- project(conn),
         {:ok, filters, nil} <- bulk_body(conn, [:filter, :work_order_ids]),
         {:ok, cancelled} <-
           project
           |> WorkOrders.list_for_project(filters)
           |> WorkOrders.cancel_all(project_id: project.id) do
      conn
      |> put_status(202)
      |> json(%{cancelled: cancelled})
    end
  end

  defp project(conn) do
    if Scope.operator?(conn.assigns.scope) do
      {:error, :forbidden}
    else
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "project_id"),
        {:project_users, :run_workflow}
      )
    end
  end

  defp bulk_body(conn, accepted) do
    with {:ok, entries} <- Request.check(conn, nil, accepted) do
      body = conn.body_params

      {filters, set_entries} = set(body, conn.assigns.scope)
      {job_id, job_entries} = job_id(body)

      case entries ++ set_entries ++ job_entries do
        [] -> {:ok, filters, job_id}
        entries -> Errors.refuse(entries)
      end
    end
  end

  defp set(%{"filter" => _, "work_order_ids" => _}, _scope),
    do:
      {nil,
       [
         Errors.entry(
           ["work_order_ids"],
           {"can't be sent with filter", code: :exclusive}
         )
       ]}

  defp set(%{"filter" => filter}, scope) when is_map(filter) do
    params =
      Map.new(filter, fn
        {key, list} when is_list(list) -> {key, Enum.join(list, ",")}
        pair -> pair
      end)

    case Filters.work_orders(Map.delete(params, "project_id"), scope) do
      {:ok, filters} ->
        {filters, []}

      {:error, changeset} ->
        {nil,
         Enum.map(Enum.reverse(changeset.errors), fn {field, error} ->
           Errors.entry(["filter", field], error)
         end)}
    end
  end

  defp set(%{"filter" => _}, _scope),
    do: {nil, [Errors.entry(["filter"], {"must be an object", code: :type})]}

  defp set(%{"work_order_ids" => ids}, _scope) when is_list(ids) do
    entries =
      ids
      |> Enum.with_index()
      |> Enum.flat_map(fn {id, index} ->
        case Request.id({["work_order_ids", index], id}) do
          {:ok, _} ->
            []

          {:error, _} ->
            [
              Errors.entry(
                ["work_order_ids", index],
                {"is not a UUID", code: :type}
              )
            ]
        end
      end)

    entries =
      if length(ids) > @max_ids,
        do: [
          Errors.entry(
            ["work_order_ids"],
            {"should have at most %{count} item(s)",
             code: :too_long, count: @max_ids}
          )
          | entries
        ],
        else: entries

    {%{id: ids}, entries}
  end

  defp set(%{"work_order_ids" => _}, _scope),
    do:
      {nil, [Errors.entry(["work_order_ids"], {"must be a list", code: :type})]}

  defp set(_body, _scope),
    do:
      {nil,
       [
         Errors.entry(
           ["work_order_ids"],
           {"send filter or work_order_ids", code: :required}
         )
       ]}

  defp job_id(%{"job_id" => job_id}) do
    case Request.id({["job_id"], job_id}) do
      {:ok, id} ->
        {id, []}

      {:error, _} ->
        {nil, [Errors.entry(["job_id"], {"is not a UUID", code: :type})]}
    end
  end

  defp job_id(_body), do: {nil, []}

  defp job(_project, nil), do: {:ok, nil}

  defp job(project, job_id) do
    case Jobs.get_job_for_project(project.id, job_id) do
      {:ok, job} ->
        {:ok, job}

      {:error, :not_found} ->
        Errors.refuse([
          Errors.entry(
            ["job_id"],
            {"is not a job in this project", code: :not_found}
          )
        ])
    end
  end

  defp same_workflow(_work_orders, nil), do: :ok

  defp same_workflow(work_orders, job) do
    if Enum.all?(work_orders, &(&1.workflow_id == job.workflow_id)),
      do: :ok,
      else:
        Errors.refuse([
          Errors.entry(
            ["job_id"],
            {"every work order must be from the job's workflow", code: :mismatch}
          )
        ])
  end

  defp do_retry([], _job, _project, _user), do: {:ok, 0, 0}

  defp do_retry(work_orders, nil, project, user),
    do:
      WorkOrders.retry_many(work_orders,
        created_by: user,
        project_id: project.id
      )

  defp do_retry(work_orders, job, project, user) do
    with {:ok, enqueued, _discarded} <-
           WorkOrders.retry_many(work_orders, job.id,
             created_by: user,
             project_id: project.id
           ) do
      {:ok, enqueued, length(work_orders) - enqueued}
    end
  end
end
