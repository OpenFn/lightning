defmodule LightningWeb.API.Requests.WorkflowEnabledDocument do
  @moduledoc """
  The attributes of `PUT /api/projects/:project_id/workflows/:id/enabled`:
  `enabled`, a JSON boolean, which the route requires.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias LightningWeb.API.Types

  @primary_key false
  embedded_schema do
    field :enabled, Types.Boolean
  end

  @doc false
  def operation_id, do: "putProjectWorkflowEnabled"

  @spec changeset(%__MODULE__{}, map()) :: Ecto.Changeset.t()
  def changeset(request, params) do
    request
    |> cast(params, [:enabled])
    |> validate_required(:enabled)
  end
end
