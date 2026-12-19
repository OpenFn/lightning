defmodule Lightning.Projects.ListParams do
  @moduledoc """
  What a page of projects asks for (`Lightning.Projects.paginate_projects_for/3`):
  the text to find in a project's name, the order and the page.

  `sort_by` is `:name` or `:last_updated_at`, the latest `updated_at` of the
  project's workflows that aren't deleted. The defaults list the first page of
  10 by name, A to Z.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{
          search: String.t() | nil,
          sort_by: :name | :last_updated_at,
          sort_direction: :asc | :desc,
          page: pos_integer(),
          page_size: pos_integer()
        }

  @primary_key false
  embedded_schema do
    field :search, :string
    field :sort_by, Ecto.Enum, values: [:name, :last_updated_at], default: :name
    field :sort_direction, Ecto.Enum, values: [:asc, :desc], default: :asc
    field :page, :integer, default: 1
    field :page_size, :integer, default: 10
  end

  @doc "The params in `attrs`, or a changeset with an error on each bad one."
  @spec new(map()) :: {:ok, t()} | {:error, Ecto.Changeset.t()}
  def new(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:search, :sort_by, :sort_direction, :page, :page_size])
    |> validate_number(:page, greater_than: 0)
    |> validate_number(:page_size, greater_than: 0)
    |> apply_action(:validate)
  end
end
