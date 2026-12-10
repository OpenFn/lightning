Code.require_file("support.exs", __DIR__)

defmodule LightningWeb.ExperimentChecks.Project.Project02Test do
  @moduledoc "PROJECT-02: Viewer can list the projects they belong to."
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.ExperimentChecks.Project.Support

  @tag story: "PROJECT-02", story_line: "story"
  test "PROJECT-02 story a viewer lists the projects they belong to, and no others" do
    viewer = insert(:user)
    mine = project_with([{viewer, :viewer}, {insert(:user), :owner}])
    also_mine = project_with([{viewer, :owner}])
    not_mine = project_with([{insert(:user), :owner}])

    body = pat(viewer) |> get_path("/api/projects") |> json_body(200)

    ids = Enum.map(body["data"], & &1["id"])
    assert mine.id in ids
    assert also_mine.id in ids
    refute not_mine.id in ids

    entry = Enum.find(body["data"], &(&1["id"] == mine.id))
    assert entry["type"] == "projects"
    assert entry["attributes"]["name"] == mine.name
  end

  @tag story: "PROJECT-02", story_line: "cross:auth.missing_grant"
  test "PROJECT-02 cross:auth.missing_grant a token without projects:write can't list projects" do
    project_with([{insert(:user), :owner}])

    service_account_without_grant()
    |> get_path("/api/projects")
    |> assert_insufficient_scope()
  end
end
