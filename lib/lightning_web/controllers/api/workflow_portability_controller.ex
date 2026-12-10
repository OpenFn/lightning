defmodule LightningWeb.API.WorkflowPortabilityController do
  @moduledoc """
  Moves a workflow in and out of a project as a whole: export it as YAML,
  create one from YAML, or copy one. Only `/api/v3` routes here.

      GET  /api/v3/projects/:project_id/workflows/:id/yaml
      POST /api/v3/projects/:project_id/workflows/yaml
      POST /api/v3/projects/:project_id/workflows/:id/copies

  The YAML is the v2 portability format
  (`Lightning.Workflows.YamlFormat.V2`), the one the workflow editor's
  download gives. The export answers a `workflow-yaml` resource with the text
  in `attributes.yaml`, and the import takes the same document back:
  `{"data": {"type": "workflow-yaml", "attributes": {"yaml": "..."}}}`. A
  `name` beside it names the new workflow instead of the YAML's `name`.

  A copy takes `{"data": {"type": "workflows", "attributes": {"name": ...}}}`,
  where `name` is optional and defaults to the original's with ` copy` after
  it. Its triggers start disabled.

  Reading needs standing in the project; importing and copying need editor.
  Both create answers 201 with the new workflow and its triggers, jobs and
  edges in `included`. YAML that can't be read, or isn't a workflow, is a 422
  entry at `#/data/attributes/yaml` saying why.
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias Lightning.Workflows.GraphRules
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowUsageLimiter
  alias Lightning.Workflows.YamlFormat.V2
  alias Lightning.Workflows.YamlFormat.V2Import
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.WorkflowJSON

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action == :export

  plug AuthorizeAction,
       {:project_users, :create_workflow}
       when action in [:create_from_yaml, :copy]

  @graph [edges: [], jobs: [], triggers: []]

  @spec export(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def export(conn, _params) do
    with {:ok, workflow} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2, include: @graph)
           ),
         {:ok, yaml} <- serialize(workflow) do
      render(conn, "yaml.json", workflow: workflow, yaml: yaml)
    end
  end

  @spec create_from_yaml(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def create_from_yaml(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow}
           ),
         {:ok, body} <-
           Request.document(conn, "workflow-yaml", attributes: [:yaml, :name]),
         {:ok, attrs} <- read_yaml(body) do
      attrs
      |> maybe_rename(body.attributes["name"])
      |> create(conn, project, body.attributes_under ++ [:yaml])
    end
  end

  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    with {:ok, original} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :create_workflow},
             Request.param(conn, "id"),
             &Workflows.get_workflow_for_project(&1, &2, include: @graph)
           ),
         {:ok, body} <-
           Request.document(conn, "workflows", attributes: [:name]),
         :ok <- Errors.refuse(body.entries) do
      name = body.attributes["name"] || "#{original.name} copy"

      original
      |> Workflows.copy_attrs(name)
      |> create(conn, %{id: original.project_id}, body.attributes_under)
    end
  end

  defp serialize(workflow) do
    case V2.serialize_workflow(workflow) do
      {:ok, yaml} -> {:ok, yaml}
      {:error, _reason} -> {:error, :export_conflict}
    end
  end

  defp read_yaml(body) do
    yaml_at = body.attributes_under ++ [:yaml]

    yaml_entries =
      case body.attributes["yaml"] do
        yaml when is_binary(yaml) ->
          []

        nil ->
          [Errors.entry(yaml_at, {"can't be blank", validation: :required})]

        _other ->
          [
            Errors.entry(
              yaml_at,
              {"is invalid", type: :string, validation: :cast}
            )
          ]
      end

    with :ok <- Errors.refuse(body.entries ++ yaml_entries) do
      case V2Import.parse(body.attributes["yaml"]) do
        {:ok, attrs} ->
          {:ok, attrs}

        {:error, reason} ->
          Errors.refuse([Errors.entry(yaml_at, {reason, code: :invalid})])
      end
    end
  end

  defp maybe_rename(attrs, name) when is_binary(name),
    do: Map.put(attrs, "name", name)

  defp maybe_rename(attrs, _name), do: attrs

  # As `LightningWeb.API.WorkflowsController` saves: the graph's rules and the
  # body whole before the plan limit, so a 422 never carries a limit.
  defp create(attrs, conn, project, under) do
    changeset =
      %Workflow{}
      |> Workflow.changeset(Map.put(attrs, "project_id", project.id))
      |> GraphRules.validate()

    with :ok <- refuse_invalid(changeset, under),
         :ok <- WorkflowUsageLimiter.limit_workflow_activation(changeset),
         {:ok, workflow} <-
           Workflows.save_workflow(changeset, conn.assigns.current_resource) do
      {:ok, workflow} =
        Workflows.get_workflow_for_project(workflow.project_id, workflow.id,
          include: @graph
        )

      conn
      |> put_status(:created)
      |> put_resp_header(
        "location",
        ~p"/api/projects/#{workflow.project_id}/workflows/#{workflow.id}"
      )
      |> render("show.json", workflow: workflow)
    else
      {:error, %Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: under)}

      other ->
        other
    end
  end

  defp refuse_invalid(%Changeset{valid?: true}, _under), do: :ok

  defp refuse_invalid(changeset, under),
    do: {:error, Errors.problem(changeset, %{}, under: under)}
end
