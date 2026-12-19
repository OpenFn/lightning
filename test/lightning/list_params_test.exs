defmodule Lightning.ListParamsTest do
  use ExUnit.Case, async: true

  alias Lightning.Projects
  alias Lightning.Workflows

  test "defaults to the first page of 10, by name A to Z" do
    assert Projects.ListParams.new(%{}) ==
             {:ok,
              %Projects.ListParams{
                search: nil,
                sort_by: :name,
                sort_direction: :asc,
                page: 1,
                page_size: 10
              }}

    assert Workflows.ListParams.new(%{}) ==
             {:ok,
              %Workflows.ListParams{
                search: nil,
                sort_by: :name,
                sort_direction: :asc,
                page: 1,
                page_size: 10
              }}
  end

  test "reads each list's own sort fields" do
    assert {:ok, %{sort_by: :last_updated_at, sort_direction: :desc}} =
             Projects.ListParams.new(%{
               sort_by: :last_updated_at,
               sort_direction: "desc"
             })

    assert {:ok, %{sort_by: :last_activity}} =
             Workflows.ListParams.new(%{sort_by: "last_activity"})

    assert {:error, %{errors: [sort_by: {"is invalid", opts}]}} =
             Projects.ListParams.new(%{sort_by: :last_activity})

    assert opts[:validation] == :inclusion
  end

  test "answers a changeset error for each bad value, never a raise" do
    for new <- [&Projects.ListParams.new/1, &Workflows.ListParams.new/1] do
      assert {:error, changeset} =
               new.(%{
                 search: ["a"],
                 sort_direction: "sideways",
                 page: 0,
                 page_size: -1
               })

      assert Enum.sort(Keyword.keys(changeset.errors)) ==
               [:page, :page_size, :search, :sort_direction]

      assert changeset.errors[:page] ==
               {"must be greater than %{number}",
                [validation: :number, kind: :greater_than, number: 0]}
    end
  end

  test "a workflow list's nil page_size asks for every workflow on one page" do
    assert {:ok, %Workflows.ListParams{page_size: nil}} =
             Workflows.ListParams.new(%{page_size: nil})
  end
end
