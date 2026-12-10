defmodule LightningWeb.API.WorkflowStories.WebhookAuthMethodsTest do
  @moduledoc """
  WORKFLOW-19 and -20: managing a project's webhook auth methods and
  attaching them to a webhook trigger.
  """
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.WorkflowStoriesHelpers

  alias Lightning.Repo
  alias Lightning.Workflows.WebhookAuthMethod

  setup do
    project = insert(:project)
    %{project: project, admin: member(project, :admin)}
  end

  defp put_method(conn, user, project, id, body),
    do:
      conn
      |> as(user)
      |> put(
        ~p"/api/projects/#{project.id}/webhook_auth_methods/#{id}",
        Jason.encode!(body)
      )

  describe "creating and replacing" do
    test "an admin creates an API key method and sees the key once", %{
      conn: conn,
      project: project,
      admin: admin
    } do
      id = Ecto.UUID.generate()

      assert %{"data" => %{"id" => ^id, "attributes" => attributes}} =
               conn
               |> put_method(admin, project, id, %{
                 name: "partner",
                 auth_type: "api"
               })
               |> json_response(201)

      assert %{"auth_type" => "api", "api_key" => key, "triggers" => []} =
               attributes

      assert String.length(key) == 64
      assert attributes["api_key_last_characters"] == String.slice(key, -5, 5)

      assert %{"data" => %{"attributes" => read}} =
               build_conn()
               |> as(admin)
               |> get(~p"/api/projects/#{project.id}/webhook_auth_methods/#{id}")
               |> json_response(200)

      refute Map.has_key?(read, "api_key")
    end

    test "an admin creates basic auth, then renames it and changes its password",
         %{conn: conn, project: project, admin: admin} do
      id = Ecto.UUID.generate()

      assert %{"data" => %{"attributes" => %{"username" => "partner"}}} =
               conn
               |> put_method(admin, project, id, %{
                 name: "basic",
                 auth_type: "basic",
                 username: "partner",
                 password: "secret-password"
               })
               |> json_response(201)

      assert %{"data" => %{"attributes" => %{"name" => "renamed"}}} =
               build_conn()
               |> put_method(admin, project, id, %{
                 name: "renamed",
                 password: "another-secret"
               })
               |> json_response(200)

      assert %WebhookAuthMethod{name: "renamed", password: "another-secret"} =
               Repo.get(WebhookAuthMethod, id)
    end

    test "a taken name is refused", %{conn: conn, project: project, admin: admin} do
      insert(:webhook_auth_method, project: project, name: "dup")

      assert %{
               "code" => "invalid",
               "errors" => [%{"pointer" => "#/name", "code" => "taken"}]
             } =
               conn
               |> put_method(admin, project, Ecto.UUID.generate(), %{
                 name: "dup",
                 auth_type: "api"
               })
               |> json_response(422)
    end

    test "an editor is refused", %{conn: conn, project: project} do
      editor = member(project, :editor)

      conn
      |> put_method(editor, project, Ecto.UUID.generate(), %{
        name: "x",
        auth_type: "api"
      })
      |> assert_problem(403, :forbidden, [])
    end

    test "in a sandbox it is refused; methods are managed on the parent", %{
      conn: conn,
      project: project
    } do
      sandbox = insert(:project, parent: project)
      admin = member(sandbox, :admin)

      conn
      |> put_method(admin, sandbox, Ecto.UUID.generate(), %{
        name: "x",
        auth_type: "api"
      })
      |> assert_problem(403, :forbidden, [])
    end
  end

  describe "listing" do
    test "any member lists; a sandbox lists its parent's methods", %{
      conn: conn,
      project: project
    } do
      method = insert(:webhook_auth_method, project: project, name: "shared")
      sandbox = insert(:project, parent: project)

      for {target, user} <- [
            {project, member(project, :viewer)},
            {sandbox, member(sandbox, :viewer)}
          ] do
        assert %{"data" => [%{"id" => id}]} =
                 conn
                 |> as(user)
                 |> get(~p"/api/projects/#{target.id}/webhook_auth_methods")
                 |> json_response(200)

        assert id == method.id
      end
    end
  end

  describe "attaching to a trigger" do
    test "an admin attaches methods; webhook requests without credentials are then refused",
         %{
           conn: conn,
           project: project,
           admin: admin
         } do
      workflow = workflow_in(project)
      [trigger] = workflow.triggers

      method =
        insert(:webhook_auth_method,
          project: project,
          auth_type: :api,
          api_key: "k3y-value-0001"
        )

      body = %{
        triggers: [
          %{
            id: trigger.id,
            type: "webhook",
            enabled: true,
            webhook_auth_method_ids: [method.id]
          }
        ]
      }

      conn
      |> as(admin)
      |> patch(
        ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
        Jason.encode!(body)
      )
      |> json_response(200)

      assert [%{id: id}] =
               Lightning.WebhookAuthMethods.list_for_trigger(trigger)

      assert id == method.id

      assert build_conn()
             |> put_req_header("content-type", "application/json")
             |> post("/i/#{trigger.id}", "{}")
             |> response(401)
    end

    test "an editor may not attach methods", %{conn: conn, project: project} do
      workflow = workflow_in(project)
      [trigger] = workflow.triggers
      method = insert(:webhook_auth_method, project: project)

      body = %{
        triggers: [
          %{
            id: trigger.id,
            type: "webhook",
            enabled: true,
            webhook_auth_method_ids: [method.id]
          }
        ]
      }

      conn
      |> as(member(project, :editor))
      |> patch(
        ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
        Jason.encode!(body)
      )
      |> assert_problem(403, :forbidden, [])
    end

    test "another project's method is refused", %{
      conn: conn,
      project: project,
      admin: admin
    } do
      workflow = workflow_in(project)
      [trigger] = workflow.triggers
      foreign = insert(:webhook_auth_method)

      body = %{
        triggers: [
          %{
            id: trigger.id,
            type: "webhook",
            enabled: true,
            webhook_auth_method_ids: [foreign.id]
          }
        ]
      }

      conn
      |> as(admin)
      |> patch(
        ~p"/api/projects/#{project.id}/workflows/#{workflow.id}",
        Jason.encode!(body)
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

  describe "deleting" do
    test "removes it from every trigger using it", %{
      conn: conn,
      project: project,
      admin: admin
    } do
      workflow = workflow_in(project)
      [trigger] = workflow.triggers

      method =
        insert(:webhook_auth_method, project: project, triggers: [trigger])

      assert conn
             |> as(admin)
             |> delete(
               ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}"
             )
             |> response(204) == ""

      assert Lightning.WebhookAuthMethods.list_for_trigger(trigger) == []

      build_conn()
      |> as(admin)
      |> delete(
        ~p"/api/projects/#{project.id}/webhook_auth_methods/#{method.id}"
      )
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
