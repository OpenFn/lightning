defmodule LightningWeb.API.Sandboxes.CreatingAndListingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects
  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(project, user, role) do
    insert(:project_user, project: project, user: user, role: role)
    project
  end

  defp person(conn, user), do: assign_bearer(conn, user)

  describe "SANDBOX-01 PUT /api/projects/:project_id/sandboxes/:id" do
    setup %{conn: conn} do
      user = insert(:user)
      owner = insert(:user)

      parent =
        insert(:project,
          description: "the parent",
          history_retention_period: 30,
          project_users: [
            %{user_id: owner.id, role: :owner},
            %{user_id: user.id, role: :editor}
          ]
        )

      %{conn: person(conn, user), user: user, owner: owner, parent: parent}
    end

    test "an editor creates a sandbox that copies the parent and starts with triggers off",
         %{conn: conn, user: user, owner: owner, parent: parent} do
      workflow = insert(:simple_workflow, project: parent, name: "intake")
      Repo.update_all(Lightning.Workflows.Trigger, set: [enabled: true])
      credential = insert(:credential, user: owner)
      insert(:project_credential, project: parent, credential: credential)
      collection = insert(:collection, project: parent, name: "cases")
      insert(:collection_item, collection: collection, key: "a", value: "1")

      dataclip =
        insert(:dataclip,
          project: parent,
          type: :saved_input,
          name: "sample",
          body: %{"a" => 1}
        )

      id = Ecto.UUID.generate()

      body =
        conn
        |> put(~p"/api/projects/#{parent.id}/sandboxes/#{id}", %{
          name: "staging",
          color: "#336699",
          env: "staging",
          dataclip_ids: [dataclip.id]
        })
        |> json_response(201)

      assert %{"data" => %{"id" => ^id, "attributes" => attributes}} = body
      assert attributes["name"] == "staging"
      assert attributes["description"] == "the parent"
      assert attributes["env"] == "staging"

      assert Enum.sort_by(attributes["members"], & &1["email"]) ==
               Enum.sort_by(
                 [
                   %{"email" => user.email, "role" => "owner"},
                   %{"email" => owner.email, "role" => "admin"}
                 ],
                 & &1["email"]
               )

      sandbox =
        Projects.get_project!(id)
        |> Repo.preload([
          :collections,
          :project_credentials,
          workflows: [:triggers]
        ])

      assert sandbox.parent_id == parent.id
      assert sandbox.color == "#336699"
      assert sandbox.history_retention_period == 30
      assert [%{name: "intake"} = copied] = sandbox.workflows
      refute copied.id == workflow.id
      assert Enum.all?(copied.triggers, &(&1.enabled == false))

      assert [%{credential_id: credential_id}] = sandbox.project_credentials
      assert credential_id == credential.id

      assert [%{name: "cases"} = sandbox_collection] = sandbox.collections

      assert Repo.aggregate(
               Ecto.assoc(sandbox_collection, :items),
               :count
             ) == 0

      assert Repo.get_by(Lightning.Invocation.Dataclip,
               project_id: id,
               name: "sample"
             )
    end

    test "sending the same request again answers 200 with the sandbox unchanged",
         %{conn: conn, parent: parent} do
      id = Ecto.UUID.generate()
      path = ~p"/api/projects/#{parent.id}/sandboxes/#{id}"

      conn |> put(path, %{name: "staging"}) |> json_response(201)

      assert %{"data" => %{"id" => ^id}} =
               conn |> put(path, %{name: "other"}) |> json_response(200)

      assert Projects.get_project!(id).name == "staging"
    end

    test "an id held by another project is 409 id_taken", %{
      conn: conn,
      parent: parent
    } do
      other = insert(:project)

      assert %{"code" => "id_taken"} =
               conn
               |> put(~p"/api/projects/#{parent.id}/sandboxes/#{other.id}", %{
                 name: "staging"
               })
               |> json_response(409)
    end

    test "a name a sibling has is 422 with a taken entry", %{
      conn: conn,
      parent: parent
    } do
      insert(:project, parent: parent, name: "staging")

      assert %{
               "code" => "invalid",
               "errors" => [%{"pointer" => "#/name", "code" => "taken"}]
             } =
               conn
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "staging"}
               )
               |> json_response(422)
    end

    test "unknown keys and a missing name are refused together", %{
      conn: conn,
      parent: parent
    } do
      assert %{"code" => "invalid", "errors" => errors} =
               conn
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{bogus: 1}
               )
               |> json_response(422)

      assert Enum.sort(Enum.map(errors, &{&1["pointer"], &1["code"]})) == [
               {"#/bogus", "unknown_key"},
               {"#/name", "required"}
             ]
    end

    test "project.sandbox: refused beyond the instance's nesting depth", %{
      conn: conn,
      user: user,
      parent: parent
    } do
      Mox.stub(Lightning.MockConfig, :max_sandbox_nesting_depth, fn -> 1 end)

      child = insert(:project, parent: parent) |> member(user, :editor)

      assert %{
               "code" => "invalid",
               "errors" => [%{"path" => "project_id", "code" => "not_allowed"}]
             } =
               conn
               |> put(
                 ~p"/api/projects/#{child.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "deeper"}
               )
               |> json_response(422)
    end

    test "a viewer is refused 403", %{conn: conn} do
      viewer = insert(:user)
      parent = insert(:project) |> member(viewer, :viewer)

      assert %{"code" => "forbidden"} =
               conn
               |> person(viewer)
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "staging"}
               )
               |> json_response(403)
    end

    test "role.none: a non-member is refused 403, as for a missing project", %{
      conn: conn
    } do
      stranger = insert(:user)
      parent = insert(:project)

      for project_id <- [parent.id, Ecto.UUID.generate(), "not-a-uuid"] do
        assert %{"code" => "forbidden"} =
                 conn
                 |> person(stranger)
                 |> put(
                   "/api/projects/#{project_id}/sandboxes/#{Ecto.UUID.generate()}",
                   %{name: "staging"}
                 )
                 |> json_response(403)
      end
    end

    test "auth.mfa_missing: a member who hasn't set up MFA is refused 403", %{
      conn: conn
    } do
      user = insert(:user)
      parent = insert(:project, requires_mfa: true) |> member(user, :owner)

      assert %{"code" => "forbidden"} =
               conn
               |> person(user)
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "staging"}
               )
               |> json_response(403)
    end

    test "project.scheduled_for_deletion: answers 409", %{conn: conn} do
      user = insert(:user)

      parent =
        insert(:project, scheduled_deletion: DateTime.utc_now())
        |> member(user, :owner)

      assert %{"code" => "scheduled_for_deletion"} =
               conn
               |> person(user)
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "staging"}
               )
               |> json_response(409)
    end

    test "auth.missing_grant: a token without projects:write is 403 insufficient_scope",
         %{conn: conn, parent: parent} do
      {conn, _account} = with_service_account(conn, ["collections:write"])

      assert %{"code" => "insufficient_scope", "scope" => "projects:write"} =
               conn
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "staging"}
               )
               |> json_response(403)
    end

    test "the service account is refused 403: sandboxes need a person as actor",
         %{conn: conn, parent: parent} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      assert %{"code" => "forbidden"} =
               conn
               |> put(
                 ~p"/api/projects/#{parent.id}/sandboxes/#{Ecto.UUID.generate()}",
                 %{name: "staging"}
               )
               |> json_response(403)
    end
  end

  describe "SANDBOX-02 GET /api/projects/:project_id/sandboxes" do
    test "a viewer lists only the live direct sandboxes they collaborate on",
         %{conn: conn} do
      viewer = insert(:user)
      parent = insert(:project) |> member(viewer, :viewer)

      mine =
        insert(:project, parent: parent, name: "a-mine")
        |> member(viewer, :viewer)

      _not_mine = insert(:project, parent: parent, name: "b-not-mine")

      _scheduled =
        insert(:project,
          parent: parent,
          name: "c-scheduled",
          scheduled_deletion: DateTime.utc_now()
        )
        |> member(viewer, :admin)

      _grandchild =
        insert(:project, parent: mine, name: "d-deeper")
        |> member(viewer, :owner)

      assert %{"data" => [%{"id" => id}], "meta" => %{"total_entries" => 1}} =
               conn
               |> person(viewer)
               |> get(~p"/api/projects/#{parent.id}/sandboxes")
               |> json_response(200)

      assert id == mine.id
    end

    test "role.none and a missing project are both 403", %{conn: conn} do
      stranger = insert(:user)
      parent = insert(:project)

      for project_id <- [parent.id, Ecto.UUID.generate()] do
        assert %{"code" => "forbidden"} =
                 conn
                 |> person(stranger)
                 |> get("/api/projects/#{project_id}/sandboxes")
                 |> json_response(403)
      end
    end

    test "the service account lists every live sandbox", %{conn: conn} do
      parent = insert(:project)
      insert(:project, parent: parent, name: "one")
      insert(:project, parent: parent, name: "two")
      {conn, _account} = with_service_account(conn, ["projects:write"])

      assert %{"data" => [_, _]} =
               conn
               |> get(~p"/api/projects/#{parent.id}/sandboxes")
               |> json_response(200)
    end

    test "auth.missing_grant: a token without projects:write is 403", %{
      conn: conn
    } do
      parent = insert(:project)
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      assert %{"code" => "insufficient_scope"} =
               conn
               |> get(~p"/api/projects/#{parent.id}/sandboxes")
               |> json_response(403)
    end
  end
end
