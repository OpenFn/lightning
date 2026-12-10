defmodule LightningWeb.API.Sandboxes.CreatingTest do
  use LightningWeb.ConnCase, async: true

  import Ecto.Query
  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Channels.Channel
  alias Lightning.Collections
  alias Lightning.Projects
  alias Lightning.Repo
  alias Lightning.Workflows.Trigger

  setup %{conn: conn} do
    owner = insert(:user)
    editor = insert(:user)
    viewer = insert(:user)

    parent =
      insert(:project,
        project_users: [
          %{user_id: owner.id, role: :owner},
          %{user_id: editor.id, role: :editor},
          %{user_id: viewer.id, role: :viewer}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     editor: editor,
     viewer: viewer,
     parent: parent}
  end

  describe "creating a sandbox" do
    test "copies the parent, with triggers off and collections empty", %{
      conn: conn,
      editor: editor,
      owner: owner,
      viewer: viewer,
      parent: parent
    } do
      workflow = insert(:workflow, project: parent, name: "intake")

      insert(:trigger, workflow: workflow, type: :webhook, enabled: true)

      %{credential: credential} =
        insert(:project_credential, project: parent)

      collection = insert(:collection, project: parent, name: "cases")
      Collections.put(collection, "k", "v")

      Repo.insert!(%Channel{
        project_id: parent.id,
        name: "to-dhis2",
        destination_url: "https://example.com/api"
      })

      named =
        insert(:dataclip,
          project: parent,
          name: "sample",
          type: :saved_input,
          body: %{"a" => 1}
        )

      id = Ecto.UUID.generate()

      conn =
        conn
        |> assign_bearer(editor)
        |> put(~p"/api/projects/#{parent}/sandboxes/#{id}", %{
          "name" => "staging",
          "color" => "#336699",
          "env" => "staging",
          "dataclip_ids" => [named.id]
        })

      body = json_response(conn, 201)

      assert get_resp_header(conn, "location") == ["/api/projects/#{id}"]
      assert body["data"]["id"] == id
      assert body["data"]["attributes"]["name"] == "staging"
      assert body["data"]["attributes"]["env"] == "staging"

      assert Enum.sort_by(body["data"]["attributes"]["members"], & &1["email"]) ==
               Enum.sort_by(
                 [
                   %{"email" => editor.email, "role" => "owner"},
                   %{"email" => owner.email, "role" => "admin"},
                   %{"email" => viewer.email, "role" => "viewer"}
                 ],
                 & &1["email"]
               )

      sandbox =
        Projects.get_project!(id)
        |> Repo.preload([
          :project_credentials,
          workflows: [:triggers]
        ])

      assert sandbox.parent_id == parent.id
      assert sandbox.color == "#336699"

      assert [%{name: "intake", triggers: [%Trigger{enabled: false}]}] =
               sandbox.workflows

      assert [%{credential_id: credential_id}] = sandbox.project_credentials
      assert credential_id == credential.id

      assert [%{name: "to-dhis2", destination_url: "https://example.com/api"}] =
               Repo.all(from c in Channel, where: c.project_id == ^id)

      assert [sandbox_collection] =
               Collections.list_project_collections(sandbox)

      assert sandbox_collection.name == "cases"

      assert Collections.get_all(sandbox_collection, %{limit: 10})
             |> Enum.to_list() == []

      assert [%{name: "sample", type: :saved_input}] =
               Repo.all(
                 from d in Lightning.Invocation.Dataclip,
                   where: d.project_id == ^id
               )
    end

    test "sending the same request again answers 200 and changes nothing", %{
      conn: conn,
      editor: editor,
      parent: parent
    } do
      id = Ecto.UUID.generate()
      body = %{"name" => "staging"}
      conn = assign_bearer(conn, editor)

      put(conn, ~p"/api/projects/#{parent}/sandboxes/#{id}", body)
      |> json_response(201)

      again =
        put(conn, ~p"/api/projects/#{parent}/sandboxes/#{id}", %{
          "name" => "renamed"
        })
        |> json_response(200)

      assert again["data"]["attributes"]["name"] == "staging"
      assert length(Projects.list_sandboxes(parent.id)) == 1
    end

    test "refuses a parent already at the instance's nesting depth", %{
      conn: conn,
      editor: editor,
      parent: parent
    } do
      deepest =
        Enum.reduce(1..Lightning.Config.max_sandbox_nesting_depth(), parent, fn
          _level, above ->
            insert(:project,
              parent: above,
              project_users: [%{user_id: editor.id, role: :editor}]
            )
        end)

      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{deepest}/sandboxes/#{Ecto.UUID.generate()}", %{
        "name" => "too-deep"
      })
      |> assert_problem(422, :invalid, [
        %{
          "path" => "project_id",
          "code" => "not_allowed",
          "detail" => "is at the instance's deepest sandbox nesting"
        }
      ])
    end

    test "refuses a name a sibling already has", %{
      conn: conn,
      editor: editor,
      parent: parent
    } do
      insert(:project, parent: parent, name: "staging")

      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{parent}/sandboxes/#{Ecto.UUID.generate()}", %{
        "name" => "staging",
        "color" => "blue"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/color",
          "code" => "format",
          "detail" => "is not a hex colour such as #336699"
        }
      ])

      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{parent}/sandboxes/#{Ecto.UUID.generate()}", %{
        "name" => "staging"
      })
      |> assert_problem(422, :invalid, :any)
    end

    test "an id held by another project is 409 id_taken", %{
      conn: conn,
      editor: editor,
      parent: parent
    } do
      elsewhere = insert(:project)

      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{parent}/sandboxes/#{elsewhere.id}", %{
        "name" => "staging"
      })
      |> assert_problem(409, :id_taken, [])
    end
  end

  describe "who may create one" do
    test "a viewer, a non-member and a token for a missing project are refused alike",
         %{conn: conn, viewer: viewer, parent: parent} do
      stranger = insert(:user)

      for {user, project_id} <- [
            {viewer, parent.id},
            {stranger, parent.id},
            {stranger, Ecto.UUID.generate()},
            {stranger, "not-a-uuid"}
          ] do
        conn
        |> assign_bearer(user)
        |> put(
          "/api/projects/#{project_id}/sandboxes/#{Ecto.UUID.generate()}",
          %{
            "name" => "staging"
          }
        )
        |> assert_problem(403, :forbidden, [])
      end
    end

    test "a parent scheduled for deletion is 409", %{
      conn: conn,
      editor: editor,
      parent: parent
    } do
      {:ok, _} = Projects.schedule_project_deletion(parent)

      conn
      |> assign_bearer(editor)
      |> put(~p"/api/projects/#{parent}/sandboxes/#{Ecto.UUID.generate()}", %{
        "name" => "staging"
      })
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a malformed sandbox id is 400 to an editor", %{
      conn: conn,
      editor: editor,
      parent: parent
    } do
      conn
      |> assign_bearer(editor)
      |> put("/api/projects/#{parent.id}/sandboxes/nope", %{"name" => "x"})
      |> assert_problem(400, :invalid_parameter, [
        %{"path" => "id", "code" => "type", "detail" => "is not a UUID"}
      ])
    end
  end
end
