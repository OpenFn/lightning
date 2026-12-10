defmodule LightningWeb.API.WorkflowTemplatesController do
  @moduledoc """
  Lists the workflow templates published on the instance. Anyone with a token
  for projects may read them: a template is published for everyone.

      GET /api/workflow_templates?q=fhir&tags=dhis2,fhir&page=2
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.WorkflowTemplates
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters

  action_fallback FallbackController

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :access_project}

  @doc """
  A page of templates by name. `q` searches name and description; `tags` is a
  comma-separated list every template returned carries.
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, filters} <-
           {%{}, %{q: :string, tags: :string}}
           |> Changeset.cast(params, [:q, :tags])
           |> Changeset.apply_action(:validate)
           |> Errors.refuse_parameters() do
      tags =
        case filters[:tags] do
          nil ->
            nil

          tags ->
            tags |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
        end

      render(conn, :index,
        page:
          WorkflowTemplates.paginate_templates(
            %{q: filters[:q], tags: tags},
            Filters.page(params)
          ),
        filters: filters,
        conn: conn
      )
    end
  end
end
