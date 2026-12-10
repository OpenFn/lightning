defmodule LightningWeb.API.V3.Sandboxes.PromotionRequestsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Projects.PromotionRequest
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows.Workflow

  defp as(conn, user),
    do:
      conn
      |> json_headers()
      |> assign_bearer(Lightning.Accounts.generate_api_token(user))

  defp json_headers(conn),
    do:
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

  defp open_request(conn, sandbox_id),
    do: post(conn, ~p"/api/v3/projects/#{sandbox_id}/promotion_requests", "")

  defp merge_request(conn, sandbox_id, id),
    do:
      post(
        conn,
        ~p"/api/v3/projects/#{sandbox_id}/promotion_requests/#{id}/merge",
        ""
      )

  defp workflow(project_id, name),
    do:
      Repo.one(
        from w in Workflow,
          where:
            w.project_id == ^project_id and w.name == ^name and
              is_nil(w.deleted_at)
      )

  setup do
    owner = insert(:user)

    parent =
      insert(:project,
        name: "parent",
        project_users: [%{user: owner, role: :owner}]
      )

    insert(:simple_workflow, project: parent, name: "alpha")
    insert(:simple_workflow, project: parent, name: "gamma")
    {:ok, sandbox} = Sandboxes.provision(parent, owner, %{name: "sb"})

    editor = insert(:user)
    insert(:project_user, project: sandbox, user: editor, role: :editor)

    # The sandbox adds beta, changes alpha and removes gamma.
    insert(:simple_workflow, project: sandbox, name: "beta")

    {:ok, _} =
      Lightning.WorkflowVersions.record_version(
        workflow(sandbox.id, "alpha"),
        "feedfacecafe",
        "app"
      )

    workflow(sandbox.id, "gamma")
    |> Ecto.Changeset.change(
      deleted_at: DateTime.utc_now() |> DateTime.truncate(:second)
    )
    |> Repo.update!()

    %{owner: owner, editor: editor, parent: parent, sandbox: sandbox}
  end

  test "an editor of the sandbox opens a request listing what it changes against its parent",
       %{conn: conn, editor: editor, parent: parent, sandbox: sandbox} do
    response =
      conn |> as(editor) |> open_request(sandbox.id) |> json_response(201)

    assert %{
             "data" => %{
               "type" => "promotion-requests",
               "id" => id,
               "attributes" => %{"state" => "open", "changes" => changes},
               "relationships" => %{
                 "sandbox" => %{"data" => %{"id" => sandbox_id}},
                 "parent" => %{"data" => %{"id" => parent_id}},
                 "created_by" => %{
                   "data" => %{"type" => "users", "id" => created_by}
                 }
               }
             }
           } = response

    assert {sandbox_id, parent_id, created_by} ==
             {sandbox.id, parent.id, editor.id}

    assert Enum.map(changes, &{&1["name"], &1["change"]}) == [
             {"alpha", "changed"},
             {"beta", "added"},
             {"gamma", "removed"}
           ]

    assert Repo.get(PromotionRequest, id).state == :open
  end

  test "merging carries the changes into the parent as a new version, removals included",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    %{"data" => %{"id" => id}} =
      conn |> as(owner) |> open_request(sandbox.id) |> json_response(201)

    response =
      conn |> as(owner) |> merge_request(sandbox.id, id) |> json_response(200)

    assert %{
             "data" => %{"attributes" => %{"state" => "merged", "changes" => []}}
           } = response

    assert workflow(parent.id, "beta")
    assert workflow(parent.id, "alpha")
    assert workflow(parent.id, "gamma") == nil

    conn
    |> as(owner)
    |> merge_request(sandbox.id, id)
    |> assert_problem(409, :already_merged, [])
  end

  test "an editor of the sandbox without editor on the parent may open but not merge",
       %{conn: conn, editor: editor, sandbox: sandbox} do
    %{"data" => %{"id" => id}} =
      conn |> as(editor) |> open_request(sandbox.id) |> json_response(201)

    conn
    |> as(editor)
    |> merge_request(sandbox.id, id)
    |> assert_problem(403, :forbidden, [])
  end

  test "a viewer and a non-member may not open one; a main project is 409",
       %{conn: conn, owner: owner, parent: parent, sandbox: sandbox} do
    viewer = insert(:user)
    insert(:project_user, project: sandbox, user: viewer, role: :viewer)

    for user <- [viewer, insert(:user)],
        id <- [sandbox.id, Ecto.UUID.generate(), "nope"] do
      conn |> as(user) |> open_request(id) |> assert_problem(403, :forbidden, [])
    end

    conn
    |> as(owner)
    |> open_request(parent.id)
    |> assert_problem(409, :not_a_sandbox, [])
  end

  test "the service account may open one but not merge it", %{
    conn: conn,
    sandbox: sandbox
  } do
    {sa_conn, _account} = with_service_account(conn, ["projects:write"])
    sa_conn = json_headers(sa_conn)

    %{"data" => %{"id" => id}} =
      sa_conn |> open_request(sandbox.id) |> json_response(201)

    sa_conn
    |> merge_request(sandbox.id, id)
    |> assert_problem(403, :forbidden, [])
  end
end
