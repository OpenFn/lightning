defmodule LightningWeb.API.Projects.CreatingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.API.SessionHelpers
  import LightningWeb.ApiProjectsHelpers
  import LightningWeb.ConnHelpers, only: [assign_bearer: 2]
  import Ecto.Query
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import LightningWeb.API.SpecHelpers

  alias Lightning.Projects.Project

  @moduletag api_version: "2026-12-01"

  describe "creating, signed in to Lightning's own app" do
    setup %{conn: conn} do
      user = insert(:user)
      %{conn: session_conn(conn, user), user: user}
    end

    test "creates a project the caller owns, in main, under the URL-safe form of the name typed",
         %{conn: conn, user: user} do
      conn =
        post_project(conn, %{
          "name" => "Clinic Intake",
          "description" => "Patient intake to DHIS2"
        })

      %{"data" => %{"id" => id}} =
        response =
        conn |> assert_spec_response(201)

      project = Lightning.Repo.get!(Project, id)
      self_link = "#{LightningWeb.Endpoint.url()}/api/projects/#{id}"

      assert get_resp_header(conn, "location") == ["/api/projects/#{id}"]

      assert response == %{
               "data" => %{
                 "type" => "projects",
                 "id" => id,
                 "relationships" => %{},
                 "links" => %{"self" => self_link},
                 "attributes" => %{
                   "name" => "clinic-intake",
                   "description" => "Patient intake to DHIS2",
                   "env" => "main",
                   "color" => nil,
                   "concurrency" => nil,
                   "history_retention_period" => nil,
                   "dataclip_retention_period" => nil,
                   "parent_id" => nil,
                   "scheduled_deletion" => nil,
                   "allow_support_access" => false,
                   "requires_mfa" => false,
                   "retention_policy" => "retain_all",
                   "inserted_at" => DateTime.to_iso8601(project.inserted_at),
                   "updated_at" => DateTime.to_iso8601(project.updated_at)
                 }
               },
               "included" => [],
               "links" => %{"self" => self_link}
             }

      assert %{name: "clinic-intake", env: "main", parent_id: nil} = project
      assert members_of(id) == [{user.email, :owner}]

      assert from(a in Lightning.Auditing.Audit,
               where: a.item_id == ^id,
               select: {a.event, a.actor_id, a.actor_type}
             )
             |> Lightning.Repo.all()
             |> Enum.sort() == [
               {"collaborator_added", user.id, :user},
               {"created", user.id, :user}
             ]
    end

    test "makes the name typed URL-safe the way the dashboard does", %{
      conn: conn
    } do
      for {typed, name} <- [
            {"payments-sync", "payments-sync"},
            {"  Mixed CASE   name!! ", "mixed-case-name"},
            {"2024/Q3 report", "2024-q3-report"}
          ] do
        response =
          conn
          |> post_project(%{"name" => typed})
          |> assert_spec_response(201)

        assert response["data"]["attributes"]["name"] == name,
               "#{inspect(typed)} became #{response["data"]["attributes"]["name"]}"
      end
    end

    # Root project names aren't unique on the dashboard either: only a
    # sandbox's name is, among its parent's sandboxes.
    test "creates a second project under a name another project has", %{
      conn: conn
    } do
      insert(:project, name: "clinic-intake")

      conn
      |> post_project(%{"name" => "Clinic Intake"})
      |> assert_spec_response(201)

      assert Lightning.Repo.aggregate(
               from(p in Project, where: p.name == "clinic-intake"),
               :count
             ) == 2
    end

    test "refuses a name it can't make a project name of, at the attribute the person typed it in",
         %{conn: conn} do
      at_name = fn code, detail ->
        [
          %{
            "pointer" => "#/data/attributes/name",
            "code" => code,
            "detail" => detail
          }
        ]
      end

      blank = at_name.("required", "can't be blank")

      for {attributes, entries} <- [
            {%{}, blank},
            {%{"name" => nil}, blank},
            {%{"name" => ""}, blank},
            {%{"name" => " !! "}, blank},
            {%{"name" => 42}, at_name.("type", "is invalid")},
            {%{"name" => "Café"}, at_name.("format", "has invalid format")},
            {%{"name" => String.duplicate("a", 256)},
             at_name.("too_long", "should be at most 255 character(s)")},
            {%{"name" => "acme", "description" => String.duplicate("a", 241)},
             [
               %{
                 "pointer" => "#/data/attributes/description",
                 "code" => "too_long",
                 "detail" => "should be at most 240 character(s)"
               }
             ]}
          ] do
        conn = post_project(conn, attributes)
        assert_problem(conn, 422, :invalid, entries)
        assert_spec_response(conn, 422)
      end

      assert Lightning.Repo.aggregate(Project, :count) == 0
    end

    test "refuses every key but name and description, so a project can't be given a parent, members or settings",
         %{conn: conn} do
      parent = insert(:project)

      conn
      |> post_project_document(%{
        "data" => %{
          "type" => "projects",
          "id" => Ecto.UUID.generate(),
          "attributes" => %{
            "name" => "acme",
            "parent_id" => parent.id,
            "members" => [%{"email" => "x@example.com", "role" => "owner"}],
            "env" => "staging"
          }
        },
        "meta" => %{"notify" => true}
      })
      |> assert_problem(
        422,
        :invalid,
        for(
          pointer <- [
            "#/meta",
            "#/data/id",
            "#/data/attributes/env",
            "#/data/attributes/members",
            "#/data/attributes/parent_id"
          ],
          do: %{
            "pointer" => pointer,
            "code" => "unknown_key",
            "detail" => "is not accepted"
          }
        )
      )

      assert Lightning.Repo.aggregate(Project, :count) == 1
    end

    # Request's tests hold the rest of what a document must be.
    test "refuses a body that isn't a projects resource document, pointing at what's wrong",
         %{conn: conn} do
      for {body, entries} <- [
            {%{"name" => "acme"},
             [
               %{
                 "pointer" => "#/data",
                 "code" => "required",
                 "detail" => "can't be blank"
               }
             ]},
            {%{
               "data" => %{
                 "type" => "workflows",
                 "attributes" => %{"name" => "a"}
               }
             },
             [
               %{
                 "pointer" => "#/data/type",
                 "code" => "not_allowed",
                 "detail" => ~s(must be "projects")
               }
             ]}
          ] do
        conn
        |> post_project_document(body)
        |> assert_problem(422, :invalid, entries)
      end

      conn
      |> post_project_document([document(%{"name" => "acme"})])
      |> assert_problem(400, :malformed, [])

      assert Lightning.Repo.aggregate(Project, :count) == 0
    end
  end

  describe "who may create" do
    setup %{conn: conn} do
      {:ok, conn: put_req_header(conn, "accept", "application/json")}
    end

    test "any person may, with a personal access token as with a session",
         %{conn: conn} do
      user = insert(:user)

      conn
      |> with_pat(user)
      |> post_project(%{"name" => "acme"})
      |> assert_spec_response(201)

      assert [%Project{id: id}] = Lightning.Repo.all(Project)
      assert members_of(id) == [{user.email, :owner}]
    end

    # A project needs a person as its owner. The service account creates one
    # at an id of its choosing, with its members, through PUT. Its token
    # passes the grant check, so the rule refuses it before the body is read:
    # 403, not the 400 or 422 a bad body would earn.
    test "the service account may not, whatever its grants or body", %{
      conn: conn
    } do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      for body <- [
            document(%{"name" => "acme"}),
            document(%{"name" => 42, "env" => "staging"}),
            %{"name" => "acme"},
            [1]
          ] do
        conn
        |> post_project_document(body)
        |> assert_problem(403, :forbidden, [])
      end

      assert Lightning.Repo.aggregate(Project, :count) == 0
    end

    test "a token without projects:write may not, before its body is read", %{
      conn: conn
    } do
      {short_account, _account} = with_service_account(conn, ["users:write"])

      repo_connection =
        assign_bearer(conn, insert(:project_repo_connection).access_token)

      for caller <- [short_account, repo_connection] do
        caller
        |> post_project_document([1])
        |> assert_refused_for_scope("projects:write")
      end

      assert Lightning.Repo.aggregate(Project, :count) == 1
    end
  end
end
