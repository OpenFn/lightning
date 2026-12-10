defmodule LightningWeb.API.V3.Memberships.RemovingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Repo

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp member(project, role) do
    user = insert(:user)
    pu = insert(:project_user, project: project, user: user, role: role)
    {user, pu}
  end

  defp remove(conn, user, project, id),
    do:
      conn
      |> with_pat(user)
      |> delete(~p"/api/v3/projects/#{project}/memberships/#{id}")

  test "an admin removes an editor, and the editor's credentials are unlinked",
       %{conn: conn} do
    project = insert(:project)
    member(project, :owner)
    {admin, _} = member(project, :admin)
    {editor, editor_pu} = member(project, :editor)

    credential =
      insert(:credential,
        user: editor,
        project_credentials: [%{project: project}]
      )

    conn = remove(conn, admin, project, editor_pu.id)

    assert response(conn, 204) == ""
    refute Repo.reload(editor_pu)

    assert Repo.preload(credential, :project_credentials, force: true).project_credentials ==
             []
  end

  test "the owner, an admin themselves and a parent admin in a sandbox can't be removed",
       %{conn: conn} do
    parent = insert(:project)
    sandbox = insert(:project, parent: parent)
    {owner, owner_pu} = member(sandbox, :owner)
    {admin, admin_pu} = member(sandbox, :admin)

    parent_admin = insert(:user)
    insert(:project_user, project: parent, user: parent_admin, role: :admin)

    parent_admin_pu =
      insert(:project_user, project: sandbox, user: parent_admin, role: :editor)

    for {caller, pu} <- [
          {admin, owner_pu},
          {admin, admin_pu},
          {owner, parent_admin_pu}
        ] do
      conn = remove(conn, caller, sandbox, pu.id)
      assert_problem(conn, 409, :not_removable, [])
      assert Repo.reload(pu)
    end
  end

  describe "who may reach it" do
    test "an editor, a viewer and a non-member get 403 for an existing, unknown or malformed id",
         %{conn: conn} do
      project = insert(:project)
      {_viewer, target} = member(project, :viewer)

      callers =
        [elem(member(project, :editor), 0), elem(member(project, :viewer), 0)] ++
          [insert(:user)]

      for user <- callers, id <- [target.id, Ecto.UUID.generate(), "nope"] do
        conn = remove(conn, user, project, id)
        assert_problem(conn, 403, :forbidden, [])
      end

      assert Repo.reload(target)
    end

    test "an admin gets 404 for an unknown id or a membership of another project",
         %{conn: conn} do
      project = insert(:project)
      {admin, _} = member(project, :admin)
      {_other, elsewhere} = member(insert(:project), :viewer)

      for id <- [Ecto.UUID.generate(), elsewhere.id] do
        conn = remove(conn, admin, project, id)
        assert_problem(conn, 404, :not_found, [])
      end
    end

    test "the service account is refused", %{conn: conn} do
      project = insert(:project)
      {_viewer, target} = member(project, :viewer)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn =
        delete(conn, ~p"/api/v3/projects/#{project}/memberships/#{target.id}")

      assert_problem(conn, 403, :forbidden, [])
      assert Repo.reload(target)
    end
  end
end
