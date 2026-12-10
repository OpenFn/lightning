defmodule LightningWeb.API.History.ExportHistoryTest do
  @moduledoc "HISTORY-06: Editor can export history."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    editor = insert(:user, first_name: "Ada", last_name: "Lovelace")
    viewer = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer}
        ]
      )

    conn = put_req_header(conn, "accept", "application/json")

    {:ok,
     conn: assign_bearer(conn, editor),
     viewer: assign_bearer(conn, viewer),
     editor: editor,
     project: project}
  end

  test "an editor asks for an export; it is enqueued and will email them", %{
    conn: conn,
    editor: editor,
    project: project
  } do
    body =
      Oban.Testing.with_testing_mode(:manual, fn ->
        conn
        |> post(~p"/api/projects/#{project.id}/history_exports", %{
          filter: %{state: "failed", search: "abc"}
        })
        |> json_response(202)
      end)

    assert %{
             "data" => %{
               "type" => "history_exports",
               "id" => id,
               "attributes" => %{
                 "state" => "enqueued",
                 "filename" => nil,
                 "download_url" => nil,
                 "created_by_id" => created_by_id,
                 "created_by_name" => "Ada Lovelace"
               }
             }
           } = body

    assert created_by_id == editor.id

    # The worker that builds the zip emails the requester when it completes.
    assert_enqueued(
      worker: Lightning.WorkOrders.ExportWorker,
      args: %{"project_file" => id, "project_id" => project.id}
    )

    [job] = all_enqueued(worker: Lightning.WorkOrders.ExportWorker)
    assert job.args["search_params"]["status"] == ["failed"]
    assert job.args["search_params"]["search_term"] == "abc"
  end

  test "the requester is emailed when the export is ready", %{
    conn: conn,
    editor: editor,
    project: project
  } do
    # Oban runs inline in tests, so the export is built during the request.
    %{"data" => %{"id" => id}} =
      conn
      |> post(~p"/api/projects/#{project.id}/history_exports", %{})
      |> json_response(202)

    Swoosh.TestAssertions.assert_email_sent(
      to: [{"Ada Lovelace", editor.email}],
      subject: "Your OpenFn History Export Is Complete"
    )

    assert %{"state" => "completed", "download_url" => url} =
             conn
             |> get(~p"/api/projects/#{project.id}/history_exports/#{id}")
             |> json_response(200)
             |> get_in(["data", "attributes"])

    assert url =~ "/download"
  end

  test "filters the History page can't express are refused", %{
    conn: conn,
    project: project
  } do
    conn
    |> post(~p"/api/projects/#{project.id}/history_exports", %{
      filter: %{updated_after: "2024-01-01T00:00:00Z"}
    })
    |> assert_problem(422, :invalid, [
      %{
        "pointer" => "#/filter/updated_after",
        "code" => "not_supported",
        "detail" => "can't be used to export history"
      }
    ])
  end

  test "a viewer can't ask for one, but any collaborator lists, gets and downloads it",
       %{viewer: viewer, editor: editor, project: project} do
    viewer
    |> post(~p"/api/projects/#{project.id}/history_exports", %{})
    |> assert_problem(403, :forbidden)

    source = Path.join(System.tmp_dir!(), "export-#{Ecto.UUID.generate()}")
    File.write!(source, "zip bytes")
    on_exit(fn -> File.rm(source) end)

    {:ok, zip} =
      Lightning.Storage.store(
        source,
        "exports/#{Ecto.UUID.generate()}/history.zip"
      )

    done =
      insert(:project_file,
        project: project,
        created_by: editor,
        status: :completed,
        path: zip,
        inserted_at: ~U[2024-01-02 00:00:00Z]
      )

    pending =
      insert(:project_file,
        project: project,
        created_by: editor,
        inserted_at: ~U[2024-01-01 00:00:00Z]
      )

    insert(:project_file)

    list =
      viewer
      |> get(~p"/api/projects/#{project.id}/history_exports")
      |> json_response(200)

    assert Enum.map(list["data"], & &1["id"]) == [done.id, pending.id]
    assert list["meta"]["total_entries"] == 2

    one =
      viewer
      |> get(~p"/api/projects/#{project.id}/history_exports/#{done.id}")
      |> json_response(200)

    assert one["data"]["attributes"]["filename"] == "history.zip"

    assert one["data"]["attributes"]["download_url"] =~
             "/api/projects/#{project.id}/history_exports/#{done.id}/download"

    assert viewer
           |> get(
             ~p"/api/projects/#{project.id}/history_exports/#{done.id}/download"
           )
           |> response(200) == "zip bytes"

    viewer
    |> get(
      ~p"/api/projects/#{project.id}/history_exports/#{pending.id}/download"
    )
    |> assert_problem(503, :not_ready)
  end

  test "an export in another project is 404; a stranger and the service account 403",
       %{conn: conn, project: project} do
    elsewhere = insert(:project_file)

    conn
    |> get(~p"/api/projects/#{project.id}/history_exports/#{elsewhere.id}")
    |> assert_problem(404, :not_found)

    conn
    |> assign_bearer(insert(:user))
    |> get(~p"/api/projects/#{project.id}/history_exports")
    |> assert_problem(403, :forbidden)

    {service_account, _account} = with_service_account(conn, ["projects:write"])

    service_account
    |> post(~p"/api/projects/#{project.id}/history_exports", %{})
    |> assert_problem(403, :forbidden)
  end
end
