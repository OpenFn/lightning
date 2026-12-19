defmodule LightningWeb.API.Projects.RefusingABodyTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers

  alias Lightning.Projects.Project

  @moduletag api_version: "2026-12-01"

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "refusing a body, with a service account that has projects:write" do
    setup %{conn: conn} do
      {conn, account} = with_service_account(conn, ["projects:write"])
      %{conn: conn, account: account}
    end

    test "refuses a blank name on replace as it does on create", %{conn: conn} do
      project = insert(:project, name: "before")

      blank_name = [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "format",
          "detail" => "has invalid format"
        }
      ]

      conn
      |> put_project_attributes(project.id, settings(%{"name" => ""}))
      |> assert_problem(422, :invalid, blank_name)

      conn
      |> put_project_attributes(
        Ecto.UUID.generate(),
        settings(%{"name" => "", "members" => four_members()})
      )
      |> assert_problem(422, :invalid, blank_name)

      assert Lightning.Repo.reload!(project).name == "before"
    end

    test "refuses members it cannot write, each at its place in members", %{
      conn: conn
    } do
      [owner, admin | _] = four_members()

      one_owner = fn detail ->
        %{
          "pointer" => "#/data/attributes/members",
          "code" => "one_owner",
          "detail" => detail
        }
      end

      refused = [
        unknown_email: {
          [owner, %{"email" => "nobody@example.com", "role" => "admin"}],
          [
            %{
              "pointer" => "#/data/attributes/members/1/email",
              "code" => "not_found",
              "detail" => "names nothing you can see"
            }
          ]
        },
        missing_email_and_unknown_role: {
          [owner, %{"role" => "admin"}, %{admin | "role" => "boss"}],
          [
            %{
              "pointer" => "#/data/attributes/members/1/email",
              "code" => "required",
              "detail" => "can't be blank"
            },
            %{
              "pointer" => "#/data/attributes/members/2/role",
              "code" => "not_allowed",
              "detail" => "is invalid"
            }
          ]
        },
        two_owners: {
          [owner, %{admin | "role" => "owner"}],
          [one_owner.("A project can have only one owner.")]
        },
        no_owner: {
          [admin],
          [
            one_owner.("Every project must have exactly one owner.")
          ]
        },
        no_members: {
          [],
          [
            %{
              "pointer" => "#/data/attributes/members",
              "code" => "required",
              "detail" => "can't be blank"
            },
            one_owner.("Every project must have exactly one owner.")
          ]
        },
        not_a_list: {
          %{"email" => owner["email"], "role" => "owner"},
          [
            %{
              "pointer" => "#/data/attributes/members",
              "code" => "type",
              "detail" => "is invalid"
            }
          ]
        }
      ]

      for {case_name, {members, entries}} <- refused do
        id = Ecto.UUID.generate()

        response =
          conn
          |> put_project_attributes(id, settings(%{"members" => members}))
          |> assert_problem(422, :invalid, entries)

        refute Jason.encode!(response) =~ "@",
               "#{case_name} echoes an email: #{inspect(response)}"

        refute Lightning.Repo.get(Project, id)
      end
    end

    test "places a member's error by its position in the request, not the owner-last order members are written in",
         %{conn: conn} do
      [owner, admin, editor, _viewer] = four_members()

      conn
      |> put_project_attributes(
        Ecto.UUID.generate(),
        settings(%{
          "members" => [
            owner,
            admin,
            %{"email" => "nobody@example.com", "role" => "editor"},
            %{admin | "email" => String.upcase(admin["email"])},
            editor,
            %{admin | "role" => "viewer"}
          ]
        })
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/members/2/email",
          "code" => "not_found",
          "detail" => "names nothing you can see"
        },
        %{
          "pointer" => "#/data/attributes/members/3/email",
          "code" => "duplicate",
          "detail" => "names the same user as #/data/attributes/members/1"
        },
        %{
          "pointer" => "#/data/attributes/members/5/email",
          "code" => "duplicate",
          "detail" => "names the same user as #/data/attributes/members/1"
        }
      ])
    end

    test "answers 402 with the members list when the project refuses a member for want of a seat",
         %{conn: conn} do
      Mox.expect(
        Lightning.Extensions.MockProjectHook,
        :handle_create_project,
        &without_a_seat/1
      )

      conn
      |> put_project_attributes(
        Ecto.UUID.generate(),
        settings(%{"members" => four_members()})
      )
      |> assert_problem(402, :exceeds_limit, [
        %{
          "pointer" => "#/data/attributes/members",
          "code" => "exceeds_limit",
          "detail" => "has no seat left"
        }
      ])
    end

    test "answers 422 rather than 402 for a refused body, when a member would also go without a seat",
         %{conn: conn} do
      Mox.stub(
        Lightning.Extensions.MockProjectHook,
        :handle_create_project,
        &without_a_seat/1
      )

      conn
      |> put_project_attributes(
        Ecto.UUID.generate(),
        settings(%{"name" => "", "members" => four_members()})
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "format",
          "detail" => "has invalid format"
        }
      ])
    end

    test "reports every error the spec finds in one answer, an unknown key and a mismatched id among them, before it resolves members",
         %{conn: conn} do
      [owner | _] = four_members()
      id = Ecto.UUID.generate()

      conn
      |> put_project_document(id, %{
        "data" => %{
          "type" => "projects",
          "id" => Ecto.UUID.generate(),
          "attributes" =>
            settings(%{
              "name" => "Not Allowed",
              "requires_mfa" => true,
              "members" => [
                owner,
                %{"email" => "nobody@example.com", "role" => "admin"}
              ]
            })
        },
        "meta" => %{"notify" => "sometimes"}
      })
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/attributes/requires_mfa",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/data/id",
          "code" => "mismatch",
          "detail" => "does not match the id in the path"
        },
        %{
          "pointer" => "#/meta/notify",
          "code" => "type",
          "detail" => "is invalid"
        },
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "format",
          "detail" => "has invalid format"
        }
      ])

      refute Lightning.Repo.get(Project, id)
    end

    test "refuses a notify of null, under notify", %{conn: conn} do
      id = Ecto.UUID.generate()

      conn
      |> put_project_attributes(
        id,
        settings(%{"members" => four_members()}),
        %{"notify" => nil}
      )
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/meta/notify",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])

      refute Lightning.Repo.get(Project, id)
    end

    test "refuses a body that is not a JSON object", %{conn: conn} do
      conn =
        put_project_document(conn, Ecto.UUID.generate(), [%{"name" => "acme"}])

      assert_problem(conn, 400, :malformed, [])
    end

    test "refuses a name or description the project cannot hold", %{conn: conn} do
      conn_name =
        put_project_attributes(
          conn,
          Ecto.UUID.generate(),
          settings(%{"name" => "Not Allowed", "members" => four_members()})
        )

      assert_problem(conn_name, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "format",
          "detail" => "has invalid format"
        }
      ])

      conn_description =
        put_project_attributes(
          conn,
          Ecto.UUID.generate(),
          settings(%{
            "description" => String.duplicate("a", 241),
            "members" => four_members()
          })
        )

      assert_problem(conn_description, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/description",
          "code" => "too_long",
          "detail" => "should be at most 240 character(s)"
        }
      ])

      conn_long_name =
        put_project_attributes(
          conn,
          Ecto.UUID.generate(),
          settings(%{
            "name" => String.duplicate("a", 256),
            "members" => four_members()
          })
        )

      assert_problem(conn_long_name, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "too_long",
          "detail" => "should be at most 255 character(s)"
        }
      ])
    end
  end

  describe "answers that quote nothing from the request" do
    setup %{conn: conn} do
      {conn, _account} = with_service_account(conn, ["projects:write"])

      %{
        conn: conn,
        planted:
          plant_sentinel(%{
            "data" => %{
              "type" => nil,
              "id" => nil,
              "attributes" => %{
                "name" => nil,
                "description" => nil,
                "members" => [%{"email" => nil, "role" => nil}],
                "colour" => nil
              }
            },
            "meta" => %{"notify" => nil}
          })
      }
    end

    test "never quote a value from the request, a member's email and role among them",
         %{conn: conn, planted: planted} do
      conn
      |> get(~p"/api/projects/#{planted["data"]["id"]}")
      |> refute_sentinel()
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])

      conn
      |> put_project_document(planted["data"]["id"], planted)
      |> refute_sentinel()
      |> assert_problem(400, :invalid_parameter, [
        not_a_uuid_entry(%{"path" => "id"})
      ])

      conn
      |> put_project_document(Ecto.UUID.generate(), planted)
      |> refute_sentinel()
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/type",
          "code" => "not_allowed",
          "detail" => ~s(must be "projects")
        },
        %{
          "pointer" => "#/data/attributes/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/data/id",
          "code" => "mismatch",
          "detail" => "does not match the id in the path"
        },
        %{
          "pointer" => "#/meta/notify",
          "code" => "type",
          "detail" => "is invalid"
        },
        %{
          "pointer" => "#/data/attributes/members/0/role",
          "code" => "not_allowed",
          "detail" => "is invalid"
        }
        | missing_settings()
      ])

      conn
      |> put_project_document(insert(:project).id, planted)
      |> refute_sentinel()
      |> assert_problem(422, :invalid, [
        %{
          "pointer" => "#/data/type",
          "code" => "not_allowed",
          "detail" => ~s(must be "projects")
        },
        %{
          "pointer" => "#/data/attributes/colour",
          "code" => "unknown_key",
          "detail" => "is not accepted"
        },
        %{
          "pointer" => "#/data/id",
          "code" => "mismatch",
          "detail" => "does not match the id in the path"
        },
        %{
          "pointer" => "#/meta/notify",
          "code" => "type",
          "detail" => "is invalid"
        },
        # The spec holds members to their shape on a replace too, though
        # only a create reads them.
        %{
          "pointer" => "#/data/attributes/members/0/role",
          "code" => "not_allowed",
          "detail" => "is invalid"
        }
        | missing_settings()
      ])
    end
  end

  # The settings the planted body leaves out, each required.
  defp missing_settings do
    for key <-
          ~w(concurrency retention_policy history_retention_period dataclip_retention_period allow_support_access) do
      %{
        "pointer" => "#/data/attributes/#{key}",
        "code" => "required",
        "detail" => "can't be blank"
      }
    end
  end

  # An extension refusing a member the way a seat limit does.
  defp without_a_seat(attrs) do
    %Project{}
    |> Project.project_with_users_changeset(attrs)
    |> Ecto.Changeset.add_error(:project_users, "has no seat left",
      code: :exceeds_limit
    )
    |> Ecto.Changeset.apply_action(:insert)
  end
end
