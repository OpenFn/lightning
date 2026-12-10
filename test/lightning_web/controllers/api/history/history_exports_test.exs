defmodule LightningWeb.API.History.HistoryExportsTest do
  @moduledoc "HISTORY-06: an editor can export history."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiReadHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp exports_path(project), do: ~p"/api/projects/#{project}/history_exports"

  describe "exporting history" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "an editor asks for an export, is emailed, and a viewer downloads it",
         %{
           conn: conn,
           project: project,
           user: user
         } do
      insert_work_order(project, state: :failed)

      body =
        conn
        |> post(exports_path(project), %{filter: %{state: "failed"}})
        |> json_response(202)

      assert %{
               "data" => %{
                 "type" => "history_exports",
                 "id" => id,
                 "attributes" => %{
                   "state" => _state,
                   "created_by_id" => created_by_id,
                   "created_by_name" => name
                 }
               }
             } = body

      assert created_by_id == user.id
      assert name == "#{user.first_name} #{user.last_name}"

      # Oban runs inline in tests, so the export is built and the requester
      # emailed by now.
      recipient = Swoosh.Email.Recipient.format(user)
      assert_received {:email, %Swoosh.Email{to: [^recipient]}}

      viewer = insert(:user)
      insert(:project_user, project: project, user: viewer, role: :viewer)
      viewer_conn = assign_bearer(conn, viewer)

      assert %{"data" => [%{"id" => ^id}], "meta" => %{"total_entries" => 1}} =
               viewer_conn |> get(exports_path(project)) |> json_response(200)

      assert %{
               "data" => %{
                 "attributes" => %{
                   "state" => "completed",
                   "filename" => filename,
                   "download_url" => download_url
                 }
               }
             } =
               viewer_conn
               |> get("#{exports_path(project)}/#{id}")
               |> json_response(200)

      assert filename =~ ".zip"
      assert download_url =~ "/history_exports/#{id}/download"

      download = viewer_conn |> get("#{exports_path(project)}/#{id}/download")
      assert download.status == 200
      assert [disposition] = get_resp_header(download, "content-disposition")
      assert disposition =~ "attachment"
    end

    test "an export not built yet has no download", %{
      conn: conn,
      project: project,
      user: user
    } do
      file =
        insert(:project_file,
          project: project,
          created_by: user,
          status: :enqueued
        )

      assert %{
               "data" => %{
                 "attributes" => %{"filename" => nil, "download_url" => nil}
               }
             } =
               conn
               |> get("#{exports_path(project)}/#{file.id}")
               |> json_response(200)

      conn
      |> get("#{exports_path(project)}/#{file.id}/download")
      |> assert_problem(404, :not_found)
    end

    test "an export of another project is not found", %{
      conn: conn,
      project: project
    } do
      file = insert(:project_file, project: insert(:project))

      conn
      |> get("#{exports_path(project)}/#{file.id}")
      |> assert_problem(404, :not_found)
    end

    test "a filter the export can't express is refused", %{
      conn: conn,
      project: project
    } do
      conn
      |> post(exports_path(project), %{
        filter: %{updated_after: "2024-01-01T00:00:00Z"}
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/filter/updated_after",
          "code" => "not_supported",
          "detail" => "can't be used to export history"
        }
      ])

      conn
      |> post(exports_path(project), %{work_order_ids: [Ecto.UUID.generate()]})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/work_order_ids",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/filter",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end

    @tag role: :viewer
    test "a viewer may not ask for an export", %{conn: conn, project: project} do
      conn
      |> post(exports_path(project), %{filter: %{}})
      |> assert_problem(403, :forbidden)
    end

    test "a stranger is refused everything", %{
      conn: conn,
      project: project,
      user: user
    } do
      file = insert(:project_file, project: project, created_by: user)
      stranger = assign_bearer(conn, insert(:user))

      stranger |> get(exports_path(project)) |> assert_problem(403, :forbidden)

      stranger
      |> get("#{exports_path(project)}/#{file.id}")
      |> assert_problem(403, :forbidden)

      stranger
      |> get("#{exports_path(project)}/#{file.id}/download")
      |> assert_problem(403, :forbidden)
    end

    test "the service account is refused", %{conn: conn, project: project} do
      {service_account, _account} =
        with_service_account(conn, ["projects:write"])

      service_account
      |> get(exports_path(project))
      |> assert_problem(403, :forbidden)

      service_account
      |> post(exports_path(project), %{filter: %{}})
      |> assert_problem(403, :forbidden)
    end
  end
end
