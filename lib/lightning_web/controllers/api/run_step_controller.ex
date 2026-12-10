defmodule LightningWeb.API.RunStepController do
  @moduledoc """
  Lists a run's steps, in the order they ran, with the ids of their input and
  output dataclips.

      GET /api/runs/:id/steps
      GET /api/runs/:id/steps?job_id=:job_id
  """
  use LightningWeb, :controller

  alias Lightning.Runs
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction, {:runs, :read_run_data}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, run} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:runs, :read_run_data},
             &Runs.get_project_id/1,
             &Runs.get_for_project/2
           ),
         {:ok, job_id} <- job_id(params) do
      conn
      |> put_view(json: LightningWeb.API.StepJSON)
      |> render(:index, steps: Runs.list_steps(run, job_id), conn: conn)
    end
  end

  defp job_id(%{"job_id" => job_id}) do
    case Ecto.UUID.cast(job_id) do
      {:ok, job_id} ->
        {:ok, job_id}

      :error ->
        entry =
          Errors.entry({:parameter, "job_id"}, {"is not a UUID", code: :type})

        {:error, Problem.new(:invalid_parameter, errors: [entry])}
    end
  end

  defp job_id(_params), do: {:ok, nil}
end
