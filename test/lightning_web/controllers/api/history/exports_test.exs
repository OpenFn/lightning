defmodule LightningWeb.API.History.ExportsTest do
  use LightningWeb.ConnCase, async: false

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]
  import Swoosh.TestAssertions

  alias Lightning.Projects.File, as: ProjectFile
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  defp export_url(project, export),
    do:
      "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/history_exports/#{export.id}"

  describe "asking for an export" do
    test "an editor asks, is emailed when it is ready, and gets it enqueued", %{
      conn: conn,
      project: project,
      user: user
    } do
      insert_work_order(project, state: :failed)

      body =
        conn
        |> post(~p"/api/projects/#{project.id}/history_exports", %{
          "filter" => %{"state" => ["failed"], "search" => "abc"}
        })
        |> json_response(202)

      [export] = Repo.all(ProjectFile)

      assert body == %{
               "data" => %{
                 "type" => "history_exports",
                 "id" => export.id,
                 "attributes" => %{
                   "state" => "enqueued",
                   "filename" => nil,
                   "created_by_id" => user.id,
                   "created_by_name" => "#{user.first_name} #{user.last_name}",
                   "download_url" => nil,
                   "inserted_at" => DateTime.to_iso8601(export.inserted_at),
                   "updated_at" => body["data"]["attributes"]["updated_at"]
                 },
                 "relationships" => %{},
                 "links" => %{"self" => export_url(project, export)}
               },
               "included" => [],
               "links" => %{"self" => export_url(project, export)}
             }

      assert %{status: :completed} = export

      assert_email_sent(
        to: [{"#{user.first_name} #{user.last_name}", user.email}]
      )
    end

    test "refuses filters an export can't apply, and bad ones", %{
      conn: conn,
      project: project
    } do
      conn
      |> post(~p"/api/projects/#{project.id}/history_exports", %{
        "filter" => %{
          "updated_after" => "2024-01-01T00:00:00Z",
          "state" => "sideways"
        },
        "format" => "csv"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/format",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/filter/updated_after",
          "code" => "not_supported",
          "detail" => "can't be used to filter an export"
        },
        %{
          "pointer" => "#/filter/state",
          "code" => "not_allowed",
          "detail" => "has an invalid entry"
        }
      ])

      assert Repo.all(ProjectFile) == []
    end
  end

  describe "reading exports" do
    @tag role: :viewer
    test "any collaborator lists them, reads one, and downloads it once completed",
         %{conn: conn, project: project} do
      requester = insert(:user, first_name: "Ada", last_name: "Lovelace")

      source = Path.join(System.tmp_dir!(), "#{Ecto.UUID.generate()}.zip")
      File.write!(source, "zip bytes")
      zip = "exports/#{project.id}/#{Ecto.UUID.generate()}.zip"
      {:ok, _} = Lightning.Storage.store(source, zip)

      done =
        insert(:project_file,
          project: project,
          created_by: requester,
          status: :completed,
          type: :export,
          path: zip,
          inserted_at: ~U[2024-01-02 00:00:00Z]
        )

      waiting =
        insert(:project_file,
          project: project,
          created_by: requester,
          status: :in_progress,
          type: :export,
          inserted_at: ~U[2024-01-01 00:00:00Z]
        )

      list =
        conn
        |> get(~p"/api/projects/#{project.id}/history_exports")
        |> json_response(200)

      assert Enum.map(list["data"], & &1["id"]) == [done.id, waiting.id]
      assert list["meta"]["total_entries"] == 2

      assert %{"data" => %{"attributes" => attributes}} =
               conn
               |> get(~p"/api/projects/#{project.id}/history_exports/#{done.id}")
               |> json_response(200)

      assert attributes["state"] == "completed"
      assert attributes["filename"] == Path.basename(zip)
      assert attributes["created_by_name"] == "Ada Lovelace"

      assert attributes["download_url"] ==
               export_url(project, done) <> "/download"

      assert conn
             |> get(
               ~p"/api/projects/#{project.id}/history_exports/#{done.id}/download"
             )
             |> response(200) == "zip bytes"

      conn
      |> get(
        ~p"/api/projects/#{project.id}/history_exports/#{waiting.id}/download"
      )
      |> assert_problem(503, :not_ready, [])
    end
  end

  describe "who may reach it" do
    @tag role: :viewer
    test "a viewer may not ask; strangers and unmet MFA are refused everywhere",
         %{conn: viewer, project: project} do
      export =
        insert(:project_file,
          project: project,
          created_by: insert(:user),
          type: :export,
          status: :enqueued
        )

      stranger = assign_bearer(viewer, insert(:user))
      {service_account, _} = with_service_account(viewer, ["projects:write"])
      editor = insert(:user)

      guarded =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: editor, role: :editor}]
        )

      short_of_mfa = assign_bearer(viewer, editor)
      unknown = Ecto.UUID.generate()
      base = "/api/projects/#{project.id}/history_exports"

      for {caller, path} <- [
            {viewer, base},
            {stranger, base},
            {service_account, base},
            {short_of_mfa, "/api/projects/#{guarded.id}/history_exports"}
          ] do
        caller
        |> post(path, %{"filter" => %{}})
        |> assert_problem(403, :forbidden, [])
      end

      for {caller, path, status, code, entries} <- [
            {stranger, base, 403, :forbidden, []},
            {stranger, "#{base}/#{export.id}", 403, :forbidden, []},
            {stranger, "#{base}/#{unknown}", 403, :forbidden, []},
            {stranger, "#{base}/nope/download", 403, :forbidden, []},
            {short_of_mfa, "/api/projects/#{guarded.id}/history_exports", 403,
             :forbidden, []},
            {viewer, "#{base}/#{unknown}", 404, :not_found, []},
            {viewer, "#{base}/nope", 400, :invalid_parameter,
             [not_a_uuid_entry(%{"path" => "id"})]}
          ] do
        caller |> get(path) |> assert_problem(status, code, entries)
      end
    end
  end
end
