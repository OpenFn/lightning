defmodule Lightning.Workflows.ListParams do
  @moduledoc """
  What a page of a project's workflows asks for
  (`Lightning.Workflows.paginate_project_workflows/3`): the text to find in a
  workflow's name, the order and the page.

  `sort_by` is `:name` or `:last_activity`, the latest `last_activity` of the
  workflow's work orders. The defaults list the first page of 10 by name, A to
  Z. A `nil` `page_size` is one page holding every workflow.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{
          search: String.t() | nil,
          sort_by: :name | :last_activity,
          sort_direction: :asc | :desc,
          page: pos_integer(),
          page_size: pos_integer() | nil
        }

  @primary_key false
  embedded_schema do
    field :search, :string
    field :sort_by, Ecto.Enum, values: [:name, :last_activity], default: :name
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
