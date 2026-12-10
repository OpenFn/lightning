defmodule LightningWeb.API.Runs.CancellingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiRunsHelpers

  alias Lightning.Repo
  alias Lightning.Run

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    project = insert(:project)
    {editor, _user} = as_role(conn, project, :editor)
    records = ran_workflow(project)

    %{
      conn: conn,
      editor: editor,
      project: project,
      records: records,
      queued: finished_run(project, records, :available).run
    }
  end

  describe "cancelling a run" do
    test "a queued run is cancelled and answered", %{editor: editor, queued: run} do
      conn = patch(editor, "/api/runs/#{run.id}", %{"state" => "cancelled"})
      run = Repo.get!(Run, run.id)
      assert run.state == :cancelled

      assert json_response(conn, 200) == %{
               "data" => %{
                 "type" => "runs",
                 "id" => run.id,
                 "relationships" => %{},
                 "links" => %{
                   "self" => "#{LightningWeb.Endpoint.url()}/api/runs/#{run.id}"
                 },
                 "attributes" => %{
                   "state" => "cancelled",
                   "started_at" => nil,
                   "finished_at" => nil,
                   "priority" => "normal",
                   "error_type" => nil
                 }
               },
               "included" => [],
               "links" => %{
                 "self" => "#{LightningWeb.Endpoint.url()}/api/runs/#{run.id}"
               }
             }
    end

    test "a run a worker has claimed can't be cancelled", %{
      editor: editor,
      project: project,
      records: records
    } do
      for state <- [:claimed, :started, :success] do
        %{run: run} = finished_run(project, records, state)

        editor
        |> patch("/api/runs/#{run.id}", %{"state" => "cancelled"})
        |> assert_problem(422, :invalid, [
          %{
            "pointer" => "#/state",
            "code" => "not_allowed",
            "detail" => "a run a worker has claimed can't be cancelled"
          }
        ])

        assert Repo.get!(Run, run.id).state == state
      end
    end

    test "a body that asks for anything but cancelling is 422", %{
      editor: editor,
      queued: run
    } do
      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/state",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{"state" => "success"},
             [
               %{
                 "pointer" => "#/state",
                 "code" => "not_allowed",
                 "detail" => "can only be cancelled"
               }
             ]},
            {%{"state" => "cancelled", "priority" => "immediate"},
             [
               %{
                 "pointer" => "#/priority",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        editor
        |> patch("/api/runs/#{run.id}", body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.get!(Run, run.id).state == :available
    end
  end

  describe "who may reach it" do
    test "viewers, strangers and the service account get the same 403 whether or not the run exists",
         %{conn: conn, editor: editor, project: project, queued: run} do
      unknown = Ecto.UUID.generate()

      for {_label, caller} <- refused_callers(conn, project),
          id <- [run.id, unknown, "nope"] do
        caller
        |> patch("/api/runs/#{id}", %{"state" => "cancelled"})
        |> assert_problem(403, :forbidden, [])
      end

      # Only the service account may learn which runs exist at the top level.
      for id <- [unknown, "nope"] do
        editor
        |> patch("/api/runs/#{id}", %{"state" => "cancelled"})
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.get!(Run, run.id).state == :available
    end
  end
end
