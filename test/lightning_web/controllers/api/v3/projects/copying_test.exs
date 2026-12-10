defmodule LightningWeb.API.V3.Projects.CopyingTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.ProblemHelpers
  import LightningWeb.ApiProjectsHelpers
  import Lightning.Factories
  import Lightning.ServiceAccountHelpers
  import Ecto.Query

  alias Lightning.Collections.Collection
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Trigger
  alias Lightning.Workflows.Workflow

  setup %{conn: conn} do
    owner = insert(:user)
    admin = insert(:user)

    project =
      insert(:project,
        name: "original",
        description: "the original",
        project_users: [
          %{user_id: owner.id, role: :owner},
          %{user_id: admin.id, role: :admin}
        ]
      )

    {:ok,
     conn: put_req_header(conn, "accept", "application/json"),
     owner: owner,
     admin: admin,
     project: project}
  end

  defp copy(conn, id, attributes) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/api/v3/projects/#{id}/copies",
      Jason.encode!(%{
        "data" => %{"type" => "projects", "attributes" => attributes}
      })
    )
  end

  describe "copying" do
    test "the owner gets a new project they alone own, with the workflows (triggers off), collections and their own credential links",
         %{conn: conn, owner: owner, admin: admin, project: project} do
      workflow = insert(:simple_workflow, project: project, name: "intake")
      [trigger] = Repo.preload(workflow, :triggers).triggers
      trigger |> Ecto.Changeset.change(enabled: true) |> Repo.update!()

      own = insert(:credential, user: owner, name: "mine")
      theirs = insert(:credential, user: admin, name: "theirs")
      own_link = insert(:project_credential, project: project, credential: own)
      insert(:project_credential, project: project, credential: theirs)

      [job] = Repo.preload(workflow, :jobs).jobs

      job
      |> Ecto.Changeset.change(project_credential_id: own_link.id)
      |> Repo.update!()

      insert(:collection, project: project, name: "patients")

      conn = conn |> with_pat(owner) |> copy(project.id, %{"name" => "the-copy"})

      assert %{"data" => %{"id" => id, "attributes" => attributes}} =
               json_response(conn, 201)

      assert get_resp_header(conn, "location") == ["/api/v3/projects/#{id}"]
      refute id == project.id
      assert attributes["name"] == "the-copy"
      assert attributes["description"] == "the original"

      assert attributes["members"] == [
               %{"email" => owner.email, "role" => "owner"}
             ]

      copy = Repo.get!(Project, id)
      assert is_nil(copy.parent_id)

      [copied_workflow] =
        Repo.all(
          from w in Workflow,
            where: w.project_id == ^id,
            preload: [:jobs, :triggers]
        )

      assert copied_workflow.name == "intake"
      refute copied_workflow.id == workflow.id
      assert Enum.all?(copied_workflow.triggers, &(not &1.enabled))
      assert Repo.get!(Trigger, trigger.id).enabled

      [copied_job] = copied_workflow.jobs

      copied_link =
        Repo.get!(ProjectCredential, copied_job.project_credential_id)

      assert copied_link.project_id == id
      assert copied_link.credential_id == own.id

      assert Repo.all(
               from pc in ProjectCredential,
                 where: pc.project_id == ^id,
                 select: pc.credential_id
             ) ==
               [own.id]

      assert Repo.get_by(Collection, project_id: id, name: "patients")

      assert Repo.all(
               from pu in ProjectUser,
                 where: pu.project_id == ^id,
                 select: {pu.user_id, pu.role}
             ) ==
               [{owner.id, :owner}]

      # The original is untouched.
      assert Repo.get!(Job, job.id).project_credential_id == own_link.id
    end

    test "a job using someone else's credential comes across without one", %{
      conn: conn,
      owner: owner,
      admin: admin,
      project: project
    } do
      workflow = insert(:simple_workflow, project: project)
      theirs = insert(:credential, user: admin)
      link = insert(:project_credential, project: project, credential: theirs)
      [job] = Repo.preload(workflow, :jobs).jobs

      job
      |> Ecto.Changeset.change(project_credential_id: link.id)
      |> Repo.update!()

      %{"data" => %{"id" => id}} =
        conn
        |> with_pat(owner)
        |> copy(project.id, %{"name" => "copy-2"})
        |> json_response(201)

      assert [nil] =
               Repo.all(
                 from j in Job,
                   join: w in assoc(j, :workflow),
                   where: w.project_id == ^id,
                   select: j.project_credential_id
               )
    end
  end

  describe "refusals" do
    test "a body without a name is 422", %{
      conn: conn,
      owner: owner,
      project: project
    } do
      conn = conn |> with_pat(owner) |> copy(project.id, %{})

      assert_problem(conn, 422, :invalid, [
        %{
          "pointer" => "#/data/attributes/name",
          "code" => "required",
          "detail" => "can't be blank"
        }
      ])
    end
  end

  describe "who may reach it" do
    test "an admin, a non-member and the service account get 403, for an existing, unknown or malformed id",
         %{conn: conn, admin: admin, project: project} do
      {sa_conn, _account} = with_service_account(conn, ["projects:write"])
      callers = [with_pat(conn, admin), with_pat(conn, insert(:user)), sa_conn]

      for caller <- callers,
          id <- [project.id, Ecto.UUID.generate(), "not-a-uuid"] do
        caller
        |> copy(id, %{"name" => "nope"})
        |> assert_problem(403, :forbidden, [])
      end

      assert Repo.aggregate(Project, :count) == 1
    end
  end
end
