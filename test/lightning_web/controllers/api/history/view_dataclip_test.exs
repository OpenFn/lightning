defmodule LightningWeb.API.History.ViewDataclipTest do
  @moduledoc "HISTORY-03: Viewer can view a dataclip."
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Repo

  setup %{conn: conn} do
    viewer = insert(:user)
    project = insert(:project, project_users: [%{user: viewer, role: :viewer}])

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign_bearer(viewer)

    {:ok, conn: conn, project: project}
  end

  test "a viewer reads a dataclip with its body", %{conn: conn, project: project} do
    dataclip =
      insert(:dataclip,
        project: project,
        type: :saved_input,
        name: "my input",
        body: %{"data" => %{"a" => 1}}
      )

    body = conn |> get(~p"/api/dataclips/#{dataclip.id}") |> json_response(200)
    url = "#{LightningWeb.Endpoint.url()}/api/dataclips/#{dataclip.id}"

    assert %{
             "data" => %{
               "type" => "dataclips",
               "id" => id,
               "attributes" => %{
                 "name" => "my input",
                 "type" => "saved_input",
                 "project_id" => project_id,
                 "wiped_at" => nil,
                 "body" => %{"data" => %{"a" => 1}}
               },
               "links" => %{"self" => ^url}
             },
             "links" => %{"self" => ^url}
           } = body

    assert id == dataclip.id
    assert project_id == project.id
  end

  test "an http_request body carries data and request", %{
    conn: conn,
    project: project
  } do
    dataclip = insert(:http_request_dataclip, project: project)

    assert %{"data" => %{"foo" => "bar"}, "request" => %{"headers" => _}} =
             conn
             |> get(~p"/api/dataclips/#{dataclip.id}")
             |> json_response(200)
             |> get_in(["data", "attributes", "body"])
  end

  test "values from the request's webhook credentials are masked", %{
    conn: conn,
    project: project
  } do
    workflow = insert(:workflow, project: project)
    trigger = insert(:trigger, workflow: workflow, type: :webhook)

    auth =
      insert(:webhook_auth_method,
        project: project,
        auth_type: :basic,
        username: "secretuser",
        password: "secretpass"
      )

    trigger
    |> Repo.preload(:webhook_auth_methods)
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_assoc(:webhook_auth_methods, [auth])
    |> Repo.update!()

    dataclip =
      insert(:dataclip,
        project: project,
        type: :http_request,
        body: %{"user" => "secretuser", "pass" => "secretpass"}
      )

    insert(:workorder, workflow: workflow, trigger: trigger, dataclip: dataclip)

    resp = conn |> get(~p"/api/dataclips/#{dataclip.id}") |> response(200)

    # The scrubber masks the secret half of basic auth, as the app does.
    refute resp =~ "secretpass"
    assert resp =~ "***"
  end

  test "values from the step's credentials are masked", %{
    conn: conn,
    project: project
  } do
    user = insert(:user)

    credential =
      insert(:credential, user: user)
      |> with_body(%{name: "main", body: %{"password" => "hunter2-very-secret"}})

    project_credential =
      insert(:project_credential, project: project, credential: credential)

    workflow = insert(:workflow, project: project)

    job =
      insert(:job, workflow: workflow, project_credential: project_credential)

    output =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: %{"echo" => "hunter2-very-secret"}
      )

    trigger = insert(:trigger, workflow: workflow)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: build(:dataclip, project: project)
      )

    run =
      insert(:run,
        work_order: work_order,
        starting_trigger: trigger,
        dataclip: work_order.dataclip
      )

    step =
      insert(:step,
        job: job,
        output_dataclip: output,
        started_at: DateTime.utc_now()
      )

    Repo.insert!(%Lightning.RunStep{run_id: run.id, step_id: step.id})

    resp = conn |> get(~p"/api/dataclips/#{output.id}") |> response(200)

    refute resp =~ "hunter2-very-secret"
  end

  test "a wiped dataclip (zero persistence) has nothing to show", %{
    conn: conn,
    project: project
  } do
    dataclip =
      insert(:dataclip,
        project: project,
        type: :step_result,
        body: nil,
        wiped_at: DateTime.utc_now() |> DateTime.truncate(:second)
      )

    attributes =
      conn
      |> get(~p"/api/dataclips/#{dataclip.id}")
      |> json_response(200)
      |> get_in(["data", "attributes"])

    assert attributes["body"] == nil
    refute is_nil(attributes["wiped_at"])
  end

  test "a stranger, and the service account, are 403; whatever the id", %{
    conn: conn,
    project: project
  } do
    dataclip = insert(:dataclip, project: project)
    stranger = assign_bearer(conn, insert(:user))

    for path <- [
          ~p"/api/dataclips/#{dataclip.id}",
          ~p"/api/dataclips/#{Ecto.UUID.generate()}",
          "/api/dataclips/nope"
        ] do
      stranger |> get(path) |> assert_problem(403, :forbidden)
    end

    {service_account, _account} = with_service_account(conn, ["projects:write"])

    service_account
    |> get(~p"/api/dataclips/#{dataclip.id}")
    |> assert_problem(403, :forbidden)
  end
end
