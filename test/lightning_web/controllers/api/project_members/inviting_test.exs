defmodule LightningWeb.API.ProjectMembers.InvitingTest do
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectMembersHelpers
  import Swoosh.TestAssertions

  alias Lightning.Accounts

  setup %{conn: conn} do
    admin = insert(:user)

    project =
      insert(:project,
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

  @body %{
    "email" => "new.person@example.com",
    "first_name" => "New",
    "last_name" => "Person",
    "role" => "editor"
  }

  describe "inviting someone without an account" do
    test "creates their account, adds them, and emails a link to set a password",
         %{conn: conn, admin: admin, project: project} do
      conn = conn |> assign_bearer(admin) |> post_invitation(project.id, @body)

      user = Accounts.get_user_by_email("new.person@example.com")
      assert %{first_name: "New", last_name: "Person"} = user

      {:ok, member} = Lightning.Projects.get_project_member(project.id, user.id)
      assert member.role == :editor
      assert json_response(conn, 201) == member_document(project.id, member)

      assert_email_sent(fn email ->
        assert email.subject ==
                 "Join #{project.name} on OpenFn as a collaborator"

        assert email.text_body =~ "/users/reset_password/"
        assert email.text_body =~ "#{admin.first_name} has invited you"
      end)
    end

    test "the service account with projects:write may invite",
         %{conn: conn, project: project} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn |> post_invitation(project.id, @body) |> json_response(201)

      assert_email_sent(fn email ->
        assert email.text_body =~ "An administrator has invited you"
      end)
    end

    test "refuses a taken email, naming nothing about the account",
         %{conn: conn, admin: admin, project: project} do
      insert(:user, email: "taken@example.com")

      conn
      |> assign_bearer(admin)
      |> post_invitation(project.id, %{@body | "email" => "taken@example.com"})
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/email",
          "code" => "taken",
          "detail" => "has already been taken"
        }
      ])

      assert_no_email_sent()
    end

    test "refuses a body with every problem in one answer",
         %{conn: conn, admin: admin, project: project} do
      conn
      |> assign_bearer(admin)
      |> post_invitation(project.id, %{
        "email" => "no at sign",
        "role" => "owner",
        "password" => "x"
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/email",
          "code" => "format",
          "detail" => "must have the @ sign and no spaces"
        },
        %{
          "pointer" => "#/first_name",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{
          "pointer" => "#/last_name",
          "code" => "required",
          "detail" => "can't be blank"
        },
        %{
          "pointer" => "#/role",
          "code" => "one_owner",
          "detail" =>
            "a project has exactly one owner, and this route doesn't transfer ownership"
        },
        %{
          "pointer" => "#/password",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      assert Accounts.get_user_by_email("no at sign") == nil
    end

    test "an editor may not invite", %{conn: conn, project: project} do
      editor = insert(:user)
      insert(:project_user, project: project, user: editor, role: :editor)

      conn
      |> assign_bearer(editor)
      |> post_invitation(project.id, @body)
      |> assert_problem(403, :forbidden, [])

      assert Accounts.get_user_by_email(@body["email"]) == nil
    end
  end
end
