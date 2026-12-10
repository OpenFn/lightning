defmodule LightningWeb.API.WebhookAuthMethodsTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import Lightning.Factories

  alias Lightning.Workflows.WebhookAuthMethod

  setup %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    [admin, editor, stranger] = insert_list(3, :user)

    project =
      insert(:project,
        project_users: [
          %{user: admin, role: :admin},
          %{user: editor, role: :editor}
        ]
      )

    sandbox =
      insert(:project,
        parent: project,
        project_users: [%{user: admin, role: :owner}]
      )

    %{
      project: project,
      sandbox: sandbox,
      admin: assign_bearer(conn, admin),
      editor: assign_bearer(conn, editor),
      stranger: assign_bearer(conn, stranger)
    }
  end

  defp method_path(project, id),
    do: ~p"/api/projects/#{project.id}/webhook_auth_methods/#{id}"

  describe "creating and replacing" do
    test "an admin creates an API key method; only the 201 carries the key",
         %{admin: conn, project: project} do
      id = Ecto.UUID.generate()

      conn1 =
        put(
          conn,
          method_path(project, id),
          Jason.encode!(%{name: "Partner", auth_type: "api"})
        )

      assert %{"data" => data} = json_response(conn1, 201)
      assert %{"id" => ^id, "name" => "Partner", "auth_type" => "api"} = data
      assert is_binary(data["api_key"]) and byte_size(data["api_key"]) > 20
      assert data["trigger_ids"] == []

      conn2 = get(conn, method_path(project, id))
      assert %{"data" => read} = json_response(conn2, 200)
      refute Map.has_key?(read, "api_key")
    end

    test "an admin creates a basic method, then renames it; its type, username and password can't change",
         %{admin: conn, project: project} do
      id = Ecto.UUID.generate()

      assert %{"data" => %{"username" => "user", "auth_type" => "basic"}} =
               conn
               |> put(
                 method_path(project, id),
                 Jason.encode!(%{
                   name: "Basic",
                   auth_type: "basic",
                   username: "user",
                   password: "password1"
                 })
               )
               |> json_response(201)

      assert %{"data" => %{"name" => "Renamed"}} =
               conn
               |> put(
                 method_path(project, id),
                 Jason.encode!(%{name: "Renamed"})
               )
               |> json_response(200)

      conn
      |> put(
        method_path(project, id),
        Jason.encode!(%{name: "x", auth_type: "api", password: "password2"})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/auth_type",
          "code" => "not_allowed",
          "detail" => "can't be changed"
        },
        %{
          "pointer" => "#/password",
          "code" => "not_allowed",
          "detail" => "can't be changed"
        }
      ])
    end

    test "a basic method needs a password of at least 8 characters",
         %{admin: conn, project: project} do
      conn
      |> put(
        method_path(project, Ecto.UUID.generate()),
        Jason.encode!(%{
          name: "Basic",
          auth_type: "basic",
          username: "u",
          password: "short"
        })
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/password",
          "code" => "too_short",
          "detail" => "should be at least 8 character(s)"
        }
      ])
    end

    test "an id another project's method holds is 409 id_taken",
         %{admin: conn, project: project} do
      other = insert(:webhook_auth_method, project: insert(:project))

      conn
      |> put(
        method_path(project, other.id),
        Jason.encode!(%{name: "x", auth_type: "api"})
      )
      |> assert_problem(409, :id_taken, [])
    end
  end

  describe "who may manage them" do
    test "an editor or stranger is refused; in a sandbox even its owner is refused",
         %{
           admin: admin,
           editor: editor,
           stranger: stranger,
           project: project,
           sandbox: sandbox
         } do
      method = insert(:webhook_auth_method, project: project)
      body = Jason.encode!(%{name: "x", auth_type: "api"})

      for conn <- [editor, stranger],
          id <- [method.id, Ecto.UUID.generate(), "nope"] do
        conn
        |> get(method_path(project, id))
        |> assert_problem(403, :forbidden, [])

        conn
        |> put(method_path(project, id), body)
        |> assert_problem(403, :forbidden, [])

        conn
        |> delete(method_path(project, id))
        |> assert_problem(403, :forbidden, [])
      end

      admin
      |> put(method_path(sandbox, Ecto.UUID.generate()), body)
      |> assert_problem(403, :forbidden, [])

      admin
      |> delete(method_path(sandbox, method.id))
      |> assert_problem(403, :forbidden, [])

      admin
      |> get(method_path(project, Ecto.UUID.generate()))
      |> assert_problem(404, :not_found, [])
    end

    test "any member lists them; a sandbox lists its parent's",
         %{editor: editor, admin: admin, project: project, sandbox: sandbox} do
      insert(:webhook_auth_method, project: project, name: "B")
      insert(:webhook_auth_method, project: project, name: "A")

      names = fn conn, project ->
        conn
        |> get(~p"/api/projects/#{project.id}/webhook_auth_methods")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["name"])
      end

      assert names.(editor, project) == ["A", "B"]
      assert names.(admin, sandbox) == ["A", "B"]
    end
  end

  describe "deleting" do
    test "deleting a method removes it from every trigger using it; deleting again is 409",
         %{admin: conn, project: project} do
      workflow = insert(:simple_workflow, project: project)
      [trigger] = Repo.preload(workflow, :triggers).triggers

      method =
        insert(:webhook_auth_method, project: project, triggers: [trigger])

      deleted = delete(conn, method_path(project, method.id))
      assert deleted.status == 204

      assert Repo.preload(trigger, :webhook_auth_methods, force: true).webhook_auth_methods ==
               []

      assert Repo.get!(WebhookAuthMethod, method.id).scheduled_deletion

      conn
      |> delete(method_path(project, method.id))
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end

  describe "adding auth to a webhook trigger" do
    test "an admin sets a trigger's methods with the workflow; an editor is refused",
         %{admin: admin, editor: editor, project: project} do
      workflow =
        insert(:simple_workflow, project: project)
        |> Repo.preload([:triggers])

      [trigger] = workflow.triggers
      method = insert(:webhook_auth_method, project: project)

      body =
        Jason.encode!(%{
          triggers: [
            %{
              id: trigger.id,
              type: "webhook",
              enabled: true,
              webhook_auth_method_ids: [method.id]
            }
          ]
        })

      editor
      |> patch(~p"/api/projects/#{project.id}/workflows/#{workflow.id}", body)
      |> assert_problem(403, :forbidden, [])

      conn =
        patch(
          admin,
          ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
          body
        )

      assert json_response(conn, 200)

      assert [%{id: method_id}] =
               Repo.preload(trigger, :webhook_auth_methods, force: true).webhook_auth_methods

      assert method_id == method.id

      assert %{"data" => %{"trigger_ids" => [trigger_id]}} =
               admin
               |> get(method_path(project, method.id))
               |> json_response(200)

      assert trigger_id == trigger.id
    end

    test "a method of another project is a not_found entry",
         %{admin: admin, project: project} do
      workflow =
        insert(:simple_workflow, project: project)
        |> Repo.preload([:triggers])

      [trigger] = workflow.triggers
      other = insert(:webhook_auth_method, project: insert(:project))

      admin
      |> patch(
        ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
        Jason.encode!(%{
          triggers: [
            %{
              id: trigger.id,
              type: "webhook",
              webhook_auth_method_ids: [other.id]
            }
          ]
        })
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/triggers/0/webhook_auth_method_ids",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        }
      ])
    end
  end
end
