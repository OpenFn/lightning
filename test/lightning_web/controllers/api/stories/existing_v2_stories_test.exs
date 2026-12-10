defmodule LightningWeb.API.Stories.ExistingV2StoriesTest do
  @moduledoc """
  The stories whose routes v2 already has: each scenario the feature map
  lists, asserted against the route that serves it.
  """
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiCredentialsHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Collections.Collection
  alias Lightning.Credentials.Credential
  alias Lightning.Projects.Project
  alias Lightning.Repo

  describe "CREDENTIAL-07 credential owner can edit a credential" do
    setup do
      owner = insert(:user)
      project = insert(:project, project_users: [%{user: owner, role: :owner}])
      credential = existing_credential(owner, project)

      body =
        credential_body(%{
          "name" => "Renamed",
          "project_credentials" => links([project.id])
        })

      %{owner: owner, project: project, credential: credential, body: body}
    end

    test "the owner edits it", %{
      conn: conn,
      owner: owner,
      credential: credential,
      body: body
    } do
      assert %{"credential" => %{"name" => "Renamed"}} =
               conn
               |> with_pat(owner)
               |> put_credential(credential.id, body)
               |> json_response(200)

      assert Repo.get!(Credential, credential.id).name == "Renamed"
    end

    test "a superuser who doesn't own it is refused", %{
      conn: conn,
      credential: credential,
      body: body
    } do
      superuser = insert(:user, role: :superuser)

      conn
      |> with_pat(superuser)
      |> put_credential(credential.id, body)
      |> assert_problem(403, :forbidden)

      assert Repo.get!(Credential, credential.id).name == "Acme DHIS2"
    end

    test "the service account is allowed", %{
      conn: conn,
      owner: owner,
      credential: credential,
      body: body
    } do
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      assert %{"credential" => %{"name" => "Renamed"}} =
               conn
               |> put_credential(
                 credential.id,
                 Map.put(body, "owner", owner.email)
               )
               |> json_response(200)
    end

    test "a credential scheduled for deletion is refused", %{
      conn: conn,
      owner: owner,
      credential: credential,
      body: body
    } do
      scheduled_for_deletion(credential)

      conn
      |> with_pat(owner)
      |> put_credential(credential.id, body)
      |> assert_problem(409, :scheduled_for_deletion)
    end

    test "a token without credentials:write is refused", %{
      conn: conn,
      credential: credential,
      body: body
    } do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put_credential(credential.id, body)
      |> assert_problem(403, :insufficient_scope)
    end
  end

  describe "COLLECTION-05 admin can rename a collection" do
    setup do
      admin = insert(:user)
      editor = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      collection = insert(:collection, project: project, name: "patients")
      %{admin: admin, editor: editor, project: project, collection: collection}
    end

    defp rename(conn, user, project, collection, name),
      do:
        conn
        |> assign_bearer(user)
        |> put_req_header("content-type", "application/json")
        |> put(
          ~p"/api/projects/#{project.id}/collections/#{collection.id}",
          Jason.encode!(%{name: name})
        )

    test "an admin renames it", %{
      conn: conn,
      admin: admin,
      project: project,
      collection: collection
    } do
      assert %{"data" => %{"name" => "clients"}} =
               conn
               |> rename(admin, project, collection, "clients")
               |> json_response(200)

      assert Repo.get!(Collection, collection.id).name == "clients"
    end

    test "an editor is refused", %{
      conn: conn,
      editor: editor,
      project: project,
      collection: collection
    } do
      conn
      |> rename(editor, project, collection, "clients")
      |> assert_problem(403, :forbidden)
    end

    test "a non-collaborator is refused", %{
      conn: conn,
      project: project,
      collection: collection
    } do
      conn
      |> rename(insert(:user), project, collection, "clients")
      |> assert_problem(403, :forbidden)
    end

    test "on a project scheduled for deletion it is refused",
         %{conn: conn, admin: admin, project: project, collection: collection} do
      project
      |> Ecto.Changeset.change(
        scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
      )
      |> Repo.update!()

      conn
      |> rename(admin, project, collection, "clients")
      |> assert_problem(409, :scheduled_for_deletion)
    end
  end

  describe "PROJECT-03 admin can edit a project's name and description" do
    setup do
      admin = insert(:user)
      editor = insert(:user)

      project =
        insert(:project,
          name: "intake",
          description: "old",
          project_users: [
            %{user: admin, role: :admin},
            %{user: editor, role: :editor}
          ]
        )

      %{admin: admin, editor: editor, project: project}
    end

    defp edit(conn, user, project, attrs),
      do:
        conn
        |> assign_bearer(user)
        |> put_req_header("content-type", "application/json")
        |> put(
          ~p"/api/v3/projects/#{project.id}",
          Jason.encode!(%{data: %{type: "projects", attributes: attrs}})
        )

    test "an admin edits the name and description", %{
      conn: conn,
      admin: admin,
      project: project
    } do
      assert %{
               "data" => %{
                 "attributes" => %{"name" => "intake-2", "description" => "new"}
               }
             } =
               conn
               |> edit(admin, project, %{name: "intake-2", description: "new"})
               |> json_response(200)
    end

    test "an editor is refused", %{conn: conn, editor: editor, project: project} do
      conn
      |> edit(editor, project, %{name: "x"})
      |> assert_problem(403, :forbidden)

      assert Repo.get!(Project, project.id).name == "intake"
    end

    test "a sandbox's changes stay with it; a merge does not carry them",
         %{conn: conn, admin: admin, project: project} do
      sandbox =
        insert(:project,
          parent: project,
          name: "intake-sandbox",
          project_users: [%{user: admin, role: :admin}]
        )

      assert conn
             |> edit(admin, sandbox, %{
               name: "sandbox-renamed",
               description: "sandbox only"
             })
             |> json_response(200)

      assert Repo.get!(Project, project.id).name == "intake"

      {:ok, _target} =
        Lightning.Projects.Sandboxes.merge(
          Repo.get!(Project, sandbox.id),
          Repo.get!(Project, project.id),
          admin
        )

      assert %{name: "intake", description: "old"} =
               Repo.get!(Project, project.id)
    end
  end
end
