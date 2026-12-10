defmodule LightningWeb.API.ProjectMembers.InvitingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.ApiMembersHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.API.ProblemHelpers
  import Swoosh.TestAssertions

  setup %{conn: conn} do
    admin = insert(:user, first_name: "Ada")

    project =
      insert(:project,
        name: "malaria",
        project_users: [
          %{user: insert(:user), role: :owner},
          %{user: admin, role: :admin}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     admin: admin,
     project: project}
  end

  @invitee %{
    "email" => "grace@example.com",
    "first_name" => "Grace",
    "last_name" => "Hopper",
    "role" => "editor"
  }

  describe "inviting someone new" do
    test "an admin invites: the account is created and added at once, answering 201 with the member, and the invitee is emailed a link to set a password",
         %{conn: conn, admin: admin, project: project} do
      conn =
        conn
        |> with_pat(admin)
        |> post_invitation(project.id, @invitee)

      user = Lightning.Accounts.get_user_by_email("grace@example.com")
      assert %{first_name: "Grace", last_name: "Hopper"} = user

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

      assert_email_sent(fn email ->
        assert email.to == [{"", "grace@example.com"}] or
                 email.to == [{"Grace Hopper", "grace@example.com"}]

        assert email.subject == "Join malaria on OpenFn as a collaborator"
        assert email.text_body =~ "Ada has invited you"
        assert email.text_body =~ "/users/reset_password/"
      end)
    end

    test "the service account invites, and the email names no inviter",
         %{conn: conn, project: project} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn
      |> post_invitation(project.id, @invitee)
      |> json_response(201)

      assert_email_sent(fn email ->
        assert email.text_body =~ "An administrator has invited you"
      end)
    end

    test "an email that already has an account is a 422 taken entry naming nothing about the account",
         %{conn: conn, admin: admin, project: project} do
      insert(:user, email: "grace@example.com")

      conn
      |> with_pat(admin)
      |> post_invitation(project.id, @invitee)
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/email",
          "code" => "taken",
          "detail" => "has already been taken"
        }
      ])

      assert Lightning.Projects.get_project_users!(project.id) |> length() == 2
    end

    test "refuses missing fields, an owner role and unknown keys together",
         %{conn: conn, admin: admin, project: project} do
      body =
        conn
        |> with_pat(admin)
        |> post_invitation(project.id, %{
          "email" => "x@example.com",
          "role" => "owner",
          "shoe_size" => 9
        })
        |> assert_problem(422, :invalid)

      assert body["errors"]
             |> Enum.map(&{&1["pointer"], &1["code"]})
             |> Enum.sort() == [
               {"#/first_name", "required"},
               {"#/last_name", "required"},
               {"#/role", "one_owner"},
               {"#/shoe_size", "unknown_key"}
             ]

      refute Lightning.Accounts.get_user_by_email("x@example.com")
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

      conn
      |> with_pat(admin)
      |> post_invitation(project.id, @invitee)
      |> assert_problem(402, :exceeds_limit)

      refute Lightning.Accounts.get_user_by_email("grace@example.com")
    end
  end

  describe "who may invite" do
    test "an editor, a viewer, a stranger, a superuser and a member short of MFA are refused 403",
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

      for {caller, project_id} <- [
            {editor, project.id},
            {viewer, project.id},
            {insert(:user), project.id},
            {insert(:user), Ecto.UUID.generate()},
            {insert(:user), "not-a-uuid"},
            {insert(:user, role: :superuser), project.id},
            {short_of_mfa, mfa_project.id}
          ] do
        conn
        |> with_pat(caller)
        |> post_invitation(project_id, @invitee)
        |> assert_problem(403, :forbidden, [])
      end

      refute Lightning.Accounts.get_user_by_email("grace@example.com")
    end

    test "a project scheduled for deletion is 409 to its admin", %{conn: conn} do
      admin = insert(:user)
      project = scheduled_project([%{user: admin, role: :admin}])

      conn
      |> with_pat(admin)
      |> post_invitation(project.id, @invitee)
      |> assert_problem(409, :scheduled_for_deletion, [])
    end
  end
end
