defmodule Lightning.Projects.PromotionRequest do
  @moduledoc """
  A request to promote what a sandbox changes into its parent.

  `changes` records, when the request is made, each workflow the sandbox
  adds, changes or removes against its parent, as
  `Lightning.Projects.Sandboxes.merge_preview/2` lists them. Merging it
  (`Lightning.Projects.PromotionRequests.merge/2`) brings every one of them
  into the parent, removals included, and records a promote release for each
  workflow, so the parent gets them as a new version.
  """
  use Lightning.Schema

  alias Lightning.Accounts.User
  alias Lightning.Projects.Project

  @type t :: %__MODULE__{}

  schema "sandbox_promotion_requests" do
    belongs_to :sandbox, Project
    belongs_to :target_project, Project
    belongs_to :created_by, User
    belongs_to :merged_by, User

    field :state, Ecto.Enum, values: [:open, :merged], default: :open
    field :changes, {:array, :map}, default: []
    field :merged_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc false
  def changeset(request, attrs) do
    request
    |> cast(attrs, [
      :id,
      :sandbox_id,
      :target_project_id,
      :created_by_id,
      :changes
    ])
    |> validate_required([:sandbox_id, :target_project_id])
    |> unique_constraint(:id, name: :sandbox_promotion_requests_pkey)
  end
end
