defmodule Lightning.Projects.MembershipListParams do
  @moduledoc """
  What a page of a person's memberships asks for
  (`Lightning.Projects.paginate_memberships_for/2`): the one project to answer
  for, if any, and the page. The defaults list the first page of 10, every
  project.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{
          project_id: Ecto.UUID.t() | nil,
          page: pos_integer(),
          page_size: pos_integer()
        }

  @primary_key false
  embedded_schema do
    field :project_id, Ecto.UUID
    field :page, :integer, default: 1
    field :page_size, :integer, default: 10
  end

  @doc "The params in `attrs`, or a changeset with an error on each bad one."
  @spec new(map()) :: {:ok, t()} | {:error, Ecto.Changeset.t()}
  def new(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:project_id, :page, :page_size])
    |> validate_number(:page, greater_than: 0)
    |> validate_number(:page_size, greater_than: 0)
    |> apply_action(:validate)
  end
end
