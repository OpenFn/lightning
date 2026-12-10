defmodule Lightning.Projects.PromotionRequest do
  @moduledoc """
  A request to promote what a sandbox changed into its parent project. It is
  `open` until merged, then `merged`.
  """
  use Lightning.Schema

  alias Lightning.Accounts.User
  alias Lightning.Projects.Project

  @type t :: %__MODULE__{}

  schema "promotion_requests" do
    belongs_to :sandbox, Project
    belongs_to :parent, Project
    belongs_to :created_by, User
    belongs_to :merged_by, User

    field :state, Ecto.Enum, values: [:open, :merged], default: :open
    field :merged_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end
end
