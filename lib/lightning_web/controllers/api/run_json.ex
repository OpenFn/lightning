defmodule LightningWeb.API.RunJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(state started_at finished_at priority error_type)a

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      included: [],
      meta: %{
        total_entries: page.total_entries,
        total_pages: page.total_pages,
        page_number: page.page_number,
        page_size: page.page_size
      },
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{run: run, conn: conn}) do
    %{
      data: resource(conn, run),
      included: [],
      links: %{
        self: self_url(conn)
      }
    }
  end

  def render("created.json", %{run: run, conn: conn}) do
    %{
      data: resource(conn, run),
      included: [],
      links: %{self: Routes.api_run_url(conn, :show, run)}
    }
  end

  def render("steps.json", %{steps: steps, conn: conn}) do
    %{
      data: Enum.map(steps, &step/1),
      included: [],
      links: %{self: self_url(conn)}
    }
  end

  @step_fields ~w(job_id exit_reason error_type started_at finished_at input_dataclip_id output_dataclip_id)a

  defp step(step) do
    %{
      type: "steps",
      id: step.id,
      attributes: Map.take(step, @step_fields),
      relationships: %{},
      links: %{}
    }
  end

  defp resource(conn, run) do
    %{
      type: "runs",
      relationships: %{},
      links: %{self: Routes.api_run_url(conn, :show, run)},
      id: run.id,
      attributes: Map.take(run, @fields)
    }
  end
end
