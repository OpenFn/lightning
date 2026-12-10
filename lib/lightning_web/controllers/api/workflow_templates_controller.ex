defmodule LightningWeb.API.WorkflowTemplatesController do
  @moduledoc """
  Workflow templates: workflows published for anyone on the instance to start
  from.

  Listing needs only a token with `projects:write`. Publishing
  (`PUT /api/workflows/:id/template`) is for support users who can open the
  workflow's project, through `{:project_users, :publish_template}`; anyone
  else is refused, project owners included.

  ## Examples

      GET /api/workflow_templates?q=fhir&tags=dhis2,fhir&page=1
      PUT /api/workflows/a1b2c3d4-.../template
      {"name": "DHIS2 to FHIR", "description": "...", "tags": ["dhis2"]}
  """
  use LightningWeb, :controller

  alias Lightning.Workflows
  alias Lightning.Workflows.YamlFormat.V2, as: YamlV2
  alias Lightning.WorkflowTemplates
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Helpers
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :publish_template}
       when action in [:publish]

  @doc """
  Lists templates by name, paged, filtered by `q` (a case-insensitive search
  of name and description) and `tags` (comma-separated; a template matches
  when it carries every tag).
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def index(conn, params) do
    filters =
      [q: blank_to_nil(params["q"]), tags: tags(params["tags"])]
      |> Enum.reject(fn {_key, value} -> value in [nil, []] end)

    page =
      WorkflowTemplates.paginate_templates(filters, Filters.page(params))

    json(conn, %{
      data: Enum.map(page.entries, &template/1),
      meta: Helpers.page_meta(page),
      links:
        Helpers.pagination_links(
          conn,
          page,
          Enum.map(filters, fn
            {:tags, tags} -> {:tags, Enum.join(tags, ",")}
            other -> other
          end)
        )
    })
  end

  @doc """
  Publishes the workflow as it is now, as v2 YAML with its positions. A
  workflow has at most one template, so publishing again updates it: 201 when
  it creates, 200 when it updates.
  """
  @spec publish(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def publish(conn, _params) do
    body = conn.body_params

    with {:ok, workflow} <-
           Target.in_project_of(
             conn.assigns.scope,
             Request.param(conn, "id"),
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
         {:ok, code} <- YamlV2.serialize_workflow(workflow),
         existing = WorkflowTemplates.get_template_by_workflow_id(workflow.id),
         {:ok, template} <-
           body
           |> Map.take(["name", "description", "tags"])
           |> Map.merge(%{
             "workflow_id" => workflow.id,
             "code" => code,
             "positions" => workflow.positions
           })
           |> Map.update("tags", [], &(&1 || []))
           |> WorkflowTemplates.create_template() do
      conn
      |> put_status(if(existing, do: :ok, else: :created))
      |> json(%{data: template(template)})
    end
  end

  defp template(template) do
    Map.take(template, [
      :id,
      :name,
      :description,
      :tags,
      :workflow_id,
      :code,
      :positions,
      :inserted_at,
      :updated_at
    ])
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp tags(value) when is_binary(value) do
    value
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp tags(_value), do: []
end
