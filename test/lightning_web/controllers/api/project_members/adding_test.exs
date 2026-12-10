defmodule LightningWeb.API.ProjectMembers.AddingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.ApiMembersHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.API.ProblemHelpers

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        project_users: [
          %{user: owner, role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     admin: admin,
     project: project}
  end

  describe "adding an existing user" do
    test "an admin adds a user, answers 201 with the member, and the user is emailed",
         %{conn: conn, admin: admin, project: project} do
      user = insert(:user)

      Oban.Testing.with_testing_mode(:manual, fn ->
        conn =
          conn
          |> with_pat(admin)
          |> put_member(project.id, user.id, %{"role" => "editor"})

        row =
          Lightning.Repo.get_by!(Lightning.Projects.ProjectUser,
            project_id: project.id,
            user_id: user.id
          )

        assert json_response(conn, 201) == %{
                 "data" => member_resource(row, user),
                 "included" => []
               }

        assert row.role == :editor

        assert [
                 %{
                   args: %{"type" => "project_addition", "project_user_id" => id}
                 }
               ] =
                 Oban.Testing.all_enqueued(Lightning.Repo,
                   worker: Lightning.Accounts.UserNotifier
                 )

        assert id == row.id
      end)
    end

    test "with notify false, nobody is emailed", %{
      conn: conn,
      owner: owner,
      project: project
    } do
      user = insert(:user)

      Oban.Testing.with_testing_mode(:manual, fn ->
        conn
        |> with_pat(owner)
        |> put_member(project.id, user.id, %{
          "role" => "viewer",
          "notify" => false
        })
        |> json_response(201)

        assert Oban.Testing.all_enqueued(Lightning.Repo,
                 worker: Lightning.Accounts.UserNotifier
               ) == []
      end)

      assert role_of(project.id, user.id) == :viewer
    end

    test "the service account with projects:write adds a user", %{
      conn: conn,
      project: project
    } do
      user = insert(:user)
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> put_member(project.id, user.id, %{"role" => "admin"})
      |> json_response(201)

      assert role_of(project.id, user.id) == :admin
    end

    test "can't add anyone as owner", %{
      conn: conn,
      admin: admin,
      project: project
    } do
      user = insert(:user)

      conn
      |> with_pat(admin)
      |> put_member(project.id, user.id, %{"role" => "owner"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/role",
          "code" => "one_owner",
          "detail" => "can't be owner: a project has exactly one"
        }
      ])

      assert role_of(project.id, user.id) == nil
    end

    test "refuses a body without a role, with an unknown role, or with unknown keys",
         %{conn: conn, admin: admin, project: project} do
      user = insert(:user)

      for {body, entries} <- [
            {%{},
             [
               %{
                 "pointer" => "#/role",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{"role" => "boss"},
             [
               %{
                 "pointer" => "#/role",
                 "code" => "not_allowed",
                 "detail" => "must be one of admin, editor or viewer"
               }
             ]},
            {%{"role" => "viewer", "colour" => "red"},
             [%{"pointer" => "#/colour", "code" => "unknown_key"}]}
          ] do
        body_back =
          conn
          |> with_pat(admin)
          |> put_member(project.id, user.id, body)
          |> assert_problem(422, :invalid)

        assert Enum.map(
                 body_back["errors"],
                 &Map.take(&1, Map.keys(hd(entries)))
               ) ==
                 entries
      end

      assert role_of(project.id, user.id) == nil
    end

    test "a user that doesn't exist is 404, and an id that isn't a UUID is 400",
         %{conn: conn, admin: admin, project: project} do
      conn
      |> with_pat(admin)
      |> put_member(project.id, Ecto.UUID.generate(), %{"role" => "viewer"})
      |> assert_problem(404, :not_found, [])

      conn
      |> with_pat(admin)
      |> put_member(project.id, "not-a-uuid", %{"role" => "viewer"})
      |> assert_problem(400, :invalid_parameter)
    end

    test "is refused 402 when the plan has no seat for a new member",
         %{conn: conn, admin: admin, project: project} do
      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
        %{type: :new_user}, _context ->
          {:error, :too_many_users,
           %Lightning.Extensions.Message{text: "No more seats"}}

        _action, _context ->
          {:error, :some_other_reason,
           %Lightning.Extensions.Message{text: "unexpected"}}
      end)

      user = insert(:user)

      conn
      |> with_pat(admin)
      |> put_member(project.id, user.id, %{"role" => "viewer"})
      |> assert_problem(402, :exceeds_limit)

      assert role_of(project.id, user.id) == nil
    end
  end

  describe "who may add" do
    test "an editor, a viewer, a stranger and a member short of MFA are refused 403",
         %{conn: conn, project: project} do
      editor = insert(:user)
      viewer = insert(:user)
      short_of_mfa = insert(:user)

      insert(:project_user, project: project, user: editor, role: :editor)
      insert(:project_user, project: project, user: viewer, role: :viewer)

      mfa_project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: short_of_mfa, role: :admin}]
        )

      user = insert(:user)

      for {caller, project_id} <- [
            {editor, project.id},
            {viewer, project.id},
            {insert(:user), project.id},
            {short_of_mfa, mfa_project.id}
          ],
          user_id <- [user.id, Ecto.UUID.generate(), "not-a-uuid"] do
        conn
        |> with_pat(caller)
        |> put_member(project_id, user_id, %{"role" => "viewer"})
        |> assert_problem(403, :forbidden, [])
      end

      assert role_of(project.id, user.id) == nil
    end

    test "a superuser who isn't an admin may change roles but not add a user: 403",
         %{conn: conn, project: project} do
      user = insert(:user)

      conn
      |> with_pat(insert(:user, role: :superuser))
      |> put_member(project.id, user.id, %{"role" => "viewer"})
      |> assert_problem(403, :forbidden, [])

      assert role_of(project.id, user.id) == nil
    end

    test "a project scheduled for deletion is 409 to its admin", %{conn: conn} do
      admin = insert(:user)
      project = scheduled_project([%{user: admin, role: :admin}])

      conn
      |> with_pat(admin)
      |> put_member(project.id, insert(:user).id, %{"role" => "viewer"})
      |> assert_problem(409, :scheduled_for_deletion, [])
    end

    test "a token without projects:write is refused 403 insufficient_scope",
         %{conn: conn, project: project} do
      {conn, _account} = with_service_account(conn, ["credentials:write"])

      conn
      |> put_member(project.id, insert(:user).id, %{"role" => "viewer"})
      |> assert_problem(403, :insufficient_scope)
    end
  end
end
