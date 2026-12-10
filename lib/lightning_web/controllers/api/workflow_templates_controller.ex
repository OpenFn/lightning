defmodule LightningWeb.API.WorkflowTemplatesController do
  @moduledoc """
  Workflow templates: workflows published for anyone on the instance to start
  from (`template_id` on `POST /api/projects/:project_id/workflows`).

  Listing takes any token that may use the workflows API. Publishing is for
  support users who can open the workflow's project
  (`:publish_template`); anyone else is refused, project owners included.
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias Lightning.WorkflowTemplates
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback LightningWeb.API.FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  def index(conn, params) do
    with {:ok, filters} <- filters(params) do
      page = WorkflowTemplates.paginate_templates(filters, Filters.page(params))

      json(conn, %{
        data: Enum.map(page.entries, &template/1),
        links:
          Helpers.pagination_links(
            conn,
            page,
            Map.new(filters, fn {k, v} -> {k, v} end)
          )
      })
    end
  end

  defp filters(params) do
    {%{}, %{q: :string, tags: :string}}
    |> Changeset.cast(params, [:q, :tags])
    |> Changeset.apply_action(:validate)
    |> Errors.refuse_parameters()
    |> case do
      {:ok, filters} ->
        tags =
          case filters[:tags] do
            nil ->
              nil

            tags ->
              tags |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
          end

        {:ok,
         filters
         |> Map.put(:tags, tags)
         |> Enum.reject(fn {_k, v} -> v in [nil, []] end)}

      error ->
        error
    end
  end

  def publish(conn, _params) do
    body = conn.body_params

    with {:ok, workflow} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "workflow_id"),
             {:project_users, :publish_template},
             &Workflows.get_project_id/1,
             &Workflows.get_workflow_for_project(&1, &2,
               include: [:edges, :jobs, :triggers]
             )
           ),
         :ok <- Request.check_object(body),
         :ok <-
           body
           |> Request.unknown_keys([], [:name, :description, :tags])
           |> Errors.refuse(),
         {:ok, status, template} <-
           WorkflowTemplates.publish(workflow, body) do
      conn
      |> put_status(if status == :created, do: :created, else: :ok)
      |> json(%{data: template(template)})
    end
  end

  defp template(template) do
    %{
      id: template.id,
      name: template.name,
      description: template.description,
      tags: template.tags,
      workflow_id: template.workflow_id,
      code: template.code,
      inserted_at: template.inserted_at,
      updated_at: template.updated_at
    }
  end
end
