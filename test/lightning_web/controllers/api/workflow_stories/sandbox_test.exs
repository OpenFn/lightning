defmodule LightningWeb.API.WorkflowStories.SandboxTest do
  @moduledoc """
  WORKFLOW-36: an editor edits a workflow in a sandbox.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.WorkflowStoriesHelpers

  test "an editor of a sandbox changes a workflow there, and main is untouched",
       %{conn: conn} do
    main = insert(:project)
    sandbox = insert(:project, parent: main)
    on_main = workflow_in(main, name: "shared")
    in_sandbox = workflow_in(sandbox, name: "shared")
    editor = member(sandbox, :editor)

    assert %{"workflow" => %{"name" => "changed in sandbox"}} =
             conn
             |> as(editor)
             |> patch(
               ~p"/api/projects/#{sandbox.id}/workflows/#{in_sandbox.id}",
               Jason.encode!(%{name: "changed in sandbox"})
             )
             |> json_response(200)

    assert Lightning.Repo.reload!(on_main).name == "shared"
  end
end
