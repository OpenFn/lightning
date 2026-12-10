defmodule LightningWeb.API.ProjectMembers.InvitingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Swoosh.TestAssertions

  alias Lightning.Accounts
  alias Lightning.Projects

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  defp invite(conn, project_id, body),
    do: post(conn, "/api/projects/#{project_id}/invitations", body)

  defp invitation(overrides \\ %{}) do
    Map.merge(
      %{
        "email" => "new.person@example.com",
        "first_name" => "New",
        "last_name" => "Person",
        "role" => "editor"
      },
      overrides
    )
  end

  defp project_with(user, role) do
    owners =
      if role == :owner, do: [], else: [%{user: build(:user), role: :owner}]

    insert(:project,
      name: "malaria",
      project_users: [%{user: user, role: role} | owners]
    )
  end

  describe "inviting someone new" do
    test "an owner or admin creates the account, adds it at once and emails a link to set a password",
         %{conn: conn} do
      for {role, n} <- [owner: 1, admin: 2] do
        actor = insert(:user, first_name: "Ada")
        project = project_with(actor, role)
        email = "invitee#{n}@example.com"

        body =
          conn
          |> with_pat(actor)
          |> invite(project.id, invitation(%{"email" => email}))
          |> json_response(201)

        user = Accounts.get_user_by_email(email)
        assert user

        assert body["data"] == %{
                 "type" => "project_members",
                 "id" => user.id,
                 "attributes" => %{
                   "email" => email,
                   "first_name" => "New",
                   "last_name" => "Person",
                   "role" => "editor",
                   "failure_alert" => false,
                   "digest" => "never"
                 },
                 "relationships" => %{},
                 "links" => %{
                   "self" =>
                     "#{LightningWeb.Endpoint.url()}/api/projects/#{project.id}/members/#{user.id}"
                 }
               }

        assert Projects.get_project_user_by_user_id(project.id, user.id).role ==
                 :editor

        assert_email_sent(fn sent ->
          assert sent.subject ==
                   "Join malaria on OpenFn as a collaborator"

          assert sent.to == [{"New Person", email}]
          assert sent.text_body =~ "Ada has invited you"
          assert sent.text_body =~ "/users/reset_password/"
        end)
      end
    end

    test "the service account may invite, and the email names no person",
         %{conn: conn} do
      project =
        insert(:project, project_users: [%{user: build(:user), role: :owner}])

      {conn, _account} = with_service_account(conn, ["projects:write"])

      conn |> invite(project.id, invitation()) |> json_response(201)

      assert_email_sent(fn sent ->
        assert sent.text_body =~ "An administrator has invited you"
      end)
    end

    test "an email that already has an account is refused, naming nothing about it",
         %{conn: conn} do
      admin = insert(:user)
      existing = insert(:user, email: "taken@example.com")
      project = project_with(admin, :admin)

      conn
      |> with_pat(admin)
      |> invite(project.id, invitation(%{"email" => "Taken@example.com"}))
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/email",
          "code" => "taken",
          "detail" => "has already been taken"
        }
      ])

      refute Projects.get_project_user_by_user_id(project.id, existing.id)
    end

    test "every field is required, the role can't be owner, and unknown keys are refused",
         %{conn: conn} do
      admin = insert(:user)
      project = project_with(admin, :admin)

      conn
      |> with_pat(admin)
      |> invite(project.id, %{
        "role" => "owner",
        "email" => "no-at-sign",
        "x" => 1
      })
      |> assert_problem(422, :invalid, [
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
          "pointer" => "#/email",
          "code" => "format",
          "detail" => "must have the @ sign and no spaces"
        },
        %{
          "pointer" => "#/role",
          "code" => "one_owner",
          "detail" =>
            "a project has exactly one owner, and this doesn't transfer it"
        },
        %{
          "pointer" => "#/x",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        }
      ])

      refute Accounts.get_user_by_email("no-at-sign")
    end

    test "an editor, a viewer and a stranger are refused", %{conn: conn} do
      [editor, viewer, stranger] = insert_list(3, :user)

      project =
        insert(:project,
          project_users: [
            %{user: editor, role: :editor},
            %{user: viewer, role: :viewer}
          ]
        )

      for user <- [editor, viewer, stranger] do
        conn
        |> with_pat(user)
        |> invite(project.id, invitation())
        |> assert_problem(403, :forbidden, [])
      end

      refute Accounts.get_user_by_email("new.person@example.com")
    end

    test "a plan without a free seat refuses with 402", %{conn: conn} do
      admin = insert(:user)
      project = project_with(admin, :admin)

      Mox.stub(Lightning.Extensions.MockUsageLimiter, :limit_action, fn
        %{type: :new_user}, _context ->
          {:error, :too_many_users,
           %Lightning.Extensions.Message{text: "No seats"}}

        _action, _context ->
          {:error, :unknown_reason, %Lightning.Extensions.Message{text: "?"}}
      end)

      conn
      |> with_pat(admin)
      |> invite(project.id, invitation())
      |> assert_problem(402, :exceeds_limit, [])

      refute Accounts.get_user_by_email("new.person@example.com")
    end
  end
end
