defmodule LightningWeb.API.Runs.NamingADataclipTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.ServiceAccountHelpers, only: [with_service_account: 2]

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{project: project} do
    %{
      dataclip:
        insert(:dataclip,
          project: project,
          type: :step_result,
          body: %{"x" => 1}
        )
    }
  end

  describe "naming a dataclip" do
    test "saves the name, audits it and answers the dataclip", %{
      conn: conn,
      dataclip: dataclip,
      user: user
    } do
      body =
        conn
        |> patch(~p"/api/dataclips/#{dataclip}", %{name: "patient sample"})
        |> json_response(200)

      assert body["data"]["attributes"]["name"] == "patient sample"
      assert body["data"]["attributes"]["body"] == %{"x" => 1}
      assert Repo.reload!(dataclip).name == "patient sample"

      assert Repo.exists?(
               from(a in Lightning.Auditing.Audit,
                 where:
                   a.item_id == ^dataclip.id and a.event == "label_created" and
                     a.actor_id == ^user.id
               )
             )
    end

    test "null removes the name", %{conn: conn, dataclip: dataclip} do
      dataclip |> Ecto.Changeset.change(name: "old") |> Repo.update!()

      body =
        conn
        |> patch(~p"/api/dataclips/#{dataclip}", %{name: nil})
        |> json_response(200)

      assert body["data"]["attributes"]["name"] == nil
      assert Repo.reload!(dataclip).name == nil
    end

    test "a named dataclip is kept when retention wipes the others", %{
      conn: conn,
      project: project,
      dataclip: named
    } do
      other = insert(:dataclip, project: project, type: :step_result, body: %{})

      conn
      |> patch(~p"/api/dataclips/#{named}", %{name: "keep me"})
      |> json_response(200)

      Repo.update_all(
        Lightning.Invocation.Query.wipe_dataclips(
          from(d in Dataclip, where: d.project_id == ^project.id)
        ),
        []
      )

      assert Repo.reload!(named).wiped_at == nil
      assert Repo.reload!(other).wiped_at
    end

    test "a name already used in the project, or a body that isn't one, is 422",
         %{conn: conn, project: project, dataclip: dataclip} do
      insert(:dataclip, project: project, name: "taken")

      for {body, entries} <- [
            {%{name: "taken"},
             [
               %{
                 "pointer" => "#/name",
                 "code" => "taken",
                 "detail" => "has already been taken"
               }
             ]},
            {%{name: 12},
             [
               %{
                 "pointer" => "#/name",
                 "code" => "type",
                 "detail" => "is not a string or null"
               }
             ]},
            {%{},
             [
               %{
                 "pointer" => "#/name",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{name: "fine", body: %{}},
             [
               %{
                 "pointer" => "#/body",
                 "code" => "unknown_key",
                 "detail" => "is not accepted"
               }
             ]}
          ] do
        conn
        |> patch(~p"/api/dataclips/#{dataclip}", body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.reload!(dataclip).name == nil
    end
  end

  describe "who may reach it" do
    test "viewers, strangers and the service account get the same 403 whether or not the dataclip exists",
         %{conn: conn, project: project, dataclip: dataclip} do
      viewer = insert(:user)
      insert(:project_user, project: project, user: viewer, role: :viewer)
      {service_account, _} = with_service_account(conn, ["projects:write"])

      for caller <- [
            assign_bearer(conn, viewer),
            assign_bearer(conn, insert(:user)),
            service_account
          ],
          id <- [dataclip.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller
        |> patch("/api/dataclips/#{id}", %{name: "x"})
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.reload!(dataclip).name == nil
    end
  end
end
