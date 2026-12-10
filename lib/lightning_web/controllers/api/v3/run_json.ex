defmodule LightningWeb.API.V3.RunJSON do
  @moduledoc """
  The v3 runs view: a run linked at its `/api/v3` URL, carrying what v2's run
  carries plus when it was queued and the ids it points at (its work order,
  where it started, who started it and the snapshot it ran on), and a run's
  steps.
  """
  use LightningWeb, :verified_routes

  @fields ~w(state started_at finished_at priority error_type inserted_at
             work_order_id starting_job_id starting_trigger_id created_by_id
             snapshot_id)a

  @step_fields ~w(job_id exit_reason error_type started_at finished_at
                  input_dataclip_id output_dataclip_id)a

  def render("show.json", %{run: run, conn: conn}) do
    %{
      data: run(conn, run),
      included: [],
      links: %{self: url(conn, ~p"/api/v3/runs/#{run.id}")}
    }
  end

  def render("steps.json", %{steps: steps, conn: conn}) do
    %{
      data: Enum.map(steps, &step/1),
      included: [],
      links: %{self: LightningWeb.API.Helpers.self_url(conn)}
    }
  end

  @doc """
  A `runs` resource object, the one shape v3 gives a run.
  """
  def run(conn, run) do
    %{
      type: "runs",
      id: run.id,
      attributes: Map.take(run, @fields),
      relationships: %{},
      links: %{self: url(conn, ~p"/api/v3/runs/#{run.id}")}
    }
  end

  defp step(step) do
    %{
      type: "steps",
      id: step.id,
      attributes: Map.take(step, @step_fields),
      relationships: %{},
      links: %{}
    }
  end
end
