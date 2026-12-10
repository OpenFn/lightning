defmodule LightningWeb.API.Runs.NamingDataclipsTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiRunsHelpers

  alias Lightning.Invocation.Dataclip
  alias Lightning.Repo

  setup %{conn: conn} do
    conn = put_req_header(conn, "accept", "application/json")
    project = insert(:project)
    {editor, user} = as_role(conn, project, :editor)
    dataclip = insert(:dataclip, project: project, body: %{"n" => 1})

    %{
      conn: conn,
      editor: editor,
      user: user,
      project: project,
      dataclip: dataclip
    }
  end

  describe "naming a dataclip" do
    test "a name saves it and is answered with the dataclip", %{
      editor: editor,
      dataclip: dataclip,
      user: user
    } do
      conn =
        patch(editor, "/api/dataclips/#{dataclip.id}", %{"name" => "sample"})

      assert %{"name" => "sample", "body" => %{"data" => %{"n" => 1}}} =
               json_response(conn, 200)["data"]["attributes"]

      assert Repo.get!(Dataclip, dataclip.id).name == "sample"

      assert Repo.get_by!(Lightning.Auditing.Audit,
               item_id: dataclip.id,
               event: "label_created"
             ).actor_id == user.id
    end

    test "null removes the name", %{editor: editor, project: project} do
      named = insert(:dataclip, project: project, name: "old")

      assert editor
             |> patch("/api/dataclips/#{named.id}", %{"name" => nil})
             |> json_response(200)
             |> get_in(["data", "attributes", "name"]) == nil

      assert Repo.get!(Dataclip, named.id).name == nil
    end

    test "a name in use in the project, or a body without a name, is 422", %{
      editor: editor,
      project: project,
      dataclip: dataclip
    } do
      insert(:dataclip, project: project, name: "taken")

      for {body, entries} <- [
            {%{"name" => "taken"},
             [
               %{
                 "pointer" => "#/name",
                 "code" => "taken",
                 "detail" => "has already been taken"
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
            {%{"name" => 7},
             [
               %{
                 "pointer" => "#/name",
                 "code" => "type",
                 "detail" => "is invalid"
               }
             ]}
          ] do
        editor
        |> patch("/api/dataclips/#{dataclip.id}", body)
        |> assert_problem(422, :invalid, entries)
      end

      assert Repo.get!(Dataclip, dataclip.id).name == nil
    end

    test "a named dataclip is kept when retention wipes the project's other data",
         %{editor: editor, project: project} do
      old = DateTime.add(DateTime.utc_now(), -40, :day)
      named = insert(:dataclip, project: project, inserted_at: old)
      unnamed = insert(:dataclip, project: project, inserted_at: old)

      patch(editor, "/api/dataclips/#{named.id}", %{"name" => "keep"})

      project
      |> Ecto.Changeset.change(dataclip_retention_period: 7)
      |> Repo.update!()

      Lightning.Projects.perform(%Oban.Job{
        args: %{"project_id" => project.id, "type" => "data_retention"}
      })

      assert Repo.get!(Dataclip, named.id).wiped_at == nil
      refute Repo.get!(Dataclip, unnamed.id).wiped_at == nil
    end
  end

  describe "who may reach it" do
    test "viewers, strangers and the service account get the same 403 whether or not the dataclip exists",
         %{conn: conn, project: project, dataclip: dataclip} do
      for {_label, caller} <- refused_callers(conn, project),
          id <- [dataclip.id, Ecto.UUID.generate(), "nope"] do
        caller
        |> patch("/api/dataclips/#{id}", %{"name" => "x"})
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.get!(Dataclip, dataclip.id).name == nil
    end
  end
end
