defmodule LightningWeb.API.V3.Dataclips.NamingTest do
  @moduledoc """
  Naming a dataclip so it can be reused as input, with
  `PATCH /api/v3/dataclips/:id`.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:assign_bearer_for_api, :create_project_for_current_user]

  setup %{project: project} do
    %{dataclip: insert(:dataclip, project: project, type: :step_result)}
  end

  defp doc(dataclip, name),
    do: %{
      "data" => %{
        "type" => "dataclips",
        "id" => dataclip.id,
        "attributes" => %{"name" => name}
      }
    }

  describe "naming" do
    test "names a dataclip and records who did", %{
      conn: conn,
      dataclip: dataclip,
      user: user
    } do
      conn =
        patch(
          conn,
          ~p"/api/v3/dataclips/#{dataclip.id}",
          doc(dataclip, "patient-1")
        )

      assert %{"data" => %{"attributes" => %{"name" => "patient-1"}}} =
               json_response(conn, 200)

      assert Repo.get!(Dataclip, dataclip.id).name == "patient-1"

      assert Repo.get_by(Lightning.Auditing.Audit,
               item_id: dataclip.id,
               event: "label_created",
               actor_id: user.id
             )
    end

    test "null removes the name", %{conn: conn, dataclip: dataclip} do
      dataclip |> Ecto.Changeset.change(name: "old") |> Repo.update!()

      conn =
        patch(conn, ~p"/api/v3/dataclips/#{dataclip.id}", doc(dataclip, nil))

      assert %{"data" => %{"attributes" => %{"name" => nil}}} =
               json_response(conn, 200)
    end

    test "a name already used in the project is refused", %{
      conn: conn,
      dataclip: dataclip,
      project: project
    } do
      insert(:dataclip, project: project, name: "taken")

      conn
      |> patch(~p"/api/v3/dataclips/#{dataclip.id}", doc(dataclip, "taken"))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "taken",
          "detail" => "has already been taken"
        }
      ])
    end

    @tag role: :viewer
    test "a viewer may not name a dataclip", %{conn: conn, dataclip: dataclip} do
      conn
      |> patch(~p"/api/v3/dataclips/#{dataclip.id}", doc(dataclip, "x"))
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "retention" do
    test "a named dataclip is kept when retention erases the others", %{
      project: project
    } do
      project =
        project
        |> Ecto.Changeset.change(dataclip_retention_period: 1)
        |> Repo.update!()

      old =
        DateTime.add(DateTime.utc_now(), -3, :day) |> DateTime.truncate(:second)

      named =
        insert(:dataclip, project: project, name: "keep", inserted_at: old)

      unnamed = insert(:dataclip, project: project, inserted_at: old)

      Lightning.Projects.perform(%Oban.Job{
        args: %{"project_id" => project.id, "type" => "data_retention"}
      })

      assert is_nil(Repo.get!(Dataclip, named.id).wiped_at)
      refute is_nil(Repo.get!(Dataclip, unnamed.id).wiped_at)
    end
  end
end
