defmodule Lightning.ProjectsTest do
  use Lightning.DataCase, async: true

  import Ecto.Query

  import Lightning.AccountsFixtures
  import Lightning.Factories
  import Lightning.ProjectsFixtures
  import Lightning.ServiceAccountHelpers
  import Mox
  import Swoosh.TestAssertions

  alias Lightning.Auditing.Audit
  alias Lightning.Accounts.User
  alias Lightning.Invocation.Dataclip
  alias Lightning.Invocation.LogLine
  alias Lightning.Invocation.Step
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectOverviewRow
  alias Lightning.Projects.ProjectUser
  alias Lightning.Repo
  alias Lightning.Run
  alias Lightning.RunStep
  alias Lightning.Scope
  alias Lightning.Workflows.Snapshot
  alias Lightning.WorkOrder

  alias Swoosh.Email

  require Phoenix.VerifiedRoutes

  describe "projects" do
    @invalid_attrs %{name: nil}

    test "list_projects/0 returns all projects" do
      project = project_fixture() |> unload_relation(:project_users)
      assert Projects.list_projects() == [project]
    end

    test "list_project_credentials/1 returns all project_credentials for a project" do
      user = insert(:user)
      project = insert(:project, project_users: [%{user_id: user.id}])

      credential =
        insert(:credential,
          user_id: user.id,
          project_credentials: [%{project_id: project.id}]
        )

      assert Projects.list_project_credentials(project) ==
               credential.project_credentials
               |> Repo.preload(credential: [:user, :oauth_client])
    end

    test "get_project!/1 returns the project with given id" do
      project = project_fixture()
      assert Projects.get_project!(project.id) |> to_map() == project |> to_map()

      assert_raise Ecto.NoResultsError, fn ->
        Projects.get_project!(Ecto.UUID.generate())
      end
    end

    test "get_project/1 returns the project with given id" do
      assert Projects.get_project(Ecto.UUID.generate()) == nil

      project = project_fixture() |> unload_relation(:project_users)
      assert Projects.get_project(project.id) == Repo.preload(project, :parent)
    end

    test "get_project_with_users!/1 returns the project with given id" do
      user = insert(:user)

      project =
        insert(:project, project_users: [%{user_id: user.id, role: :editor}])
        |> Repo.preload(project_users: [:user])

      assert Projects.get_project_with_users!(project.id) == project
    end

    test "get_project_users!/1 returns the project users in order of first name" do
      user_a = user_fixture(first_name: "Anna")
      user_b = user_fixture(first_name: "Bob")

      project =
        project_fixture(
          project_users: [
            %{user_id: user_a.id},
            %{user_id: user_b.id}
          ]
        )

      assert [
               %ProjectUser{user: %User{first_name: "Anna"}},
               %ProjectUser{user: %User{first_name: "Bob"}}
             ] =
               Projects.get_project_users!(project.id)
    end

    test "get_project_user!/1 returns the project_user with given id" do
      project_user =
        insert(:project,
          project_users: [%{user_id: insert(:user).id, role: :editor}]
        ).project_users
        |> List.first()

      assert Projects.get_project_user!(project_user.id) == project_user

      assert_raise Ecto.NoResultsError, fn ->
        Projects.get_project_user!(Ecto.UUID.generate())
      end
    end

    test "get_project_user/1 returns the project_user with given id" do
      assert Projects.get_project_user(Ecto.UUID.generate()) == nil

      project_user =
        insert(:project,
          project_users: [%{user_id: insert(:user).id, role: :editor}]
        ).project_users
        |> List.first()

      assert Projects.get_project_user(project_user.id) == project_user
    end

    test "create_project/3 with valid data creates a project" do
      %{id: user_id} = user = insert(:user)

      valid_attrs = %{
        name: "some-name",
        project_users: [%{user_id: user_id, role: :owner}]
      }

      assert {:ok, %Project{id: project_id} = project} =
               Projects.create_project(valid_attrs, user)

      assert project.name == "some-name"

      assert [%{project_id: ^project_id, user_id: ^user_id, role: :owner}] =
               project.project_users
    end

    test "create_project/3 expects project to have exactly one owner" do
      user = insert(:user)

      # creates successfully if there's one
      assert {:ok, _project} =
               Projects.create_project(
                 %{
                   name: "some-name",
                   project_users: [%{user_id: user.id, role: :owner}]
                 },
                 user
               )

      # errors out if there is none
      for role <- [:admin, :editor, :viewer] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Projects.create_project(
                   %{
                     name: "some-name",
                     project_users: [%{user_id: user.id, role: role}]
                   },
                   user
                 )

        assert [
                 {:owner,
                  {"Every project must have exactly one owner.",
                   [code: :one_owner]}}
               ] ==
                 errors
      end

      # errors out if there is more than one
      another_user = insert(:user)

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Projects.create_project(
                 %{
                   name: "some-name",
                   project_users: [
                     %{user_id: user.id, role: :owner},
                     %{user_id: another_user.id, role: :owner}
                   ]
                 },
                 user
               )

      assert [
               {:owner,
                {"A project can have only one owner.", [code: :one_owner]}}
             ] ==
               errors
    end

    test "update_project_with_users/4 hands ownership over when the promotion is listed before the demotion" do
      owner = insert(:user)
      editor = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user: owner, role: :owner},
            %{user: editor, role: :editor}
          ]
        )

      owner_pu = Enum.find(project.project_users, &(&1.user_id == owner.id))
      editor_pu = Enum.find(project.project_users, &(&1.user_id == editor.id))

      assert {:ok, _project} =
               Projects.update_project_with_users(
                 project,
                 %{
                   project_users: [
                     %{id: editor_pu.id, role: :owner},
                     %{id: owner_pu.id, role: :editor}
                   ]
                 },
                 owner,
                 false
               )

      assert %{role: :editor} = Repo.reload!(owner_pu)
      assert %{role: :owner} = Repo.reload!(editor_pu)
    end

    test "create_project/3 with invalid data returns error changeset" do
      user = insert(:user)

      assert {:error, %Ecto.Changeset{}} =
               Projects.create_project(@invalid_attrs, user)

      assert {:error, %Ecto.Changeset{}} =
               Projects.create_project(%{"name" => "Can't have spaces!"}, user)
    end

    test "set_notification_pref/3 with a changed value updates the field" do
      project =
        project_fixture(
          project_users: [
            %{
              user_id: user_fixture().id,
              role: :viewer,
              digest: :daily,
              failure_alert: false
            }
          ]
        )

      project_user = List.first(project.project_users)

      assert {:ok, %ProjectUser{} = updated} =
               Projects.set_notification_pref(project_user, :digest, "weekly")

      assert updated.digest == :weekly

      assert {:ok, %ProjectUser{} = updated} =
               Projects.set_notification_pref(
                 project_user,
                 :failure_alert,
                 "true"
               )

      assert updated.failure_alert == true
    end

    test "set_notification_pref/3 with an unchanged value returns :unchanged" do
      project =
        project_fixture(
          project_users: [
            %{
              user_id: user_fixture().id,
              role: :viewer,
              digest: :daily,
              failure_alert: false
            }
          ]
        )

      project_user = List.first(project.project_users)

      # String param casts equal to the current atom / boolean.
      assert :unchanged =
               Projects.set_notification_pref(project_user, :digest, "daily")

      assert :unchanged =
               Projects.set_notification_pref(
                 project_user,
                 :failure_alert,
                 "false"
               )

      assert project_user == Projects.get_project_user!(project_user.id)
    end

    test "set_notification_pref/3 with an invalid value returns an error changeset" do
      project =
        project_fixture(
          project_users: [
            %{
              user_id: user_fixture().id,
              role: :viewer,
              digest: :daily,
              failure_alert: false
            }
          ]
        )

      project_user = List.first(project.project_users)

      assert {:error, %Ecto.Changeset{}} =
               Projects.set_notification_pref(project_user, :digest, "bogus")

      assert {:error, %Ecto.Changeset{}} =
               Projects.set_notification_pref(
                 project_user,
                 :failure_alert,
                 "not_a_bool"
               )

      assert project_user == Projects.get_project_user!(project_user.id)
    end

    test "delete_project/1 deletes the project" do
      %{project: p1, workflow_1_job: w1_job, workflow_1: w1} =
        full_project_fixture(
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second),
          collections: [build(:collection, project: nil)]
        )

      t1 = insert(:trigger, %{workflow: w1, type: :webhook})

      e1 =
        insert(:edge, %{
          workflow: w1,
          source_trigger: t1,
          target_job: w1_job
        })

      %{
        project: p2,
        workflow_2_job: w2_job,
        workflow_2: w2
      } = full_project_fixture()

      t2 = insert(:trigger, %{workflow: w2, type: :webhook})

      e2 =
        build(:edge, %{
          workflow: w2,
          source_trigger: t2,
          target_job: w2_job
        })
        |> insert()

      {:ok, p1_pu} = p1.project_users |> Enum.fetch(0)

      p1_user = Lightning.Accounts.get_user!(p1_pu.user_id)

      p1_dataclip = insert(:dataclip, body: %{foo: "bar"}, project: p1)

      p1_output_dataclip = insert(:dataclip, body: %{result: "ok"}, project: p1)

      p1_step_1 =
        insert(:step,
          input_dataclip: p1_dataclip,
          output_dataclip: p1_output_dataclip,
          job: e1.target_job
        )

      p1_step_2 = insert(:step, input_dataclip: p1_dataclip, job: e1.target_job)

      insert(:workorder,
        trigger: t1,
        dataclip: p1_dataclip,
        workflow: w1,
        runs: [
          build(:run,
            starting_trigger: e1.source_trigger,
            dataclip: p1_dataclip,
            steps: [p1_step_1],
            log_lines: build_list(2, :log_line, step: p1_step_1)
          ),
          build(:run,
            starting_trigger: e1.source_trigger,
            dataclip: p1_dataclip,
            created_by: p1_user,
            steps: [p1_step_2],
            log_lines: build_list(2, :log_line, step: p1_step_1)
          )
        ]
      )

      p2_dataclip = insert(:dataclip, body: %{foo: "bar"}, project: p2)
      p2_output_dataclip = insert(:dataclip, body: %{baz: "qux"}, project: p2)

      p2_step =
        insert(:step,
          input_dataclip: p2_dataclip,
          output_dataclip: p2_output_dataclip,
          job: e2.target_job
        )

      p2_log_line = build(:log_line, step: p2_step)

      insert(:workorder,
        trigger: t2,
        workflow: w2,
        dataclip: p2_dataclip,
        runs:
          build_list(1, :run,
            starting_trigger: e2.source_trigger,
            dataclip: p2_dataclip,
            steps: [p2_step],
            log_lines: [p2_log_line]
          )
      )

      steps_query = Lightning.Projects.project_steps_query(p1)

      work_order_query = Lightning.Projects.project_workorders_query(p1)

      run_query = Lightning.Projects.project_runs_query(p1)

      run_step_query = Lightning.Projects.project_run_step_query(p1)

      pu_query = Lightning.Projects.project_users_query(p1)

      pc_query = Lightning.Projects.project_credentials_query(p1)

      workflows_query = Lightning.Projects.project_workflows_query(p1)

      jobs_query = Lightning.Projects.project_jobs_query(p1)

      assert steps_query |> Repo.aggregate(:count, :id) == 2

      assert work_order_query |> Repo.aggregate(:count, :id) == 1

      assert run_query |> Repo.aggregate(:count, :id) == 2

      assert run_step_query |> Repo.aggregate(:count, :id) == 2

      assert pu_query |> Repo.aggregate(:count, :id) == 1

      assert pc_query |> Repo.aggregate(:count, :id) == 1

      assert workflows_query |> Repo.aggregate(:count, :id) == 2,
             "There should be only two workflows"

      assert jobs_query |> Repo.aggregate(:count, :id) == 5,
             "There should be only five jobs"

      assert Repo.all(Lightning.Invocation.LogLine)
             |> Enum.count() == 5

      assert {:ok, %Project{}} = Projects.delete_project(p1)

      assert steps_query |> Repo.aggregate(:count, :id) == 0

      assert work_order_query |> Repo.aggregate(:count, :id) == 0

      assert run_query |> Repo.aggregate(:count, :id) == 0

      assert run_step_query |> Repo.aggregate(:count, :id) == 0

      assert pu_query |> Repo.aggregate(:count, :id) == 0

      assert pc_query |> Repo.aggregate(:count, :id) == 0

      assert workflows_query |> Repo.aggregate(:count, :id) == 0

      assert jobs_query |> Repo.aggregate(:count, :id) == 0

      assert only_record_for_type?(p2_log_line)

      assert_raise Ecto.NoResultsError, fn ->
        Projects.get_project!(p1.id)
      end

      assert p2.id == Projects.get_project!(p2.id).id

      assert Lightning.Projects.project_steps_query(p2)
             |> Repo.aggregate(:count, :id) == 1

      refute Repo.get(Dataclip, p1_dataclip.id),
             "Dataclips should be deleted as part of project deletion"

      refute Repo.get(Dataclip, p1_output_dataclip.id),
             "Output dataclips should be deleted as part of project deletion"

      p2_dataclip_record = Repo.get!(Dataclip, p2_dataclip.id)

      error =
        assert_raise Ecto.ConstraintError, fn ->
          Repo.delete(p2_dataclip_record)
        end

      assert error.constraint =~ "dataclip_id",
             "RESTRICT should prevent deletion of dataclips referenced by runs or steps"

      p2_output_dataclip_record = Repo.get!(Dataclip, p2_output_dataclip.id)

      output_error =
        assert_raise Ecto.ConstraintError, fn ->
          Repo.delete(p2_output_dataclip_record)
        end

      assert output_error.constraint =~ "output_dataclip_id",
             "RESTRICT should prevent deletion of dataclips referenced as step outputs"
    end

    test "delete_project/1 deletes project with channel snapshots and requests" do
      project =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      channel = insert(:channel, project: project)
      snapshot = insert(:channel_snapshot, channel: channel)

      request =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot
        )

      _event = insert(:channel_event, channel_request: request)

      assert {:ok, %Project{}} = Projects.delete_project(project)

      refute Repo.get(Lightning.Channels.Channel, channel.id)
      refute Repo.get(Lightning.Channels.ChannelSnapshot, snapshot.id)
      refute Repo.get(Lightning.Channels.ChannelRequest, request.id)
    end

    test "delete_project/1 deletes a project holding a released workflow" do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      workflow = insert(:simple_workflow, project: project)

      {:ok, live} = Lightning.Workflows.go_live(workflow, user)

      assert [%{version_number: 1}] =
               Lightning.Workflows.WorkflowReleases.list_for_workflow(live.id)

      assert {:ok, %Project{}} = Projects.delete_project(project)

      assert Lightning.Workflows.WorkflowReleases.list_for_workflow(live.id) ==
               []
    end

    test "delete_project/1 deletes project with associated oauth clients" do
      project =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      oauth_client = insert(:oauth_client)

      project_oauth_client =
        insert(:project_oauth_client,
          project: project,
          oauth_client: oauth_client
        )

      assert {:ok, %Project{}} = Projects.delete_project(project)

      refute Repo.get(
               Lightning.Projects.ProjectOauthClient,
               project_oauth_client.id
             )

      assert Repo.get(Lightning.Credentials.OauthClient, oauth_client.id),
             "The OAuth client itself should survive — only the join row is project-scoped"
    end

    test "delete_project/1 deletes the project's stored files and their objects" do
      project =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      object_path = "exports/#{project.id}/#{Ecto.UUID.generate()}.zip"

      local_path =
        Lightning.Config.storage(:path)
        |> Path.expand()
        |> Path.join(object_path)

      File.mkdir_p!(Path.dirname(local_path))
      File.write!(local_path, "pretend archive of dataclip bodies")
      on_exit(fn -> File.rm_rf!(Path.dirname(local_path)) end)

      exported = insert(:project_file, project: project, path: object_path)

      # A failed export leaves a row with no object behind it.
      orphaned = insert(:project_file, project: project, path: nil)

      assert {:ok, %Project{}} = Projects.delete_project(project)

      refute Repo.get(Project, project.id)
      refute Repo.get(Lightning.Projects.File, exported.id)
      refute Repo.get(Lightning.Projects.File, orphaned.id)

      refute File.exists?(local_path),
             "the export archive must not survive the project it belonged to"
    end

    test "delete_project/1 deletes the project when the stored object is already gone" do
      project =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      # Nothing was ever written at this path. There is no archive left to
      # protect, so an object that isn't there must not hold up the deletion.
      project_file =
        insert(:project_file,
          project: project,
          path: "exports/#{project.id}/already-gone.zip"
        )

      assert {:ok, %Project{}} = Projects.delete_project(project)

      refute Repo.get(Project, project.id)
      refute Repo.get(Lightning.Projects.File, project_file.id)
    end

    test "delete_project/1 leaves the project intact when a stored object can't be deleted" do
      project =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      project_user = insert(:project_user, project: project, user: insert(:user))

      # A path the backend refuses to remove (rather than one that's simply
      # missing) means the archive may still be sitting there, so we must not
      # tear the project down around it.
      project_file =
        insert(:project_file, project: project, path: undeletable_path(project))

      assert {:error, %Ecto.Changeset{} = changeset} =
               Projects.delete_project(project)

      assert changeset.errors[:project_files]

      assert Repo.get(Project, project.id)
      assert Repo.get(Lightning.Projects.File, project_file.id)
      assert Repo.get(Lightning.Projects.ProjectUser, project_user.id)
    end

    test "delete_project/1 deletes a sandbox's stored files along with the parent" do
      parent =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      sandbox = insert(:project, parent_id: parent.id)

      sandbox_file = insert(:project_file, project: sandbox, path: nil)

      assert {:ok, %Project{}} = Projects.delete_project(parent)

      refute Repo.get(Project, parent.id)
      refute Repo.get(Project, sandbox.id)
      refute Repo.get(Lightning.Projects.File, sandbox_file.id)
    end

    test "delete_project/1 stops at a sandbox whose stored file can't be deleted" do
      parent =
        insert(:project,
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      sandbox = insert(:project, parent_id: parent.id)

      insert(:project_file, project: sandbox, path: undeletable_path(sandbox))

      assert {:error, %Ecto.Changeset{}} = Projects.delete_project(parent)

      # parent_id is ON DELETE SET NULL, so tearing the parent down anyway would
      # quietly promote the leftover sandbox to a root project.
      assert Repo.get(Project, parent.id)
      assert Repo.get(Project, sandbox.id).parent_id == parent.id
    end

    test "change_project/1 returns a project changeset" do
      project = project_fixture()
      assert %Ecto.Changeset{} = Projects.change_project(project)
    end

    test "get_projects_for_user/1 won't get scheduled for deletion projects" do
      user = user_fixture()

      project_1 =
        project_fixture(project_users: [%{user_id: user.id}])
        |> Repo.reload()

      project_fixture(
        project_users: [%{user_id: user.id}],
        scheduled_deletion: Timex.now()
      )
      |> Repo.reload()

      assert [project_1] == Projects.get_projects_for_user(user)
    end

    test "get projects for a given user" do
      user = user_fixture()
      other_user = user_fixture()

      project_1 =
        project_fixture(
          project_users: [%{user_id: user.id}, %{user_id: other_user.id}]
        )
        |> Repo.reload()

      project_2 =
        project_fixture(project_users: [%{user_id: user.id}])
        |> Repo.reload()

      user_projects = Projects.get_projects_for_user(user)
      assert project_1 in user_projects
      assert project_2 in user_projects
      assert [project_1] == Projects.get_projects_for_user(other_user)
    end

    test "get_project_tree_for_user/1 returns empty for a user with no memberships" do
      user = user_fixture()
      _other_project = project_fixture()

      assert Projects.get_project_tree_for_user(user) == []
    end

    test "get_project_tree_for_user/1 does not cascade visibility from a root owner to descendants the owner has no row on" do
      owner = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: owner.id, role: :owner}])

      _sandbox = insert(:project, parent: root)
      _nested = insert(:project, parent: insert(:project, parent: root))

      ids =
        owner
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)

      assert ids == [root.id]
    end

    test "get_project_tree_for_user/1 hides descendants the user has no project_users row on" do
      editor = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: editor.id, role: :editor}])

      visible_sandbox =
        insert(:project,
          parent: root,
          project_users: [%{user: editor, role: :viewer}]
        )

      _hidden_sandbox = insert(:project, parent: root)

      ids =
        editor
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == Enum.sort([root.id, visible_sandbox.id])
    end

    test "get_project_tree_for_user/1 ignores superuser role and shows only projects with direct membership" do
      superuser = insert(:user, role: :superuser)

      root =
        project_fixture(project_users: [%{user_id: superuser.id, role: :viewer}])

      _sandbox = insert(:project, parent: root)

      ids =
        superuser
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)

      assert ids == [root.id]
    end

    test "get_project_tree_for_user/1 shows support users only the projects whose own allow_support_access is true" do
      support_user = insert(:user, support_user: true)

      root = insert(:project, allow_support_access: true)

      flagged_sandbox =
        insert(:project, parent: root, allow_support_access: true)

      _unflagged_sandbox =
        insert(:project, parent: root, allow_support_access: false)

      ids =
        support_user
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == Enum.sort([root.id, flagged_sandbox.id])
    end

    test "get_project_tree_for_user/1 prunes an active descendant whose intermediate ancestor was scheduled for deletion outside the cascade" do
      user = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: user.id, role: :owner}])

      middle = insert(:project, parent: root)

      active_leaf =
        insert(:project,
          parent: middle,
          project_users: [%{user: user, role: :viewer}]
        )

      Repo.update_all(
        from(p in Project, where: p.id == ^middle.id),
        set: [
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        ]
      )

      ids =
        user
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == [root.id]
      refute middle.id in ids
      refute active_leaf.id in ids
    end

    test "get_project_tree_for_user/1 prunes the subtree under a scheduled ancestor" do
      user = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: user.id, role: :owner}])

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      scheduled_branch =
        insert(:project, parent: root, scheduled_deletion: now)

      _scheduled_leaf =
        insert(:project,
          parent: scheduled_branch,
          scheduled_deletion: now
        )

      active_branch =
        insert(:project,
          parent: root,
          project_users: [%{user: user, role: :viewer}]
        )

      ids =
        user
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == Enum.sort([root.id, active_branch.id])
    end

    test "get_project_tree_for_user/1 surfaces a sandbox the user is a direct member of, even with no role on its absolute root" do
      user = user_fixture()

      root = insert(:project, name: "absolute-root")
      _middle = insert(:project, name: "middle", parent: root)

      sandbox =
        insert(:project,
          name: "deep-sandbox",
          parent: root,
          project_users: [%{user: user, role: :owner}]
        )

      leaf =
        insert(:project,
          name: "deep-leaf",
          parent: sandbox,
          project_users: [%{user: user, role: :viewer}]
        )

      ids =
        user
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids == Enum.sort([sandbox.id, leaf.id])
      refute root.id in ids
    end

    test "get_project_tree_for_user/1 reparents a visible descendant onto its nearest visible ancestor when intermediates are hidden" do
      user = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: user.id, role: :editor}])

      hidden_middle = insert(:project, parent: root)

      nested_member =
        insert(:project,
          parent: hidden_middle,
          project_users: [%{user: user, role: :viewer}]
        )

      projects = Projects.get_project_tree_for_user(user)
      by_id = Map.new(projects, &{&1.id, &1})

      assert Map.has_key?(by_id, root.id)
      assert Map.has_key?(by_id, nested_member.id)
      refute Map.has_key?(by_id, hidden_middle.id)

      assert by_id[root.id].parent_id == nil
      assert by_id[nested_member.id].parent_id == root.id
    end

    test "get_project_tree_for_user/1 reparents a directly-visible grandchild onto the root when the intermediate is hidden" do
      user = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: user.id, role: :owner}])

      middle = insert(:project, parent: root)

      grandchild =
        insert(:project,
          parent: middle,
          project_users: [%{user: user, role: :viewer}]
        )

      projects = Projects.get_project_tree_for_user(user)
      ids = Enum.map(projects, & &1.id)
      by_id = Map.new(projects, &{&1.id, &1})

      assert Enum.count(ids, &(&1 == root.id)) == 1
      assert Enum.count(ids, &(&1 == grandchild.id)) == 1
      refute Map.has_key?(by_id, middle.id)

      assert by_id[root.id].parent_id == nil
      assert by_id[grandchild.id].parent_id == root.id
    end

    test "get_project_tree_for_user/1 reparents past two consecutive hidden intermediates" do
      user = user_fixture()

      root =
        project_fixture(project_users: [%{user_id: user.id, role: :owner}])

      hidden_a = insert(:project, parent: root)
      hidden_b = insert(:project, parent: hidden_a)

      deep_visible =
        insert(:project,
          parent: hidden_b,
          project_users: [%{user: user, role: :viewer}]
        )

      projects = Projects.get_project_tree_for_user(user)
      ids = Enum.map(projects, & &1.id)
      by_id = Map.new(projects, &{&1.id, &1})

      assert Enum.count(ids, &(&1 == root.id)) == 1
      assert Enum.count(ids, &(&1 == deep_visible.id)) == 1
      refute Map.has_key?(by_id, hidden_a.id)
      refute Map.has_key?(by_id, hidden_b.id)

      assert by_id[deep_visible.id].parent_id == root.id
    end

    test "get_project_tree_for_user/1 shadows a sandbox membership under a support-access root for a support user" do
      support_user = insert(:user, support_user: true)

      root = insert(:project, allow_support_access: true)

      sandbox =
        insert(:project,
          parent: root,
          project_users: [%{user: support_user, role: :viewer}]
        )

      projects = Projects.get_project_tree_for_user(support_user)
      ids = Enum.map(projects, & &1.id)
      by_id = Map.new(projects, &{&1.id, &1})

      assert Enum.count(ids, &(&1 == root.id)) == 1
      assert Enum.count(ids, &(&1 == sandbox.id)) == 1

      assert by_id[root.id].parent_id == nil
      assert by_id[sandbox.id].parent_id == root.id
    end

    test "get_project_tree_for_user/1 surfaces only directly-accessible projects across multiple workspaces" do
      user = user_fixture()

      admin_root =
        project_fixture(project_users: [%{user_id: user.id, role: :admin}])

      _admin_sandbox = insert(:project, parent: admin_root)

      editor_root =
        project_fixture(project_users: [%{user_id: user.id, role: :editor}])

      editor_visible =
        insert(:project,
          parent: editor_root,
          project_users: [%{user: user, role: :viewer}]
        )

      _editor_hidden = insert(:project, parent: editor_root)

      ids =
        user
        |> Projects.get_project_tree_for_user()
        |> Enum.map(& &1.id)
        |> Enum.sort()

      assert ids ==
               Enum.sort([
                 admin_root.id,
                 editor_root.id,
                 editor_visible.id
               ])
    end

    test "get_project_user_role/2" do
      user_1 = user_fixture()
      user_2 = user_fixture()

      project =
        project_fixture(
          project_users: [
            %{user_id: user_1.id, role: :admin},
            %{user_id: user_2.id, role: :editor}
          ]
        )
        |> Repo.reload()

      assert Projects.get_project_user_role(user_1, project) == :admin
      assert Projects.get_project_user_role(user_2, project) == :editor
    end

    test "schedule_project_deletion/1 schedules a project for deletion and notify all project users via email." do
      user_1 = insert(:user, email: "user_1@openfn.org", first_name: "user_1")
      user_2 = insert(:user, email: "user_2@openfn.org", first_name: "user_2")

      project =
        insert(:project,
          name: "project-to-delete",
          project_users: [%{user: user_1}, %{user: user_2}]
        )

      assert project.scheduled_deletion == nil

      Projects.schedule_project_deletion(project)

      admin_email = Lightning.Config.instance_admin_email()

      actual_deletion_date =
        Lightning.Config.purge_deleted_after_days()
        |> Lightning.Helpers.actual_deletion_date()
        |> Lightning.Helpers.format_date("%F at %T")

      for user <- [user_1, user_2] do
        email = %Email{
          subject: "Project scheduled for deletion",
          to: [Swoosh.Email.Recipient.format(user)],
          from:
            {Lightning.Config.email_sender_name(),
             Lightning.Config.instance_admin_email()},
          text_body: """
          Hi #{user.first_name},

          Your OpenFn project "#{project.name}" has been scheduled for deletion.

          All of the workflows in this project have been disabled, and it's associated resources will be deleted on #{actual_deletion_date}.

          If you don't want this project deleted, please email #{admin_email} as soon as possible.

          OpenFn
          """
        }

        assert_email_sent(email)
      end

      project = Repo.reload!(project)
      assert project.scheduled_deletion != nil
    end

    test "schedule_project_deletion/1 schedules a project for deletion to now when purge_deleted_after_days is nil" do
      Mox.stub(Lightning.MockConfig, :purge_deleted_after_days, fn -> nil end)

      %{project: project} = full_project_fixture()

      {:ok, %{scheduled_deletion: scheduled_deletion}} =
        Projects.schedule_project_deletion(project)

      assert Timex.diff(scheduled_deletion, Lightning.current_time(), :seconds) <=
               10
    end

    test "schedule_project_deletion/1 schedules a project for deletion to purge_deleted_after_days days from now" do
      days = Lightning.Config.purge_deleted_after_days()

      %{project: project} = full_project_fixture()

      project_triggers = Projects.project_triggers_query(project) |> Repo.all()

      assert Enum.all?(project_triggers, & &1.enabled)

      assert project.scheduled_deletion == nil

      now = Lightning.current_time() |> DateTime.add(-1, :second)
      {:ok, project} = Projects.schedule_project_deletion(project)

      project_triggers = Projects.project_triggers_query(project) |> Repo.all()

      assert Enum.all?(project_triggers, &(!&1.enabled))

      assert project.scheduled_deletion != nil
      assert Timex.diff(project.scheduled_deletion, now, :days) == days
    end

    # Scheduling deletion is the whole of the offboarding gate during the purge
    # window — it removes no membership row and revokes no token — so the
    # sessions it has to end only hear about it through this broadcast.
    test "schedule_project_deletion/1 broadcasts on the project's topic" do
      %{id: project_id} = project = insert(:project)

      assert :ok = Projects.Events.subscribe(project_id)

      assert {:ok, _project} = Projects.schedule_project_deletion(project)

      assert_receive %Projects.Events.ProjectDeletionScheduled{
        project_id: ^project_id
      }
    end

    test "schedule_project_deletion/1 stays quiet when the update fails" do
      project = insert(:project)

      assert :ok = Projects.Events.subscribe(project.id)

      # A project that is already gone cannot be stamped.
      Repo.delete!(project)

      assert_raise Ecto.StaleEntryError, fn ->
        Projects.schedule_project_deletion(project)
      end

      refute_received %Projects.Events.ProjectDeletionScheduled{}
    end

    test "cancel_scheduled_deletion/2" do
      project =
        project_fixture(
          scheduled_deletion:
            Lightning.current_time() |> DateTime.truncate(:second)
        )

      assert project.scheduled_deletion

      {:ok, project} = Projects.cancel_scheduled_deletion(project.id)

      refute project.scheduled_deletion
    end

    test "schedule deletion changeset" do
      project = project_fixture()

      errors =
        Project.deletion_changeset(project, %{
          "scheduled_deletion" => nil
        })
        |> errors_on()

      assert errors[:scheduled_deletion] == nil
    end
  end

  describe "visible_sandboxes/3" do
    setup do
      superuser = insert(:user, role: :superuser)
      user = insert(:user)
      other_user = insert(:user)

      root_project = insert(:project)
      root_project_owner = insert(:user)

      insert(:project_user,
        user: root_project_owner,
        project: root_project,
        role: :owner
      )

      sandbox = insert(:project, parent: root_project)

      sandbox_with_owner = insert(:project, parent: root_project)
      sandbox_owner = insert(:user)

      insert(:project_user,
        user: sandbox_owner,
        project: sandbox_with_owner,
        role: :owner
      )

      sandbox_with_admin = insert(:project, parent: root_project)
      sandbox_admin = insert(:user)

      insert(:project_user,
        user: sandbox_admin,
        project: sandbox_with_admin,
        role: :admin
      )

      root_project = Repo.preload(root_project, :project_users)
      sandbox = Repo.preload(sandbox, :project_users)
      sandbox_with_owner = Repo.preload(sandbox_with_owner, :project_users)
      sandbox_with_admin = Repo.preload(sandbox_with_admin, :project_users)

      %{
        superuser: superuser,
        user: user,
        other_user: other_user,
        root_project: root_project,
        root_project_owner: root_project_owner,
        sandbox: sandbox,
        sandbox_with_owner: sandbox_with_owner,
        sandbox_owner: sandbox_owner,
        sandbox_with_admin: sandbox_with_admin,
        sandbox_admin: sandbox_admin
      }
    end

    test "superuser role alone returns no sandboxes", %{
      superuser: superuser,
      sandbox: sandbox,
      sandbox_with_owner: sandbox_with_owner,
      sandbox_with_admin: sandbox_with_admin
    } do
      sandboxes = [sandbox, sandbox_with_owner, sandbox_with_admin]

      assert Projects.visible_sandboxes(sandboxes, superuser) == []
    end

    test "root project owner with no row on a sandbox does not see it", %{
      root_project_owner: owner,
      sandbox: sandbox,
      sandbox_with_owner: sandbox_with_owner,
      sandbox_with_admin: sandbox_with_admin
    } do
      sandboxes = [sandbox, sandbox_with_owner, sandbox_with_admin]

      assert Projects.visible_sandboxes(sandboxes, owner) == []
    end

    test "root project admin with no row on a sandbox does not see it", %{
      user: user,
      root_project: root_project,
      sandbox: sandbox,
      sandbox_with_owner: sandbox_with_owner,
      sandbox_with_admin: sandbox_with_admin
    } do
      insert(:project_user, user: user, project: root_project, role: :admin)
      sandboxes = [sandbox, sandbox_with_owner, sandbox_with_admin]

      assert Projects.visible_sandboxes(sandboxes, user) == []
    end

    test "root project editor only sees sandboxes they are a member of", %{
      user: user,
      root_project: root_project,
      sandbox: sandbox,
      sandbox_with_owner: sandbox_with_owner,
      sandbox_with_admin: sandbox_with_admin
    } do
      insert(:project_user, user: user, project: root_project, role: :editor)
      insert(:project_user, user: user, project: sandbox, role: :viewer)

      sandbox = Repo.preload(sandbox, :project_users, force: true)

      visible =
        Projects.visible_sandboxes(
          [sandbox, sandbox_with_owner, sandbox_with_admin],
          user
        )

      assert Enum.map(visible, & &1.id) == [sandbox.id]
    end

    test "user with no role on the root sees only sandboxes they belong to",
         %{
           sandbox_owner: sandbox_owner,
           sandbox: sandbox,
           sandbox_with_owner: sandbox_with_owner,
           sandbox_with_admin: sandbox_with_admin
         } do
      visible =
        Projects.visible_sandboxes(
          [sandbox, sandbox_with_owner, sandbox_with_admin],
          sandbox_owner
        )

      assert Enum.map(visible, & &1.id) == [sandbox_with_owner.id]
    end

    test "user with no role anywhere sees no sandboxes", %{
      other_user: other_user,
      sandbox: sandbox,
      sandbox_with_owner: sandbox_with_owner,
      sandbox_with_admin: sandbox_with_admin
    } do
      assert Projects.visible_sandboxes(
               [sandbox, sandbox_with_owner, sandbox_with_admin],
               other_user
             ) == []
    end

    test "support user sees a sandbox whose own allow_support_access is true" do
      support_user = insert(:user, support_user: true)
      root = insert(:project, allow_support_access: true)

      sandbox_a =
        insert(:project, parent: root, allow_support_access: true)

      sandbox_b =
        insert(:project, parent: root, allow_support_access: true)

      sandbox_a = Repo.preload(sandbox_a, :project_users)
      sandbox_b = Repo.preload(sandbox_b, :project_users)

      assert Projects.visible_sandboxes([sandbox_a, sandbox_b], support_user) ==
               [sandbox_a, sandbox_b]
    end

    test "support user does not see a sandbox whose own allow_support_access is false, even when the root allows it" do
      support_user = insert(:user, support_user: true)
      root = insert(:project, allow_support_access: true)

      sandbox =
        insert(:project, parent: root, allow_support_access: false)

      sandbox = Repo.preload(sandbox, :project_users)

      assert Projects.visible_sandboxes([sandbox], support_user) == []
    end

    test "raises ArgumentError when a sandbox's project_users are not preloaded" do
      user = insert(:user)
      root = insert(:project)
      sandbox = insert(:project, parent: root)

      assert_raise ArgumentError, ~r/project_users.*preloaded.*sandbox/, fn ->
        Projects.visible_sandboxes([sandbox], user)
      end
    end
  end

  describe "export_project/4 as yaml (v2 portability format):" do
    test "works on project with no workflows" do
      project = project_fixture(name: "newly-created-project")

      {:ok, generated_yaml} =
        Projects.export_project(:yaml, project.id, nil, :v2)

      # v2 emits the spec-required `id` (hyphenated) plus `name` and
      # `schema_version`, and omits empty top-level sections rather than
      # emitting `null`.
      # v2 emits the spec-required `id` (hyphenated), `name`, and the
      # portability `schema_version`. Empty top-level sections are omitted
      # rather than emitted as `null`.
      assert generated_yaml ==
               "id: newly-created-project\nname: newly-created-project\nschema_version: '4.0'\n"
    end

    test "adds quotes to values with special characters" do
      project = insert(:project, name: "project: 1")

      workflow_with_bad_name =
        insert(:simple_workflow, project: project, name: "workflow: 1")

      workflow_with_good_name =
        insert(:simple_workflow, project: project, name: "workflow 2")

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v2)

      # YAML-unsafe values are wrapped in single quotes.
      assert generated_yaml =~ ~s(name: '#{project.name}')
      assert generated_yaml =~ ~s(name: '#{workflow_with_bad_name.name}')

      # The good name has no specials, so no value-quoting.
      refute generated_yaml =~ ~s(name: '#{workflow_with_good_name.name}')
      assert generated_yaml =~ "name: #{workflow_with_good_name.name}"

      # The two workflows are emitted under hyphenated keys in the
      # `workflows:` map. The bad name produces a YAML-unsafe key
      # (`workflow:-1`) — its name field round-trips correctly via the
      # quoted value above, and we sanity-check that both workflow
      # `name:` lines appear in the serialized output.
      assert generated_yaml =~ ~s(name: '#{workflow_with_bad_name.name}')
      assert generated_yaml =~ "name: #{workflow_with_good_name.name}"
    end

    test "js_expressions edge conditions are made multiline" do
      project = insert(:project, name: "project 1")

      trigger =
        build(:trigger,
          type: :webhook,
          enabled: true
        )

      job =
        build(:job,
          body: ~s[fn(state => { return {...state, extra: "data"} })]
        )

      js_expression = "!state.data && !state.data"

      build(:workflow, name: "workflow 1", project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job},
        condition_type: :js_expression,
        condition_expression: js_expression
      )
      |> insert()

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v2)

      # Per the portability spec, `condition` IS the JS body. Single-line
      # bodies emit as a quoted scalar; the old `condition: js_expression`
      # discriminator + sibling `expression:` field is gone.
      assert generated_yaml =~ "condition: '#{js_expression}'"
      refute generated_yaml =~ "condition: js_expression"
    end

    test "project descriptions with multiline and special characters are correctly represented" do
      project =
        insert(:project,
          name: "project_multiline_special",
          description: """
          This is a multiline description.
          It includes special characters: :, #, &, *, ?, |, -, <, >, =, !, %, @, *, &, ?.
          Also, YAML indicators: *alias, &anchor, ?key, !tag.
          Line breaks and special characters should be preserved.
          """
        )

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v2)

      expected_yaml = """
      name: project_multiline_special
      schema_version: '4.0'
      description: |
        This is a multiline description.
        It includes special characters: :, #, &, *, ?, |, -, <, >, =, !, %, @, *, &, ?.
        Also, YAML indicators: *alias, &anchor, ?key, !tag.
        Line breaks and special characters should be preserved.
      """

      assert generated_yaml =~ expected_yaml
    end

    test "projects with empty and nil descriptions are correctly represented" do
      project_empty =
        insert(:project, name: "project_empty_description", description: "")

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project_empty.id, nil, :v2)

      # v2 elides empty/nil description rather than emitting `description: |`
      # (project name still contains the substring "description").
      refute generated_yaml =~ "description: "
      refute generated_yaml =~ "description:\n"
      assert generated_yaml =~ "name: project_empty_description"

      project_nil =
        insert(:project, name: "project_nil_description", description: nil)

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project_nil.id, nil, :v2)

      refute generated_yaml =~ "description: "
      refute generated_yaml =~ "description:\n"
      assert generated_yaml =~ "name: project_nil_description"
    end

    test "channels are included in the export with their destination credential" do
      user = insert(:user, email: "channel-user@lightning.com")
      credential = insert(:credential, name: "channel-cred", user: user)

      project = insert(:project, name: "project-with-channel")

      project_credential =
        insert(:project_credential, project: project, credential: credential)

      channel =
        insert(:channel,
          project: project,
          name: "my-channel",
          destination_url: "https://example.com/destination",
          enabled: true
        )

      insert(:channel_auth_method,
        channel: channel,
        role: :destination,
        webhook_auth_method: nil,
        project_credential: project_credential
      )

      channel_only_name =
        insert(:channel,
          project: project,
          name: "no-cred-channel",
          destination_url: "https://example.com/other",
          enabled: false
        )

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v2)

      assert generated_yaml =~ """
             channels:
               - name: my-channel
                 destination_url: 'https://example.com/destination'
                 enabled: true
                 destination_credential: channel-user@lightning.com|channel-cred
               - name: #{channel_only_name.name}
                 destination_url: 'https://example.com/other'
                 enabled: false
                 destination_credential: null
             """
    end

    test "webhook_response_config is included in the export" do
      project = insert(:project, name: "project 1")

      trigger =
        build(:trigger,
          type: :webhook,
          enabled: true,
          webhook_reply: :after_completion,
          webhook_response_config:
            build(:webhook_response_config,
              success_code: 200,
              error_code: 500
            )
        )

      job =
        build(:job,
          body: ~s[fn(state => state)]
        )

      build(:workflow, name: "workflow 1", project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, condition_type: :always)
      |> insert()

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v2)

      expected_trigger_yaml =
        """
              - id: webhook
                name: webhook
                enabled: true
                type: webhook
                webhook_reply: after_completion
                webhook_response_config:
                  success_code: 200
                  error_code: 500
        """

      assert generated_yaml =~ expected_trigger_yaml
    end

    test "webhook_response_config is omitted when it's is nil" do
      project = insert(:project, name: "project 2")

      trigger = build(:trigger, type: :webhook, enabled: true)

      job = build(:job, body: ~s[fn(state => state)])

      build(:workflow, name: "workflow 1", project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, condition_type: :always)
      |> insert()

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v2)

      refute generated_yaml =~ "webhook_response_config"
    end

    test "exports canonical project in v2 format" do
      project =
        canonical_project_fixture(
          name: "a-test-project",
          description: "This is only a test"
        )

      {:ok, generated_yaml} =
        Projects.export_project(:yaml, project.id, nil, :v2)

      # Top-level project metadata (id is the hyphenated name; name is the
      # human label).
      assert generated_yaml =~ "id: a-test-project"
      assert generated_yaml =~ "name: a-test-project"
      assert generated_yaml =~ "description:"
      assert generated_yaml =~ "This is only a test"

      # Spec: `workflows: WorkflowSpec[]` — sequence items, not keyed map.
      assert generated_yaml =~ ~r/^workflows:/m
      assert generated_yaml =~ ~r/^\s*- id: workflow-1/m
      assert generated_yaml =~ ~r/^\s*- id: workflow-2/m

      # v2 shape: workflows nest a `steps:` array, not v1 `jobs:`/`edges:`.
      assert generated_yaml =~ ~r/^\s*steps:/m
      refute generated_yaml =~ ~r/^\s*jobs:/m
      refute generated_yaml =~ ~r/^\s*edges:/m

      # Step ids and trigger types are emitted at the step level.
      assert generated_yaml =~ "id: webhook-job"
      assert generated_yaml =~ "id: on-success"
      assert generated_yaml =~ "id: on-fail"
      assert generated_yaml =~ "type: webhook"
      assert generated_yaml =~ "type: cron"

      # Spec: `cron_expression` is a flat field on the trigger.
      assert generated_yaml =~ "cron_expression: '0 23 * * *'"

      # Collections and credentials are exported.
      assert generated_yaml =~ "cannonical-collection"
    end
  end

  describe "export_project/4 as yaml (v1 legacy format):" do
    test "exports a snapshot taken when a removed trigger type still existed" do
      # Snapshots keep the trigger type they were taken with. The Kafka trigger
      # is gone, but a snapshot from before it went still says :kafka, and
      # exporting that version must not fall through an unmatched clause and
      # take the whole export down.
      project = insert(:project, name: "has-history")

      %{triggers: [trigger]} =
        workflow =
        insert(:simple_workflow, project: project, name: "old-workflow")

      {:ok, snapshot} = Lightning.Workflows.Snapshot.create(workflow)

      # Rewrite the stored snapshot the way an older release would have left it.
      snapshot
      |> Ecto.Changeset.change(%{
        triggers: [
          %{
            id: trigger.id,
            type: :kafka,
            enabled: false,
            inserted_at: trigger.inserted_at,
            updated_at: trigger.updated_at
          }
        ]
      })
      |> Repo.update!()

      assert {:ok, yaml} =
               Projects.export_project(:yaml, project.id, [snapshot.id], :v1)

      # The workflow name comes from the node, so asserting only that would hold
      # even if the trigger were dropped or written under the wrong key. Pin the
      # trigger itself: it is emitted, and emitted as what it was.
      assert yaml =~ "old-workflow"
      assert yaml =~ "triggers:"
      assert yaml =~ "kafka"
    end

    test "works on project with no workflows" do
      project = project_fixture(name: "newly-created-project")

      expected_yaml =
        "name: newly-created-project\ndescription: null\ncollections: null\nchannels: null\ncredentials: null\nworkflows: null"

      {:ok, generated_yaml} =
        Projects.export_project(:yaml, project.id, nil, :v1)

      assert generated_yaml == expected_yaml
    end

    test "includes a webhook's custom path, and omits it when unset" do
      project = insert(:project, name: "et-emr")
      workflow = insert(:workflow, project: project, name: "facility 1")

      insert(:trigger,
        workflow: workflow,
        type: :webhook,
        enabled: true,
        custom_path: "et-emr-facility-001"
      )

      assert {:ok, yaml} = Projects.export_project(:yaml, project.id, nil, :v1)
      assert yaml =~ "custom_path: 'et-emr-facility-001'"

      bare_project = insert(:project, name: "bare")
      bare_workflow = insert(:workflow, project: bare_project, name: "w")
      insert(:trigger, workflow: bare_workflow, type: :webhook, enabled: true)

      assert {:ok, bare_yaml} =
               Projects.export_project(:yaml, bare_project.id, nil, :v1)

      refute bare_yaml =~ "custom_path"
    end

    test "quotes an all-digit path so it survives a round trip" do
      project = insert(:project, name: "digits")
      workflow = insert(:workflow, project: project, name: "w")

      insert(:trigger,
        workflow: workflow,
        type: :webhook,
        enabled: true,
        custom_path: "12345"
      )

      assert {:ok, yaml} = Projects.export_project(:yaml, project.id, nil, :v1)

      # Unquoted it parses back as an integer and the whole deploy fails.
      assert yaml =~ "custom_path: '12345'"
    end

    test "omits a legacy path that would fail a deploy elsewhere" do
      project = insert(:project, name: "legacy")
      workflow = insert(:workflow, project: project, name: "w")
      trigger = insert(:trigger, workflow: workflow, type: :webhook)

      {1, _} =
        Lightning.Repo.update_all(
          from(t in Lightning.Workflows.Trigger, where: t.id == ^trigger.id),
          set: [custom_path: "orders.v1"]
        )

      assert {:ok, yaml} = Projects.export_project(:yaml, project.id, nil, :v1)
      refute yaml =~ "orders.v1"
    end

    test "adds quotes to values with special charaters" do
      project = insert(:project, name: "project: 1")

      workflow_with_bad_name =
        insert(:simple_workflow, project: project, name: "workflow: 1")

      workflow_with_good_name =
        insert(:simple_workflow, project: project, name: "workflow 2")

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v1)

      assert generated_yaml =~ ~s(name: '#{project.name}')
      assert generated_yaml =~ ~s(name: '#{workflow_with_bad_name.name}')
      # key is quoted
      assert generated_yaml =~
               ~s("#{String.replace(workflow_with_bad_name.name, " ", "-")}")

      refute generated_yaml =~ ~s(name: '#{workflow_with_good_name.name}')
      assert generated_yaml =~ "name: #{workflow_with_good_name.name}"

      # key is not quoted
      refute generated_yaml =~
               ~s("#{String.replace(workflow_with_good_name.name, " ", "-")}")
    end

    test "js_expressions edge conditions are made multiline" do
      project = insert(:project, name: "project 1")

      trigger =
        build(:trigger,
          type: :webhook,
          enabled: true
        )

      job =
        build(:job,
          body: ~s[fn(state => { return {...state, extra: "data"} })]
        )

      js_expression = "!state.data && !state.data"

      build(:workflow, name: "workflow 1", project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job},
        condition_type: :js_expression,
        condition_expression: js_expression
      )
      |> insert()

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v1)

      assert generated_yaml =~
               "condition_expression: |\n          #{js_expression}"
    end

    test "project descriptions with multiline and special characters are correctly represented" do
      project =
        insert(:project,
          name: "project_multiline_special",
          description: """
          This is a multiline description.
          It includes special characters: :, #, &, *, ?, |, -, <, >, =, !, %, @, *, &, ?.
          Also, YAML indicators: *alias, &anchor, ?key, !tag.
          Line breaks and special characters should be preserved.
          """
        )

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v1)

      expected_yaml = """
      name: project_multiline_special
      description: |
        This is a multiline description.
        It includes special characters: :, #, &, *, ?, |, -, <, >, =, !, %, @, *, &, ?.
        Also, YAML indicators: *alias, &anchor, ?key, !tag.
        Line breaks and special characters should be preserved.
      """

      assert generated_yaml =~ expected_yaml
    end

    test "projects with empty and nil descriptions are correctly represented" do
      project_empty =
        insert(:project, name: "project_empty_description", description: "")

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project_empty.id, nil, :v1)

      expected_yaml = """
      name: project_empty_description
      description: |
      """

      assert generated_yaml =~ expected_yaml

      project_nil =
        insert(:project, name: "project_nil_description", description: nil)

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project_nil.id, nil, :v1)

      expected_yaml = """
      name: project_nil_description
      description: null
      """

      assert generated_yaml =~ expected_yaml
    end

    test "channels are included in the export with their destination credential" do
      user = insert(:user, email: "channel-user@lightning.com")
      credential = insert(:credential, name: "channel-cred", user: user)

      project = insert(:project, name: "project-with-channel")

      project_credential =
        insert(:project_credential, project: project, credential: credential)

      channel =
        insert(:channel,
          project: project,
          name: "my-channel",
          destination_url: "https://example.com/destination",
          enabled: true
        )

      insert(:channel_auth_method,
        channel: channel,
        role: :destination,
        webhook_auth_method: nil,
        project_credential: project_credential
      )

      channel_only_name =
        insert(:channel,
          project: project,
          name: "no-cred-channel",
          destination_url: "https://example.com/other",
          enabled: false
        )

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v1)

      assert generated_yaml =~ """
             channels:
               my-channel:
                 name: my-channel
                 destination_url: 'https://example.com/destination'
                 enabled: true
                 destination_credential: channel-user@lightning.com-channel-cred
               no-cred-channel:
                 name: #{channel_only_name.name}
                 destination_url: 'https://example.com/other'
                 enabled: false
                 destination_credential: null
             """
    end

    test "webhook_response_config is included in the export" do
      project = insert(:project, name: "project 1")

      trigger =
        build(:trigger,
          type: :webhook,
          enabled: true,
          webhook_reply: :after_completion,
          webhook_response_config:
            build(:webhook_response_config,
              success_code: 200,
              error_code: 500
            )
        )

      job =
        build(:job,
          body: ~s[fn(state => state)]
        )

      build(:workflow, name: "workflow 1", project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, condition_type: :always)
      |> insert()

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v1)

      expected_trigger_yaml =
        """
            triggers:
              webhook:
                type: webhook
                webhook_reply: after_completion
                webhook_response_config:
                  success_code: 200
                  error_code: 500
                enabled: true
        """

      assert generated_yaml =~ expected_trigger_yaml
    end

    test "webhook_response_config is omitted when it's is nil" do
      project = insert(:project, name: "project 2")

      trigger = build(:trigger, type: :webhook, enabled: true)

      job = build(:job, body: ~s[fn(state => state)])

      build(:workflow, name: "workflow 1", project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, condition_type: :always)
      |> insert()

      assert {:ok, generated_yaml} =
               Projects.export_project(:yaml, project.id, nil, :v1)

      refute generated_yaml =~ "webhook_response_config"
    end

    test "exports canonical project" do
      project =
        canonical_project_fixture(
          name: "a-test-project",
          description: "This is only a test"
        )

      expected_yaml =
        File.read!("test/fixtures/canonical_project.yaml") |> String.trim()

      {:ok, generated_yaml} =
        Projects.export_project(:yaml, project.id, nil, :v1)

      assert generated_yaml == expected_yaml
    end
  end

  describe "delete_project_dataclips/2" do
    test "deletes every dataclip in the project across several batches" do
      project = insert(:project)
      other = insert(:dataclip)

      dataclips = for _ <- 1..5, do: insert(:dataclip, project: project)

      assert :ok = Projects.delete_project_dataclips(project, 2)

      for dataclip <- dataclips, do: refute(Repo.get(Dataclip, dataclip.id))
      assert Repo.get(Dataclip, other.id)
    end
  end

  describe "list_projects_having_history_retention/0" do
    test "returns a list of projects having history_retention_period set" do
      project_1 = insert(:project, history_retention_period: 7)
      _project_2 = insert(:project, history_retention_period: nil)

      assert [project_1] == Projects.list_projects_having_history_retention()
    end
  end

  describe "list_project_admin_emails/1" do
    test "lists emails for users with admin or owner roles in the project" do
      project = insert(:project)

      owner =
        insert(:project_user, project: project, role: :owner, user: build(:user))

      admin =
        insert(:project_user, project: project, role: :admin, user: build(:user))

      editor =
        insert(:project_user,
          project: project,
          role: :editor,
          user: build(:user)
        )

      viewer =
        insert(:project_user,
          project: project,
          role: :viewer,
          user: build(:user)
        )

      emails = Projects.list_project_admin_emails(project.id)

      assert owner.user.email in emails
      assert admin.user.email in emails

      refute editor.user.email in emails
      refute viewer.user.email in emails
    end
  end

  describe "The default Oban function Projects.perform/1" do
    test "removes all projects past deletion date when called with type 'purge_deleted'" do
      project_to_delete =
        project_fixture(
          scheduled_deletion:
            Lightning.current_time() |> Timex.shift(seconds: -10)
        )

      not_to_delete =
        project_fixture(
          scheduled_deletion:
            Lightning.current_time() |> Timex.shift(seconds: 10)
        )

      count_before = Repo.all(Project) |> Enum.count()

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "purge_deleted"}})

      assert Repo.aggregate(Project, :count) == count_before - 1

      refute Repo.get(Project, project_to_delete.id)
      assert Repo.get(Project, not_to_delete.id)
    end

    test "no-ops when the per-project purge target was already cascaded" do
      missing_id = Ecto.UUID.generate()

      assert :ok =
               Projects.perform(%Oban.Job{
                 args: %{"project_id" => missing_id, "type" => "purge_deleted"}
               })
    end

    test "reports a failure instead of returning :ok when the purge can't complete" do
      project =
        project_fixture(
          scheduled_deletion:
            Lightning.current_time() |> Timex.shift(seconds: -10)
        )

      insert(:project_file, project: project, path: undeletable_path(project))

      assert {:error, %Ecto.Changeset{}} =
               Projects.perform(%Oban.Job{
                 args: %{"project_id" => project.id, "type" => "purge_deleted"}
               })

      assert Repo.get(Project, project.id)
    end
  end

  describe "Projects.perform/1 for data retention periods" do
    test "deletes history for workorders based on last_activity" do
      project = insert(:project, history_retention_period: 7)

      %{triggers: [trigger], jobs: [job | _rest]} =
        workflow = insert(:simple_workflow, project: project, lock_version: 3)

      now = Lightning.current_time()

      snapshot_to_delete = insert(:snapshot, workflow: workflow, lock_version: 1)
      snapshot_to_keep = insert(:snapshot, workflow: workflow, lock_version: 2)
      latest_snapshot = insert(:snapshot, workflow: workflow, lock_version: 3)

      all_snapshots = [snapshot_to_delete, snapshot_to_keep, latest_snapshot]

      workorders_to_delete =
        Enum.map(1..12, fn i ->
          # this returns 0, 1 or 2
          snapshot_index = rem(i, 3)
          snapshot = Enum.at(all_snapshots, snapshot_index)

          insert(:workorder,
            workflow: workflow,
            last_activity: Timex.shift(now, days: -7),
            trigger: trigger,
            dataclip: build(:dataclip),
            snapshot: snapshot,
            runs: [
              build(:run,
                starting_trigger: trigger,
                dataclip: build(:dataclip),
                log_lines: [build(:log_line)],
                steps: [build(:step, job: job)]
              )
            ]
          )
        end)

      workorder_to_remain =
        insert(:workorder,
          workflow: workflow,
          last_activity: Timex.shift(now, days: -6),
          trigger: trigger,
          dataclip: build(:dataclip),
          snapshot: snapshot_to_keep,
          runs: [
            build(:run,
              starting_trigger: trigger,
              dataclip: build(:dataclip),
              log_lines: [build(:log_line)],
              steps: [build(:step, job: job)]
            )
          ]
        )

      assert :ok =
               Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      refute Repo.get(Snapshot, snapshot_to_delete.id)

      Enum.each(workorders_to_delete, fn workorder ->
        refute Repo.get(WorkOrder, workorder.id)
        run_to_delete = hd(workorder.runs)
        refute Repo.get(Run, run_to_delete.id)
        step_to_delete = hd(run_to_delete.steps)
        refute Repo.get(Step, step_to_delete.id)
        log_line_to_delete = hd(run_to_delete.log_lines)

        refute Repo.get_by(LogLine, id: log_line_to_delete.id)
      end)

      # remaining history
      assert Lightning.Repo.get(Lightning.WorkOrder, workorder_to_remain.id)
      run_to_remain = hd(workorder_to_remain.runs)
      assert Lightning.Repo.get(Lightning.Run, run_to_remain.id)
      step_to_remain = hd(run_to_remain.steps)
      assert Lightning.Repo.get(Lightning.Invocation.Step, step_to_remain.id)
      log_line_to_remain = hd(run_to_remain.log_lines)

      assert Lightning.Repo.get_by(
               Lightning.Invocation.LogLine,
               id: log_line_to_remain.id
             )

      # snapshot that is still in use
      assert workorder_to_remain.snapshot_id == snapshot_to_keep.id
      assert Repo.get(Snapshot, snapshot_to_keep.id)

      # latest snapshot is not deleted
      refute Repo.get_by(WorkOrder, snapshot_id: latest_snapshot.id)
      assert Repo.get(Snapshot, latest_snapshot.id)

      # extra checks. Jobs, Triggers, Workflows are not deleted
      assert Repo.get(Lightning.Workflows.Job, job.id)
      assert Repo.get(Lightning.Workflows.Trigger, trigger.id)
      assert Repo.get(Lightning.Workflows.Workflow, workflow.id)
    end

    test "deletes runs used as cron input sources" do
      project = insert(:project, history_retention_period: 7)

      %{triggers: [trigger], jobs: [job | _rest]} =
        workflow = insert(:simple_workflow, project: project)

      now = Lightning.current_time()
      snapshot = insert(:snapshot, workflow: workflow)

      # Mode A: trigger with cron_cursor_job_id: nil; run has final_dataclip_id set
      assert is_nil(trigger.cron_cursor_job_id)

      final_dataclip = insert(:dataclip, project: project)

      workorder_a =
        insert(:workorder,
          workflow: workflow,
          last_activity: Timex.shift(now, days: -8),
          trigger: trigger,
          dataclip: build(:dataclip),
          snapshot: snapshot,
          runs: [
            build(:run,
              state: :success,
              starting_trigger: trigger,
              dataclip: build(:dataclip),
              final_dataclip: final_dataclip,
              finished_at: Timex.shift(now, days: -8),
              steps: [build(:step, job: job)]
            )
          ]
        )

      # Mode B: trigger with cron_cursor_job_id pointing to a job;
      # run has a step with output_dataclip_id set
      {:ok, trigger} =
        trigger
        |> Ecto.Changeset.change(cron_cursor_job_id: job.id)
        |> Repo.update()

      output_dataclip = insert(:dataclip, project: project)

      workorder_b =
        insert(:workorder,
          workflow: workflow,
          last_activity: Timex.shift(now, days: -8),
          trigger: trigger,
          dataclip: build(:dataclip),
          snapshot: snapshot,
          runs: [
            build(:run,
              state: :success,
              starting_trigger: trigger,
              dataclip: build(:dataclip),
              finished_at: Timex.shift(now, days: -8),
              steps: [
                build(:step,
                  job: job,
                  exit_reason: "success",
                  output_dataclip: output_dataclip
                )
              ]
            )
          ]
        )

      assert :ok =
               Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      refute Repo.get(WorkOrder, workorder_a.id)
      refute Repo.get(Run, hd(workorder_a.runs).id)

      refute Repo.get(WorkOrder, workorder_b.id)
      refute Repo.get(Run, hd(workorder_b.runs).id)
    end

    test "does not incorrectly delete runs that reference older snapshots" do
      project = insert(:project, history_retention_period: 7)

      %{triggers: [trigger], jobs: [job | _rest]} =
        workflow = insert(:simple_workflow, project: project, lock_version: 3)

      now = Lightning.current_time()

      # Create multiple snapshots for the workflow
      older_snapshot = insert(:snapshot, workflow: workflow, lock_version: 1)
      unused_snapshot = insert(:snapshot, workflow: workflow, lock_version: 2)
      middle_snapshot = insert(:snapshot, workflow: workflow, lock_version: 3)
      current_snapshot = insert(:snapshot, workflow: workflow, lock_version: 4)

      # Create a workorder that should NOT be deleted (recent activity)
      # This workorder references the current snapshot
      workorder_to_keep =
        insert(:workorder,
          workflow: workflow,
          # Within retention period
          last_activity: Timex.shift(now, days: -5),
          trigger: trigger,
          dataclip: build(:dataclip),
          snapshot: current_snapshot,
          runs: []
        )

      # Create runs that reference older snapshots but belong to the workorder that should be kept
      # These runs should NOT be deleted because they are still accessible and referenced
      run_with_older_snapshot =
        insert(:run,
          work_order: workorder_to_keep,
          starting_trigger: trigger,
          dataclip: build(:dataclip),
          # References older snapshot!
          snapshot: older_snapshot,
          # Step also references older snapshot
          steps: [build(:step, job: job, snapshot: older_snapshot)]
        )

      run_with_middle_snapshot =
        insert(:run,
          work_order: workorder_to_keep,
          starting_trigger: trigger,
          dataclip: build(:dataclip),
          # References middle snapshot!
          snapshot: middle_snapshot,
          # Step also references middle snapshot
          steps: [build(:step, job: job, snapshot: middle_snapshot)]
        )

      # Run the data retention job
      assert :ok =
               Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      # The workorder should still exist (it has recent activity)
      assert Repo.get(WorkOrder, workorder_to_keep.id)

      # BUG: Currently these runs get deleted because their snapshots are considered "unused"
      # But they should still exist because they are part of an active workorder
      assert Repo.get(Run, run_with_older_snapshot.id),
             "Run referencing older snapshot should not be deleted via cascade deletion"

      assert Repo.get(Run, run_with_middle_snapshot.id),
             "Run referencing middle snapshot should not be deleted via cascade deletion"

      # The steps should also still exist
      step_with_older_snapshot = hd(run_with_older_snapshot.steps)
      step_with_middle_snapshot = hd(run_with_middle_snapshot.steps)

      assert Repo.get(Step, step_with_older_snapshot.id),
             "Step referencing older snapshot should not be deleted via cascade deletion"

      assert Repo.get(Step, step_with_middle_snapshot.id),
             "Step referencing middle snapshot should not be deleted via cascade deletion"

      # We should only have 3 snapshots left, despite creating 4
      assert Repo.all(Snapshot) |> Enum.count() == 3

      # The snapshots should also still exist because they are referenced by runs/steps
      assert Repo.get(Snapshot, older_snapshot.id),
             "Older snapshot should not be deleted because it's referenced by active runs"

      middle_snapshot = Repo.get(Snapshot, middle_snapshot.id)

      assert middle_snapshot,
             "Middle snapshot should not be deleted because it's referenced by active runs"

      error =
        assert_raise Ecto.ConstraintError, fn ->
          Repo.delete(middle_snapshot)
        end

      assert error.constraint == "runs_snapshot_id_fkey"
      assert error.message =~ "constraint error when attempting to delete"

      # The snapshot that was never used in a run and is not the latest should be deleted
      refute Repo.get(Snapshot, unused_snapshot.id)

      # The current snapshot should definitely still exist
      assert Repo.get(Snapshot, current_snapshot.id)
    end

    test "deletes orphaned dataclips correctly (comprehensive test for all association types)" do
      project = insert(:project, history_retention_period: 7)

      %{triggers: [trigger], jobs: [job | _rest]} =
        workflow = insert(:simple_workflow, project: project)

      now = Lightning.current_time()

      # Test comprehensive dataclip deletion based on all association types:
      # workorder, run, step input_dataclip, step output_dataclip

      # Create dataclips at different time periods
      pre_retention_dataclip_1 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -8)
        )

      pre_retention_dataclip_2 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -8)
        )

      pre_retention_dataclip_3 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -8)
        )

      pre_retention_dataclip_4 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -8)
        )

      post_retention_dataclip_1 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -6)
        )

      post_retention_dataclip_2 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -6)
        )

      post_retention_dataclip_3 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -6)
        )

      post_retention_dataclip_4 =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -6)
        )

      # Orphaned dataclips (not associated to anything)
      orphan_pre_retention_dataclip =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -8)
        )

      orphan_pre_retention_dataclip_having_name =
        insert(:dataclip,
          name: "some-name",
          project: project,
          inserted_at: Timex.shift(now, days: -8)
        )

      orphan_post_retention_dataclip =
        insert(:dataclip,
          project: project,
          inserted_at: Timex.shift(now, days: -6)
        )

      # Create old workorder that will be deleted
      workorder_to_delete =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          last_activity: Timex.shift(now, days: -8),
          # Test workorder association
          dataclip: post_retention_dataclip_1
        )

      run_to_delete =
        insert(:run,
          work_order: workorder_to_delete,
          starting_trigger: trigger,
          # Test run association
          dataclip: post_retention_dataclip_2
        )

      step_to_delete =
        insert(:step,
          runs: [run_to_delete],
          job: job,
          # Test step input association
          input_dataclip: post_retention_dataclip_3,
          # Test step output association
          output_dataclip: post_retention_dataclip_4
        )

      # Create recent workorder that will remain
      workorder_to_remain =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          last_activity: Timex.shift(now, days: -6),
          # This should protect the dataclip
          dataclip: pre_retention_dataclip_1
        )

      run_to_remain =
        insert(:run,
          work_order: workorder_to_remain,
          starting_trigger: trigger,
          # This should protect the dataclip
          dataclip: pre_retention_dataclip_2
        )

      step_to_remain =
        insert(:step,
          runs: [run_to_remain],
          job: job,
          # This should protect the dataclip
          input_dataclip: pre_retention_dataclip_3,
          # This should protect the dataclip
          output_dataclip: pre_retention_dataclip_4
        )

      assert :ok =
               Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      # Verify workorders/runs/steps deletion
      refute Repo.get(WorkOrder, workorder_to_delete.id)
      refute Repo.get(Run, run_to_delete.id)
      refute Repo.get(Step, step_to_delete.id)

      assert Repo.get(WorkOrder, workorder_to_remain.id)
      assert Repo.get(Run, run_to_remain.id)
      assert Repo.get(Step, step_to_remain.id)

      # Test 1: Workorder association protection
      # pre_retention_dataclip_1 should NOT be deleted (protected by workorder_to_remain)
      assert Repo.get(Dataclip, pre_retention_dataclip_1.id)

      # post_retention_dataclip_1 should NOT be deleted (recent timestamp, despite workorder deletion)
      assert Repo.get(Dataclip, post_retention_dataclip_1.id)

      # Test 2: Run association protection
      # pre_retention_dataclip_2 should NOT be deleted (protected by run_to_remain)
      assert Repo.get(Dataclip, pre_retention_dataclip_2.id)

      # post_retention_dataclip_2 should NOT be deleted (recent timestamp, despite run deletion)
      assert Repo.get(Dataclip, post_retention_dataclip_2.id)

      # Test 3: Step input association protection
      # pre_retention_dataclip_3 should NOT be deleted (protected by step_to_remain input)
      assert Repo.get(Dataclip, pre_retention_dataclip_3.id)

      # post_retention_dataclip_3 should NOT be deleted (recent timestamp, despite step deletion)
      assert Repo.get(Dataclip, post_retention_dataclip_3.id)

      # Test 4: Step output association protection
      # pre_retention_dataclip_4 should NOT be deleted (protected by step_to_remain output)
      assert Repo.get(Dataclip, pre_retention_dataclip_4.id)

      # post_retention_dataclip_4 should NOT be deleted (recent timestamp, despite step deletion)
      assert Repo.get(Dataclip, post_retention_dataclip_4.id)

      # Test 5: Orphaned dataclip cleanup
      # orphan_pre_retention_dataclip_having_name SHOULD NOT be deleted (despite being old it has a name)
      assert Repo.get(Dataclip, orphan_pre_retention_dataclip_having_name.id)
      # orphan_pre_retention_dataclip SHOULD be deleted (old and not referenced)
      refute Repo.get(Dataclip, orphan_pre_retention_dataclip.id)
      # orphan_post_retention_dataclip should NOT be deleted (recent timestamp)
      assert Repo.get(Dataclip, orphan_post_retention_dataclip.id)
    end

    test "does not wipe dataclips if history_retention_period is not set" do
      project =
        insert(:project,
          history_retention_period: nil,
          dataclip_retention_period: 10
        )

      dataclip =
        insert(:dataclip,
          project: project,
          request: %{star: "sadio mane"},
          type: :http_request,
          body: %{team: "senegal"},
          inserted_at: Timex.now() |> Timex.shift(days: -12)
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      dataclip = dataclip_with_body_and_request(dataclip)

      assert dataclip.request === %{"star" => "sadio mane"}
      assert dataclip.body === %{"team" => "senegal"}
      assert dataclip.wiped_at == nil
    end

    test "does not wipe dataclips within the retention period" do
      project =
        insert(:project,
          history_retention_period: 14,
          dataclip_retention_period: 10
        )

      dataclip_1 =
        insert(:dataclip,
          project: project,
          request: %{star: "sadio mane"},
          type: :http_request,
          body: %{team: "senegal"},
          inserted_at: Timex.now() |> Timex.shift(days: -9)
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      dataclip_1 = dataclip_with_body_and_request(dataclip_1)

      assert dataclip_1.request === %{"star" => "sadio mane"}
      assert dataclip_1.body === %{"team" => "senegal"}
      assert dataclip_1.wiped_at == nil
    end

    test "wipes dataclips past the retention period" do
      project =
        insert(:project,
          history_retention_period: 14,
          dataclip_retention_period: 10
        )

      dataclip =
        insert(:dataclip,
          project: project,
          request: %{star: "sadio mane"},
          type: :step_result,
          body: %{team: "senegal"},
          inserted_at: Timex.now() |> Timex.shift(days: -11)
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      dataclip = dataclip_with_body_and_request(dataclip)

      refute dataclip.request
      refute dataclip.body
      refute is_nil(dataclip.wiped_at)
    end

    test "deletes the steps of every expired work order across several batches" do
      stub(Lightning.MockConfig, :activity_cleanup_chunk_size, fn -> 2 end)

      project = insert(:project, history_retention_period: 7)
      workflow = insert(:simple_workflow, project: project)

      expired = for _ <- 1..7, do: insert_workorder_with_step(workflow, -8)
      kept = insert_workorder_with_step(workflow, -1)

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      assert Repo.aggregate(steps_without_runs_query(), :count) == 0

      for work_order <- expired do
        refute Repo.get(WorkOrder, work_order.id)
        refute Repo.get(Step, step_of(work_order).id)
      end

      assert Repo.get(WorkOrder, kept.id)
      assert Repo.get(Step, step_of(kept).id)
    end

    test "deletes every expired dataclip when it takes several batches" do
      stub(Lightning.MockConfig, :activity_cleanup_chunk_size, fn -> 2 end)

      project = insert(:project, history_retention_period: 7)
      inserted_at = Timex.shift(Lightning.current_time(), days: -8)

      expired =
        for _ <- 1..5,
            do: insert(:dataclip, project: project, inserted_at: inserted_at)

      named =
        insert(:dataclip,
          project: project,
          name: "keep",
          inserted_at: inserted_at
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      for dataclip <- expired, do: refute(Repo.get(Dataclip, dataclip.id))
      assert Repo.get(Dataclip, named.id)
    end

    test "wipes dataclips past the retention period across multiple batches" do
      stub(Lightning.MockConfig, :activity_cleanup_chunk_size, fn -> 2 end)

      project =
        insert(:project,
          history_retention_period: 14,
          dataclip_retention_period: 10
        )

      dataclips =
        for _ <- 1..5 do
          insert(:dataclip,
            project: project,
            request: %{star: "sadio mane"},
            type: :step_result,
            body: %{team: "senegal"},
            inserted_at: Timex.now() |> Timex.shift(days: -11)
          )
        end

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      for dataclip <- dataclips do
        dataclip = dataclip_with_body_and_request(dataclip)

        refute dataclip.request
        refute dataclip.body
        refute is_nil(dataclip.wiped_at)
      end
    end

    test "wipes dataclips across multiple fetches of the outer batch loop" do
      # fetch_size is batch_size * 100, so a chunk size of 1 means the outer
      # loop must fetch twice to see all 101 rows - proving it re-fetches
      # instead of stopping after the first page.
      stub(Lightning.MockConfig, :activity_cleanup_chunk_size, fn -> 1 end)

      project =
        insert(:project,
          history_retention_period: 14,
          dataclip_retention_period: 10
        )

      dataclips =
        for _ <- 1..101 do
          insert(:dataclip,
            project: project,
            request: %{star: "sadio mane"},
            type: :step_result,
            body: %{team: "senegal"},
            inserted_at: Timex.now() |> Timex.shift(days: -11)
          )
        end

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      for dataclip <- dataclips do
        dataclip = dataclip_with_body_and_request(dataclip)

        refute dataclip.request
        refute dataclip.body
        refute is_nil(dataclip.wiped_at)
      end
    end

    test "does not wipe dataclips having names" do
      project =
        insert(:project,
          history_retention_period: 14,
          dataclip_retention_period: 10
        )

      dataclip =
        insert(:dataclip,
          name: "some-name",
          project: project,
          request: %{star: "sadio mane"},
          type: :step_result,
          body: %{team: "senegal"},
          inserted_at: Timex.now() |> Timex.shift(days: -11)
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      dataclip = dataclip_with_body_and_request(dataclip)

      assert dataclip.request === %{"star" => "sadio mane"}
      assert dataclip.body === %{"team" => "senegal"}
      assert dataclip.wiped_at == nil
    end

    test "does not wipe dataclips without a set retention period" do
      project = insert(:project)

      dataclip =
        insert(:dataclip,
          project: project,
          request: %{star: "sadio mane"},
          type: :saved_input,
          body: %{team: "senegal"}
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      dataclip = dataclip_with_body_and_request(dataclip)

      assert dataclip.request == %{"star" => "sadio mane"}
      assert dataclip.body == %{"team" => "senegal"}
      assert is_nil(dataclip.wiped_at)
    end

    test "does not wipe global dataclips" do
      project =
        insert(:project,
          history_retention_period: 14,
          dataclip_retention_period: 5
        )

      dataclip =
        insert(:dataclip,
          project: project,
          request: %{star: "sadio mane"},
          type: :global,
          body: %{team: "senegal"},
          inserted_at: Timex.now() |> Timex.shift(days: -6)
        )

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      dataclip = dataclip_with_body_and_request(dataclip)

      assert dataclip.request === %{"star" => "sadio mane"}
      assert dataclip.body === %{"team" => "senegal"}
      assert is_nil(dataclip.wiped_at)
    end

    test "deletes project files past the retention period" do
      project =
        insert(:project, history_retention_period: 7)

      more_days_ago = Date.utc_today() |> Date.add(-8)

      File.write!("ficheiro", "some-content")
      on_exit(fn -> File.rm!("ficheiro") end)

      {:ok, path} =
        Lightning.Storage.store("ficheiro", "/bucket_subdir/ficheiro")

      project_file1 =
        insert(:project_file,
          project: project,
          path: path,
          inserted_at: DateTime.new!(more_days_ago, ~T[00:00:00])
        )

      project_file2 =
        insert(:project_file, project: project)

      :ok = Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      refute Repo.get(Projects.File, project_file1.id)
      assert Repo.get(Projects.File, project_file2.id)
    end

    test "deletes orphaned project files with nil path" do
      project =
        insert(:project, history_retention_period: 7)

      more_days_ago = Date.utc_today() |> Date.add(-8)

      orphaned_file =
        insert(:project_file,
          project: project,
          path: nil,
          status: :in_progress,
          inserted_at: DateTime.new!(more_days_ago, ~T[00:00:00])
        )

      :ok =
        Projects.perform(%Oban.Job{
          args: %{"type" => "data_retention"}
        })

      refute Repo.get(Projects.File, orphaned_file.id)
    end

    test "deletes channel request history based on started_at" do
      project = insert(:project, history_retention_period: 7)
      channel = insert(:channel, project: project)
      snapshot = insert(:channel_snapshot, channel: channel)

      now = Lightning.current_time()

      old_request =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot,
          started_at: Timex.shift(now, days: -8)
        )

      old_event = insert(:channel_event, channel_request: old_request)

      recent_request =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot,
          started_at: Timex.shift(now, days: -6)
        )

      recent_event = insert(:channel_event, channel_request: recent_request)

      assert :ok =
               Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      # Old request and its event should be deleted
      refute Repo.get(Lightning.Channels.ChannelRequest, old_request.id)
      refute Repo.get(Lightning.Channels.ChannelEvent, old_event.id)

      # Recent request and its event should remain
      assert Repo.get(Lightning.Channels.ChannelRequest, recent_request.id)
      assert Repo.get(Lightning.Channels.ChannelEvent, recent_event.id)
    end

    test "cleans up orphaned channel snapshots after request deletion" do
      project = insert(:project, history_retention_period: 7)

      channel =
        insert(:channel, project: project, lock_version: 2)

      now = Lightning.current_time()

      # Snapshot matching the channel's current lock_version (should never
      # be deleted, even if no requests reference it)
      current_snapshot =
        insert(:channel_snapshot, channel: channel, lock_version: 2)

      # Older snapshot referenced only by an expired request
      orphan_snapshot =
        insert(:channel_snapshot, channel: channel, lock_version: 1)

      # Older snapshot still referenced by a recent request
      referenced_snapshot =
        insert(:channel_snapshot, channel: channel, lock_version: 0)

      _old_request =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: orphan_snapshot,
          started_at: Timex.shift(now, days: -8)
        )

      _recent_request =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: referenced_snapshot,
          started_at: Timex.shift(now, days: -6)
        )

      assert :ok =
               Projects.perform(%Oban.Job{args: %{"type" => "data_retention"}})

      # Orphan snapshot (old lock_version, no remaining requests) is deleted
      refute Repo.get(Lightning.Channels.ChannelSnapshot, orphan_snapshot.id)

      # Current snapshot is preserved (matches channel lock_version)
      assert Repo.get(Lightning.Channels.ChannelSnapshot, current_snapshot.id)

      # Referenced snapshot is preserved (still has a recent request)
      assert Repo.get(
               Lightning.Channels.ChannelSnapshot,
               referenced_snapshot.id
             )
    end

    test "does not delete channel requests when history_retention_period is nil" do
      project = insert(:project, history_retention_period: nil)
      channel = insert(:channel, project: project)
      snapshot = insert(:channel_snapshot, channel: channel)

      now = Lightning.current_time()

      old_request =
        insert(:channel_request,
          channel: channel,
          channel_snapshot: snapshot,
          started_at: Timex.shift(now, days: -30)
        )

      assert :ok =
               Projects.perform(%Oban.Job{
                 args: %{
                   "project_id" => project.id,
                   "type" => "data_retention"
                 }
               })

      assert Repo.get(Lightning.Channels.ChannelRequest, old_request.id)
    end
  end

  describe "invite_collaborators/3" do
    setup :verify_on_exit!

    test "calls the AccountHook service for user registration" do
      user = insert(:user)

      project =
        insert(:project, project_users: [%{user_id: user.id, role: :owner}])

      collaborators_count = 5

      collaborators =
        Enum.map(1..collaborators_count, fn n ->
          %{
            email: "myemailtest#{n}@test#{n}ing.com",
            first_name: "Anna",
            last_name: "Smith",
            role: "editor"
          }
        end)

      # expect the AccountHook service to be called for each collaborator
      expect(
        Lightning.Extensions.MockAccountHook,
        :handle_register_user,
        collaborators_count,
        fn attrs ->
          Lightning.Extensions.AccountHook.handle_register_user(attrs)
        end
      )

      assert {:ok, _} =
               Projects.invite_collaborators(project, collaborators, user)
    end

    test "project collaborators digest emails are by default turned off" do
      user = insert(:user)

      project =
        insert(:project, project_users: [%{user_id: user.id}])

      assert project.project_users
             |> Enum.map(& &1.digest)
             |> Enum.all?(&(&1 == :never))
    end
  end

  describe "get_projects_overview/2" do
    test "returns an empty list when the user has no projects" do
      user = insert(:user)

      assert Projects.get_projects_overview(user) == []
    end

    test "returns projects overview with workflows and collaborators count" do
      user = insert(:user)
      other_user = insert(:user)

      project =
        %{id: project_id} =
        insert(:project, name: "Project A", project_users: [%{user_id: user.id}])

      insert(:simple_workflow, project: project)
      insert(:simple_workflow, project: project)

      insert(:project,
        name: "Project B",
        project_users: [%{user_id: other_user.id}]
      )

      result = Projects.get_projects_overview(user)

      assert length(result) == 1

      [
        %ProjectOverviewRow{
          id: ^project_id,
          name: "Project A",
          workflows_count: 2,
          collaborators_count: 1
        }
      ] = result
    end

    test "orders projects by name ascending by default" do
      user = insert(:user)

      %{id: project_a_id} =
        insert(:project, name: "Project A", project_users: [%{user_id: user.id}])

      %{id: project_b_id} =
        insert(:project, name: "Project B", project_users: [%{user_id: user.id}])

      result = Projects.get_projects_overview(user)

      assert [
               %ProjectOverviewRow{id: ^project_a_id, name: "Project A"},
               %ProjectOverviewRow{id: ^project_b_id, name: "Project B"}
             ] = result
    end

    test "orders projects by last_updated_at (updated_at of workflows) descending when specified" do
      user = insert(:user)

      project_a =
        %{id: project_a_id} =
        insert(:project, name: "Project A", project_users: [%{user_id: user.id}])

      project_b =
        %{id: project_b_id} =
        insert(:project, name: "Project B", project_users: [%{user_id: user.id}])

      insert(:simple_workflow,
        project: project_a,
        updated_at: ~N[2023-10-05 00:00:00]
      )

      insert(:simple_workflow,
        project: project_b,
        updated_at: ~N[2023-10-10 00:00:00]
      )

      result =
        Projects.get_projects_overview(user,
          order_by: {:last_updated_at, :desc}
        )

      assert [
               %ProjectOverviewRow{id: ^project_b_id, name: "Project B"},
               %ProjectOverviewRow{id: ^project_a_id, name: "Project A"}
             ] = result
    end

    test "orders projects by last_updated_at ascending when specified" do
      user = insert(:user)

      project_a =
        %{id: project_a_id} =
        insert(:project, name: "Project A", project_users: [%{user_id: user.id}])

      project_b =
        %{id: project_b_id} =
        insert(:project, name: "Project B", project_users: [%{user_id: user.id}])

      insert(:simple_workflow,
        project: project_a,
        updated_at: ~N[2023-10-05 00:00:00]
      )

      insert(:simple_workflow,
        project: project_b,
        updated_at: ~N[2023-10-10 00:00:00]
      )

      result =
        Projects.get_projects_overview(user,
          order_by: {:last_updated_at, :asc}
        )

      assert [
               %ProjectOverviewRow{id: ^project_a_id, name: "Project A"},
               %ProjectOverviewRow{id: ^project_b_id, name: "Project B"}
             ] = result
    end

    test "returns project with no workflows or last activity" do
      user = insert(:user)

      %{id: project_id} =
        insert(:project,
          name: "Project No Workflow",
          project_users: [%{user_id: user.id}]
        )

      result = Projects.get_projects_overview(user)

      assert [
               %ProjectOverviewRow{
                 id: ^project_id,
                 name: "Project No Workflow",
                 workflows_count: 0,
                 last_updated_at: nil
               }
             ] = result
    end

    test "returns correct collaborators count with multiple collaborators" do
      user = insert(:user)
      other_user = insert(:user)
      third_user = insert(:user)

      project =
        insert(:project, name: "Project A", project_users: [%{user_id: user.id}])

      insert(:project_user, project: project, user: other_user)
      insert(:project_user, project: project, user: third_user)

      result = Projects.get_projects_overview(user)

      assert [
               %ProjectOverviewRow{
                 collaborators_count: 3
               }
             ] = result
    end

    test "returns correct role for the user" do
      user = insert(:user)
      other_user = insert(:user)

      project =
        insert(:project,
          name: "Project A",
          project_users: [%{user_id: user.id, role: :owner}]
        )

      insert(:project_user, project: project, user: other_user, role: :admin)

      result = Projects.get_projects_overview(user)

      assert [
               %ProjectOverviewRow{
                 role: :owner
               }
             ] = result
    end

    test "returns correct collaborators count with only one collaborator" do
      user = insert(:user)

      insert(:project,
        name: "Solo Project",
        project_users: [%{user_id: user.id}]
      )

      result = Projects.get_projects_overview(user)

      assert [
               %ProjectOverviewRow{
                 collaborators_count: 1
               }
             ] = result
    end

    test "orders support-user view by last_updated_at chronologically across a UTC month boundary" do
      # Support users go through the in-memory `Enum.sort_by/3` path. With
      # `:asc`/`:desc` the comparison walks `DateTime` struct keys
      # alphabetically (day before month before year), which inverts at month
      # boundaries. Pin chronological ordering with timestamps that straddle
      # a month boundary in UTC.
      user = insert(:user, support_user: true)

      project_april =
        %{id: april_id} =
        insert(:project,
          name: "Project April",
          allow_support_access: true
        )

      project_may =
        %{id: may_id} =
        insert(:project,
          name: "Project May",
          allow_support_access: true
        )

      insert(:simple_workflow,
        project: project_april,
        updated_at: ~U[2026-04-30 23:10:00Z]
      )

      insert(:simple_workflow,
        project: project_may,
        updated_at: ~U[2026-05-01 01:10:00Z]
      )

      desc =
        Projects.get_projects_overview(user, order_by: {:last_updated_at, :desc})

      assert [
               %ProjectOverviewRow{id: ^may_id},
               %ProjectOverviewRow{id: ^april_id}
             ] = desc

      asc =
        Projects.get_projects_overview(user, order_by: {:last_updated_at, :asc})

      assert [
               %ProjectOverviewRow{id: ^april_id},
               %ProjectOverviewRow{id: ^may_id}
             ] = asc
    end

    test "support-user view sorts projects with no workflows below those with activity" do
      # Covers the `nil -> 0` branch in the in-memory sort key helper: a
      # project with no workflows has `last_updated_at: nil`, which should
      # sort below any project with real activity in descending order.
      user = insert(:user, support_user: true)

      project_with_activity =
        %{id: with_id} =
        insert(:project,
          name: "With Activity",
          allow_support_access: true
        )

      %{id: without_id} =
        insert(:project,
          name: "No Activity",
          allow_support_access: true
        )

      insert(:simple_workflow,
        project: project_with_activity,
        updated_at: ~U[2026-05-01 01:10:00Z]
      )

      desc =
        Projects.get_projects_overview(user, order_by: {:last_updated_at, :desc})

      assert [
               %ProjectOverviewRow{id: ^with_id},
               %ProjectOverviewRow{id: ^without_id}
             ] = desc
    end

    test "support-user view sorts by name when requested" do
      # Covers the `other -> other` branch in the in-memory sort key helper:
      # non-DateTime sort keys (here, :name) pass through unchanged so the
      # default lexicographic compare still applies.
      user = insert(:user, support_user: true)

      %{id: zebra_id} =
        insert(:project, name: "Zebra Project", allow_support_access: true)

      %{id: alpha_id} =
        insert(:project, name: "Alpha Project", allow_support_access: true)

      asc =
        Projects.get_projects_overview(user, order_by: {:name, :asc})

      assert [
               %ProjectOverviewRow{id: ^alpha_id},
               %ProjectOverviewRow{id: ^zebra_id}
             ] = asc
    end

    # #5007: a sandbox the user is on, with nothing above it they can open,
    # is where they start, so it is listed like a top-level project.
    test "lists a sandbox the user is on when they are not on its parent" do
      user = insert(:user)
      parent = insert(:project, name: "Parent")

      %{id: sandbox_id} =
        insert(:project,
          name: "Sandbox",
          parent: parent,
          project_users: [%{user_id: user.id, role: :editor}]
        )

      assert [
               %ProjectOverviewRow{
                 id: ^sandbox_id,
                 name: "Sandbox",
                 role: :editor,
                 sandbox?: true
               }
             ] = Projects.get_projects_overview(user)
    end

    test "lists only the topmost project the user is on in a sandbox tree" do
      user = insert(:user)
      root = insert(:project, name: "Root")

      %{id: sandbox_id} =
        sandbox =
        insert(:project,
          name: "Sandbox",
          parent: root,
          project_users: [%{user_id: user.id}]
        )

      insert(:project,
        name: "Nested",
        parent: sandbox,
        project_users: [%{user_id: user.id}]
      )

      assert [%ProjectOverviewRow{id: ^sandbox_id}] =
               Projects.get_projects_overview(user)
    end

    test "keeps sandboxes off the list when the user is on the parent" do
      user = insert(:user)

      %{id: parent_id} =
        parent =
        insert(:project, name: "Parent", project_users: [%{user_id: user.id}])

      insert(:project,
        name: "Sandbox",
        parent: parent,
        project_users: [%{user_id: user.id}]
      )

      assert [%ProjectOverviewRow{id: ^parent_id, sandbox?: false}] =
               Projects.get_projects_overview(user)
    end

    test "leaves out sandboxes the user is not on, and ones being deleted" do
      user = insert(:user)
      parent = insert(:project)
      insert(:project, parent: parent)

      insert(:project,
        parent: parent,
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user_id: user.id}]
      )

      assert Projects.get_projects_overview(user) == []
    end

    test "lists a support user's own sandbox alongside support projects" do
      user = insert(:user, support_user: true)

      %{id: support_id} =
        insert(:project, name: "Alpha Support", allow_support_access: true)

      %{id: sandbox_id} =
        insert(:project,
          name: "Beta Sandbox",
          parent: insert(:project),
          project_users: [%{user_id: user.id}]
        )

      assert [
               %ProjectOverviewRow{id: ^support_id, sandbox?: false},
               %ProjectOverviewRow{id: ^sandbox_id, sandbox?: true}
             ] = Projects.get_projects_overview(user)
    end
  end

  describe "create_project/3 audit and notification" do
    setup do
      owner = insert(:user)
      admin = insert(:user)
      viewer = insert(:user)

      members = [{owner, :owner}, {admin, :admin}, {viewer, :viewer}]

      %{
        members: members,
        attrs: %{
          name: "audited",
          description: "made by apply",
          project_users:
            Enum.map(members, fn {user, role} ->
              %{user_id: user.id, role: role}
            end)
        }
      }
    end

    test "a service account is recorded as creating the project and adding each member",
         %{attrs: attrs, members: members} do
      {account, _key} = service_account_with_key()

      assert {:ok, project} = Projects.create_project(attrs, account)

      assert_creation_audited(project, members, account.uuid, :service_account)
    end

    test "a person is recorded as creating the project and adding each member",
         %{attrs: attrs, members: members} do
      user = insert(:user)

      assert {:ok, project} = Projects.create_project(attrs, user)

      assert_creation_audited(project, members, user.id, :user)
    end

    test "an id another project already holds is an error on id, not a raise",
         %{attrs: attrs} do
      taken = insert(:project)

      assert {:error, changeset} =
               Projects.create_project(
                 Map.put(attrs, :id, taken.id),
                 insert(:user)
               )

      assert {_message, opts} = changeset.errors[:id]
      assert opts[:constraint] == :unique
    end

    test "an audit event it cannot record is an error, and leaves no project",
         %{attrs: attrs} do
      id = Ecto.UUID.generate()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Projects.create_project(Map.put(attrs, :id, id), %User{})

      assert changeset.errors[:actor_id]
      refute Repo.get(Project, id)
    end

    test "emails each initial member by default, and none with notify: false",
         %{attrs: attrs} do
      user = insert(:user)

      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, quiet} =
          Projects.create_project(%{attrs | name: "quiet"}, user, notify: false)

        {:ok, loud} = Projects.create_project(attrs, user)

        notified =
          all_enqueued(worker: Lightning.Accounts.UserNotifier)
          |> Enum.map(& &1.args["project_user_id"])
          |> Enum.sort()

        assert notified == loud.project_users |> Enum.map(& &1.id) |> Enum.sort()

        refute Enum.any?(quiet.project_users, &(&1.id in notified))
      end)
    end

    defp assert_creation_audited(project, members, actor_id, actor_type) do
      events =
        from(a in Audit, where: a.item_id == ^project.id, order_by: a.event)
        |> Repo.all()
        |> Enum.map(&{&1.event, &1.actor_id, &1.actor_type, &1.changes})

      added =
        for {user, role} <- members do
          {"collaborator_added", actor_id, actor_type,
           %Audit.Changes{
             before: nil,
             after: %{"user_id" => user.id, "role" => to_string(role)}
           }}
        end

      created =
        {"created", actor_id, actor_type,
         %Audit.Changes{
           before: nil,
           after: %{"name" => "audited", "description" => "made by apply"}
         }}

      assert Enum.sort([created | added]) == Enum.sort(events)
    end
  end

  describe ".update_project/3" do
    setup do
      %{user: insert(:user)}
    end

    test "update_project/3 with valid data updates the project", %{user: user} do
      project = project_fixture()
      update_attrs = %{name: "some-updated-name"}

      assert {:ok, %Project{} = project} =
               Projects.update_project(project, update_attrs, user)

      assert project.name == "some-updated-name"
    end

    test "update_project/3 on a project another request deleted is a concurrent edit, not a raise",
         %{user: user} do
      project = insert(:project)
      Repo.delete!(project)

      assert Projects.update_project(project, %{name: "renamed"}, user) ==
               {:error, :concurrent_edit}
    end

    test "update_project/3 updates the MFA requirement", %{user: user} do
      project = insert(:project)

      refute project.requires_mfa
      update_attrs = %{requires_mfa: true}

      assert {:ok, %Project{} = project} =
               Projects.update_project(project, update_attrs, user)

      assert project.requires_mfa
    end

    test "update_project/3 updates the data retention periods", %{user: user} do
      project =
        insert(:project,
          project_users:
            Enum.map(
              [
                :viewer,
                :editor,
                :admin,
                :owner
              ],
              fn role -> build(:project_user, user: build(:user), role: role) end
            )
        )

      update_attrs = %{
        history_retention_period: 14,
        dataclip_retention_period: 7
      }

      assert {:ok, %Project{} = updated_project} =
               Projects.update_project(project, update_attrs, user)

      # admins and owners receives an email
      admins =
        Enum.filter(project.project_users, fn %{role: role} ->
          role in [:admin, :owner]
        end)

      assert Enum.count(admins) == 2

      %{subject: subject, body: body} = data_retention_email(updated_project)

      for %{user: user} <- admins do
        email = Swoosh.Email.Recipient.format(user)

        assert_receive {:email,
                        %Swoosh.Email{
                          subject: ^subject,
                          to: [^email],
                          text_body: ^body
                        }}
      end

      # editors and viewers do not receive any email
      non_admins =
        Enum.filter(project.project_users, fn %{role: role} ->
          role in [:editor, :viewer]
        end)

      assert Enum.count(non_admins) == 2

      for %{user: %{email: email}} <- non_admins do
        refute_receive {:email,
                        %Swoosh.Email{
                          subject: ^subject,
                          to: [{"", ^email}],
                          text_body: ^body
                        }}

        # data_retention_email(user, updated_project) |> assert_email_not_sent()
      end

      # no email is sent when there's no change
      assert {:ok, updated_project} =
               Projects.update_project(updated_project, update_attrs, user)

      for %{user: %{email: email}} <- project.project_users do
        refute_receive {:email,
                        %Swoosh.Email{
                          subject: ^subject,
                          to: [{"", ^email}],
                          text_body: ^body
                        }}
      end

      # no email is sent when there's an error in the changeset
      assert {:error, _changeset} =
               Projects.update_project(
                 updated_project,
                 %{
                   history_retention_period: "xyz",
                   dataclip_retention_period: 7
                 },
                 user
               )

      for %{user: %{email: email}} <- project.project_users do
        refute_receive {:email,
                        %Swoosh.Email{
                          subject: ^subject,
                          to: [{"", ^email}],
                          text_body: ^body
                        }}
      end
    end

    test "update_project/3 rejects lowering history below existing dataclip retention",
         %{user: user} do
      project =
        insert(:project,
          history_retention_period: 30,
          dataclip_retention_period: 30
        )

      assert {:error, changeset} =
               Projects.update_project(
                 project,
                 %{history_retention_period: 7},
                 user
               )

      assert "dataclip retention period must be less or equal to the history retention period" in errors_on(
               changeset
             ).dataclip_retention_period
    end

    test "update_project/3 with invalid data returns error changeset", %{
      user: user
    } do
      project = project_fixture() |> unload_relation(:project_users)

      assert {:error, %Ecto.Changeset{}} =
               Projects.update_project(project, @invalid_attrs, user)

      assert Repo.preload(project, :parent) == Projects.get_project!(project.id)
    end

    test "update_project/3 calls the validate_changeset hook", %{user: user} do
      verify_on_exit!()

      project =
        insert(:project,
          name: "test",
          project_users: [
            build(:project_user, user: build(:user), role: :owner)
          ]
        )

      error_msg = "Hello world"

      expect(
        Lightning.Extensions.MockProjectHook,
        :handle_project_validation,
        fn changeset ->
          Ecto.Changeset.add_error(changeset, :name, error_msg)
        end
      )

      assert {:error, changeset} =
               Projects.update_project(
                 project,
                 %{
                   name: "new-name"
                 },
                 user
               )

      assert errors_on(changeset) == %{name: [error_msg]}
    end

    test "creates audit events if retention periods are updated", %{
      user: %{id: user_id} = user
    } do
      %{id: project_id} =
        project =
        insert(
          :project,
          dataclip_retention_period: 7,
          history_retention_period: 30,
          retention_policy: :retain_all
        )

      update_attrs = %{
        dataclip_retention_period: 14,
        history_retention_period: 90,
        retention_policy: :retain_with_errors
      }

      Projects.update_project(project, update_attrs, user)

      query =
        from a in Audit, where: a.event == "history_retention_period_updated"

      history_audit_event = Repo.one!(query)

      assert %{
               item_type: "project",
               item_id: ^project_id,
               actor_id: ^user_id,
               changes: changes
             } = history_audit_event

      assert changes == %Audit.Changes{
               before: %{"history_retention_period" => 30},
               after: %{"history_retention_period" => 90}
             }

      query =
        from a in Audit, where: a.event == "dataclip_retention_period_updated"

      dataclip_audit_event = Repo.one!(query)

      assert %{
               item_type: "project",
               item_id: ^project_id,
               actor_id: ^user_id,
               changes: changes
             } = dataclip_audit_event

      assert changes == %Audit.Changes{
               before: %{"dataclip_retention_period" => 7},
               after: %{"dataclip_retention_period" => 14}
             }
    end

    test "creates audit events when toggling the support user grant", %{
      user: %{id: user_id} = user
    } do
      %{id: project_id} =
        project = insert(:project, allow_support_access: false)

      Projects.update_project(project, %{allow_support_access: true}, user)

      changes = %Lightning.Auditing.Audit.Changes{
        after: %{"allow_support_access" => true},
        before: %{"allow_support_access" => false}
      }

      assert %{
               item_type: "project",
               item_id: ^project_id,
               actor_id: ^user_id,
               changes: ^changes
             } = Repo.get_by!(Audit, event: "allow_support_access_updated")
    end

    test "creates audit events when toggling MFA", %{
      user: %{id: user_id} = user
    } do
      %{id: project_id} =
        project = insert(:project, requires_mfa: false)

      Projects.update_project(project, %{requires_mfa: true}, user)

      changes = %Lightning.Auditing.Audit.Changes{
        after: %{"requires_mfa" => true},
        before: %{"requires_mfa" => false}
      }

      assert %{
               item_type: "project",
               item_id: ^project_id,
               actor_id: ^user_id,
               changes: ^changes
             } = Repo.get_by!(Audit, event: "requires_mfa_updated")
    end

    test "records a service account renaming the project" do
      {%{uuid: account_uuid} = account, _key} = service_account_with_key()
      %{id: project_id} = project = insert(:project, name: "before")

      assert {:ok, _} =
               Projects.update_project(project, %{name: "after"}, account)

      assert %{
               item_id: ^project_id,
               actor_id: ^account_uuid,
               actor_type: :service_account,
               changes: %Audit.Changes{
                 before: %{"name" => "before"},
                 after: %{"name" => "after"}
               }
             } = Repo.get_by!(Audit, event: "name_updated")
    end

    test "records a person changing the description", %{
      user: %{id: user_id} = user
    } do
      %{id: project_id} = project = insert(:project, description: "old")

      assert {:ok, _} =
               Projects.update_project(project, %{description: "new"}, user)

      assert %{
               item_id: ^project_id,
               actor_id: ^user_id,
               actor_type: :user,
               changes: %Audit.Changes{
                 before: %{"description" => "old"},
                 after: %{"description" => "new"}
               }
             } = Repo.get_by!(Audit, event: "description_updated")
    end

    test "does not create events if the project change fails", %{
      user: user
    } do
      project =
        insert(
          :project,
          dataclip_retention_period: 7,
          history_retention_period: 30,
          retention_policy: :retain_all
        )

      update_attrs = %{
        dataclip_retention_period: 14,
        history_retention_period: 90,
        retention_policy: :no_such_value
      }

      Projects.update_project(project, update_attrs, user)

      assert Audit |> Repo.all() |> Enum.empty?()
    end
  end

  describe "delete_project_user!/2" do
    test "deletes the project user and removes their credentials from the project" do
      user1 = insert(:user)
      user2 = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user_id: user1.id, role: :owner},
            %{user_id: user2.id, role: :editor}
          ]
        )

      project_user =
        Enum.find(project.project_users, fn pu -> pu.user_id == user2.id end)

      credential1 =
        insert(:credential,
          user: user1,
          project_credentials: [%{project_id: project.id}]
        )

      credential2 =
        insert(:credential,
          user: user2,
          project_credentials: [%{project_id: project.id}]
        )

      other_project = insert(:project)

      credential3 =
        insert(:credential,
          user: user2,
          project_credentials: [%{project_id: other_project.id}]
        )

      deleted_project_user =
        Projects.delete_project_user!(project_user, insert(:user))

      assert deleted_project_user.id == project_user.id
      refute Repo.get(Lightning.Projects.ProjectUser, project_user.id)

      pc1 =
        Repo.get_by(Lightning.Projects.ProjectCredential,
          project_id: project.id,
          credential_id: credential1.id
        )

      assert pc1 != nil

      pc2 =
        Repo.get_by(Lightning.Projects.ProjectCredential,
          project_id: project.id,
          credential_id: credential2.id
        )

      assert pc2 == nil

      pc3 =
        Repo.get_by(Lightning.Projects.ProjectCredential,
          project_id: other_project.id,
          credential_id: credential3.id
        )

      assert pc3 != nil

      assert Repo.get(Lightning.Credentials.Credential, credential1.id)
      assert Repo.get(Lightning.Credentials.Credential, credential2.id)
      assert Repo.get(Lightning.Credentials.Credential, credential3.id)
    end

    test "works when user has no credentials in the project" do
      user = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user_id: insert(:user).id, role: :owner},
            %{user_id: user.id, role: :editor}
          ]
        )

      project_user =
        Enum.find(project.project_users, &(&1.user_id == user.id))

      deleted_project_user =
        Projects.delete_project_user!(project_user, insert(:user))

      assert deleted_project_user.id == project_user.id
      refute Repo.get(Lightning.Projects.ProjectUser, project_user.id)
    end

    test "raises when removing the project owner" do
      owner = insert(:user)
      editor = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user_id: owner.id, role: :owner},
            %{user_id: editor.id, role: :editor}
          ]
        )

      owner_project_user =
        Enum.find(project.project_users, &(&1.user_id == owner.id))

      assert_raise ArgumentError,
                   "Cannot remove the owner of a project. Transfer ownership first.",
                   fn ->
                     Projects.delete_project_user!(
                       owner_project_user,
                       insert(:user)
                     )
                   end

      assert Repo.get(Lightning.Projects.ProjectUser, owner_project_user.id)
    end
  end

  describe "sandboxes (list/create/workspace)" do
    test "list_sandboxes/1 returns only direct children ordered by name" do
      parent = insert(:project, name: "parent")

      _other_parent = insert(:project, name: "another-root")

      # children (unordered names to prove sorting)
      _c2 = insert(:project, name: "B-child", parent: parent)
      _c1 = insert(:project, name: "A-child", parent: parent)
      _c3 = insert(:project, name: "Z-child", parent: parent)

      got = Projects.list_sandboxes(parent.id)
      assert Enum.map(got, & &1.name) == ["A-child", "B-child", "Z-child"]
      assert Enum.uniq(Enum.map(got, & &1.parent_id)) == [parent.id]
    end

    test "create_sandbox/3 sets parent and creates a normal project" do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      attrs = %{
        name: "sandbox-1",
        project_users: [%{user_id: owner.id, role: :owner}]
      }

      assert {:ok, sandbox} = Projects.create_sandbox(parent, attrs, owner)
      assert sandbox.parent_id == parent.id
      assert sandbox.name == "sandbox-1"
    end

    test "list_workspace_project/1 returns parent + its direct sandboxes (unique set)" do
      parent = insert(:project, name: "root")
      c1 = insert(:project, name: "s-a", parent: parent)
      c2 = insert(:project, name: "s-b", parent: parent)
      _unrelated = insert(:project, name: "someone-else")

      %{root: root_project, descendants: sandboxes} =
        Projects.list_workspace_projects(parent)

      # Ensure it contains exactly parent + children (order is not guaranteed)
      expected_sandboxes_ids = MapSet.new([c1.id, c2.id])
      assert MapSet.new(Enum.map(sandboxes, & &1.id)) == expected_sandboxes_ids
      assert root_project.id == parent.id
    end

    test "returns root and all descendants sorted by name ascending by default" do
      root = insert(:project, name: "root")

      # Level 1 children (unordered names to test sorting)
      c2 = insert(:project, name: "Z-child", parent: root)
      c1 = insert(:project, name: "A-child", parent: root)
      c3 = insert(:project, name: "M-child", parent: root)

      # Level 2 children (grandchildren)
      gc1 = insert(:project, name: "B-grandchild", parent: c1)
      gc2 = insert(:project, name: "Y-grandchild", parent: c2)

      # Unrelated project in different workspace
      _other_root = insert(:project, name: "other-root")

      %{root: returned_root, descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      # Check root is correct
      assert returned_root.id == root.id

      # Check all descendants are included and sorted alphabetically
      expected_names = [
        "A-child",
        "B-grandchild",
        "M-child",
        "Y-grandchild",
        "Z-child"
      ]

      assert Enum.map(descendants, & &1.name) == expected_names

      # Verify correct IDs are returned
      expected_ids = [c1.id, gc1.id, c3.id, gc2.id, c2.id]
      assert Enum.map(descendants, & &1.id) == expected_ids
    end

    test "accepts Project struct and delegates to binary version" do
      root = insert(:project, name: "root")
      _c1 = insert(:project, name: "child-A", parent: root)

      # Call with struct
      %{root: returned_root, descendants: descendants} =
        Projects.list_workspace_projects(root)

      assert returned_root.id == root.id
      assert Enum.map(descendants, & &1.name) == ["child-A"]
    end

    test "works when called with child project - finds correct root" do
      root = insert(:project, name: "root")
      child = insert(:project, name: "child", parent: root)
      grandchild = insert(:project, name: "grandchild", parent: child)

      # Call with grandchild - should find root and return entire workspace
      %{root: returned_root, descendants: descendants} =
        Projects.list_workspace_projects(grandchild.id)

      assert returned_root.id == root.id
      assert Enum.map(descendants, & &1.name) == ["child", "grandchild"]
    end

    test "returns empty descendants list when root has no children" do
      root = insert(:project, name: "lonely-root")

      %{root: returned_root, descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      assert returned_root.id == root.id
      assert descendants == []
    end

    test "sort_by: :name, sort_order: :desc sorts names descending" do
      root = insert(:project, name: "root")
      insert(:project, name: "Alpha", parent: root)
      insert(:project, name: "Zeta", parent: root)
      insert(:project, name: "Beta", parent: root)

      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id,
          sort_by: :name,
          sort_order: :desc
        )

      assert Enum.map(descendants, & &1.name) == ["Zeta", "Beta", "Alpha"]
    end

    test "sort_by: :inserted_at sorts by creation time" do
      root = insert(:project, name: "root")

      # Insert with specific timestamps to control order
      _old_child =
        insert(:project,
          name: "old",
          parent: root,
          inserted_at: ~N[2023-01-01 10:00:00]
        )

      _new_child =
        insert(:project,
          name: "new",
          parent: root,
          inserted_at: ~N[2023-01-01 12:00:00]
        )

      _mid_child =
        insert(:project,
          name: "mid",
          parent: root,
          inserted_at: ~N[2023-01-01 11:00:00]
        )

      # Sort by inserted_at ascending
      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id,
          sort_by: :inserted_at,
          sort_order: :asc
        )

      assert Enum.map(descendants, & &1.name) == ["old", "mid", "new"]

      # Sort by inserted_at descending
      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id,
          sort_by: :inserted_at,
          sort_order: :desc
        )

      assert Enum.map(descendants, & &1.name) == ["new", "mid", "old"]
    end

    test "sort_by: :updated_at sorts by update time" do
      root = insert(:project, name: "root")

      old_time = ~N[2023-01-01 10:00:00]
      new_time = ~N[2023-01-01 11:00:00]

      _child1 =
        insert(:project,
          name: "child1-updated",
          parent: root,
          updated_at: old_time
        )

      _child2 =
        insert(:project,
          name: "child2-updated",
          parent: root,
          updated_at: new_time
        )

      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id,
          sort_by: :updated_at,
          sort_order: :desc
        )

      assert Enum.map(descendants, & &1.name) == [
               "child2-updated",
               "child1-updated"
             ]
    end

    test "raises ArgumentError for invalid sort_by option" do
      root = insert(:project, name: "root")

      assert_raise ArgumentError,
                   ~r/Invalid sort_by option: invalid_field/,
                   fn ->
                     Projects.list_workspace_projects(root.id,
                       sort_by: :invalid_field
                     )
                   end
    end

    test "raises ArgumentError for invalid sort_order option" do
      root = insert(:project, name: "root")

      assert_raise ArgumentError,
                   ~r/Invalid sort_order option: invalid_order/,
                   fn ->
                     Projects.list_workspace_projects(root.id,
                       sort_order: :invalid_order
                     )
                   end
    end

    test "excludes projects from other workspaces" do
      # Workspace 1
      root1 = insert(:project, name: "root1")
      _child1 = insert(:project, name: "workspace1-child", parent: root1)

      # Workspace 2
      root2 = insert(:project, name: "root2")
      child2 = insert(:project, name: "workspace2-child", parent: root2)

      # Get workspace 1 projects
      %{root: returned_root, descendants: descendants} =
        Projects.list_workspace_projects(root1.id)

      assert returned_root.id == root1.id
      assert Enum.map(descendants, & &1.name) == ["workspace1-child"]

      # Ensure workspace 2 projects are not included
      descendant_ids = Enum.map(descendants, & &1.id)
      refute child2.id in descendant_ids
      refute root2.id in descendant_ids
    end

    test "handles deep nesting correctly" do
      root = insert(:project, name: "root")
      l1 = insert(:project, name: "level1", parent: root)
      l2 = insert(:project, name: "level2", parent: l1)
      l3 = insert(:project, name: "level3", parent: l2)
      _l4 = insert(:project, name: "level4", parent: l3)

      %{root: returned_root, descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      assert returned_root.id == root.id

      assert Enum.map(descendants, & &1.name) == [
               "level1",
               "level2",
               "level3",
               "level4"
             ]
    end

    test "preloads parent associations" do
      root = insert(:project, name: "root")
      child = insert(:project, name: "child", parent: root)
      grandchild = insert(:project, name: "grandchild", parent: child)

      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      # Find the grandchild in results
      grandchild_result = Enum.find(descendants, &(&1.id == grandchild.id))

      # Parent should be preloaded
      assert grandchild_result.parent.id == child.id
      assert grandchild_result.parent.name == "child"
    end

    test "same names at different levels sort correctly" do
      root = insert(:project, name: "root")
      _child1 = insert(:project, name: "duplicate", parent: root)
      child2 = insert(:project, name: "other", parent: root)
      _grandchild = insert(:project, name: "duplicate", parent: child2)

      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      # Should get both "duplicate" projects in alphabetical order
      names = Enum.map(descendants, & &1.name)
      assert names == ["duplicate", "duplicate", "other"]
    end

    test "includes descendants with scheduled_deletion set so the listing can offer cancel" do
      root = insert(:project, name: "root")
      active = insert(:project, name: "active", parent: root)

      scheduled =
        insert(:project,
          name: "scheduled",
          parent: root,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      ids = Enum.map(descendants, & &1.id) |> MapSet.new()
      assert MapSet.equal?(ids, MapSet.new([active.id, scheduled.id]))
    end

    test "includes the subtree under a scheduled descendant" do
      root = insert(:project, name: "root")

      scheduled =
        insert(:project,
          name: "scheduled",
          parent: root,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      grandchild = insert(:project, name: "grandchild", parent: scheduled)

      %{descendants: descendants} =
        Projects.list_workspace_projects(root.id)

      ids = Enum.map(descendants, & &1.id) |> MapSet.new()
      assert MapSet.equal?(ids, MapSet.new([scheduled.id, grandchild.id]))
    end

    test "raises when project doesn't exist" do
      fake_id = Ecto.UUID.generate()

      assert_raise Ecto.NoResultsError, fn ->
        Projects.list_workspace_projects(fake_id)
      end
    end

    test "sandbox_name_exists?/3 returns true when sandbox with name exists" do
      parent = insert(:project, name: "parent")
      _existing = insert(:sandbox, parent: parent, name: "test-sandbox")

      assert Projects.sandbox_name_exists?(parent.id, "test-sandbox") == true
    end

    test "sandbox_name_exists?/3 returns false when no sandbox with name exists" do
      parent = insert(:project, name: "parent")
      _existing = insert(:sandbox, parent: parent, name: "test-sandbox")

      assert Projects.sandbox_name_exists?(parent.id, "other-name") == false
    end

    test "sandbox_name_exists?/3 excludes specific sandbox ID when provided" do
      parent = insert(:project, name: "parent")
      existing = insert(:sandbox, parent: parent, name: "test-sandbox")

      # Should return false when checking if the same sandbox's name exists
      # (useful for edit operations where we want to allow keeping the same name)
      assert Projects.sandbox_name_exists?(
               parent.id,
               "test-sandbox",
               existing.id
             ) == false
    end

    test "sandbox_name_exists?/3 returns true when different sandbox has same name (edit case)" do
      parent = insert(:project, name: "parent")
      existing1 = insert(:sandbox, parent: parent, name: "test-sandbox")
      _existing2 = insert(:sandbox, parent: parent, name: "other-sandbox")

      # Should return true when trying to rename existing1 to "other-sandbox"
      assert Projects.sandbox_name_exists?(
               parent.id,
               "other-sandbox",
               existing1.id
             ) == true
    end
  end

  describe "descendants_query/1 and descendant_ids/1" do
    test "descendant_ids/1 returns empty list for empty input" do
      assert Projects.descendant_ids([]) == []
    end

    test "descendant_ids/1 returns empty list for project with no children" do
      project = insert(:project)
      assert Projects.descendant_ids([project.id]) == []
    end

    test "descendant_ids/1 returns direct children IDs" do
      parent = insert(:project)
      child1 = insert(:project, parent: parent)
      child2 = insert(:project, parent: parent)

      result = Projects.descendant_ids([parent.id])
      assert Enum.sort(result) == Enum.sort([child1.id, child2.id])
    end

    test "descendant_ids/1 returns all descendants in a deep hierarchy" do
      root = insert(:project)
      child = insert(:project, parent: root)
      grandchild = insert(:project, parent: child)
      great_grandchild = insert(:project, parent: grandchild)

      result = Projects.descendant_ids([root.id])

      assert Enum.sort(result) ==
               Enum.sort([child.id, grandchild.id, great_grandchild.id])
    end

    test "descendant_ids/1 does NOT include the input project IDs" do
      parent = insert(:project)
      _child = insert(:project, parent: parent)

      result = Projects.descendant_ids([parent.id])
      refute parent.id in result
    end

    test "descendant_ids/1 accepts multiple project IDs and returns combined descendants without duplicates" do
      parent1 = insert(:project)
      child1 = insert(:project, parent: parent1)

      parent2 = insert(:project)
      child2 = insert(:project, parent: parent2)

      result = Projects.descendant_ids([parent1.id, parent2.id])
      assert Enum.sort(result) == Enum.sort([child1.id, child2.id])
    end

    test "descendants_query/1 returns a composable Ecto.Query" do
      parent = insert(:project)
      _child = insert(:project, parent: parent)

      query = Projects.descendants_query([parent.id])
      assert %Ecto.Query{} = query
      assert Repo.exists?(query)
    end
  end

  describe "root_id/1" do
    test "returns the project's own id for a root project" do
      project = insert(:project)
      assert Projects.root_id(project) == project.id
      assert Projects.root_id(project.id) == project.id
    end

    test "returns the parent's id for a direct sandbox" do
      parent = insert(:project)
      sandbox = insert(:project, parent: parent)

      assert Projects.root_id(sandbox) == parent.id
      assert Projects.root_id(sandbox.id) == parent.id
    end

    test "walks all the way to the top of a deep chain" do
      grandparent = insert(:project)
      parent = insert(:project, parent: grandparent)
      grandchild = insert(:project, parent: parent)

      assert Projects.root_id(grandchild) == grandparent.id
    end

    test "siblings share the same root" do
      parent = insert(:project)
      a = insert(:project, parent: parent)
      b = insert(:project, parent: parent)

      assert Projects.root_id(a) == parent.id
      assert Projects.root_id(b) == parent.id
    end

    test "returns nil for an unknown project id" do
      assert Projects.root_id(Ecto.UUID.generate()) == nil
    end
  end

  describe "list_descendants/1" do
    test "returns [] for a project with no children" do
      project = insert(:project)
      assert Projects.list_descendants(project.id) == []
    end

    test "returns every descendant of the subtree root, ordered by name" do
      root = insert(:project, name: "root")
      child = insert(:project, name: "alpha", parent: root)
      grandchild = insert(:project, name: "bravo", parent: child)

      assert Projects.list_descendants(root.id) |> Enum.map(& &1.id) ==
               [child.id, grandchild.id]
    end

    test "does not include the subtree root itself" do
      root = insert(:project)
      _child = insert(:project, parent: root)

      refute root.id in Enum.map(Projects.list_descendants(root.id), & &1.id)
    end

    test "returns scheduled-for-deletion descendants alongside active ones" do
      root = insert(:project)
      active = insert(:project, name: "active", parent: root)

      scheduled =
        insert(:project,
          name: "scheduled",
          parent: root,
          scheduled_deletion: DateTime.utc_now() |> DateTime.truncate(:second)
        )

      ids =
        Projects.list_descendants(root.id) |> Enum.map(& &1.id) |> Enum.sort()

      assert ids == Enum.sort([active.id, scheduled.id])
    end
  end

  describe "depth_of/1" do
    test "returns 0 for a root project" do
      root = insert(:project)
      assert Projects.depth_of(root.id) == 0
    end

    test "returns 1 for a direct child sandbox" do
      root = insert(:project)
      sandbox = insert(:project, parent: root)
      assert Projects.depth_of(sandbox.id) == 1
    end

    test "returns the correct depth for a deep chain" do
      root = insert(:project)
      l1 = insert(:project, parent: root)
      l2 = insert(:project, parent: l1)
      l3 = insert(:project, parent: l2)

      assert Projects.depth_of(l3.id) == 3
    end

    test "caps at max_project_tree_depth for chains deeper than the bound" do
      # max_sandbox_nesting_depth = 2 so max_project_tree_depth = 3. Build a
      # chain deeper than the bound to prove `list_ancestors/1` stops walking.
      Mox.stub(Lightning.MockConfig, :max_sandbox_nesting_depth, fn -> 2 end)

      root = insert(:project)
      l1 = insert(:project, parent: root)
      l2 = insert(:project, parent: l1)
      l3 = insert(:project, parent: l2)
      l4 = insert(:project, parent: l3)

      # True depth of l4 is 4, but the CTE bound stops at 3.
      assert Projects.depth_of(l4.id) == 3
    end
  end

  describe "max_project_tree_depth/0" do
    test "returns max_sandbox_nesting_depth + 1 (CTE buffer above legit depth)" do
      assert Projects.max_project_tree_depth() ==
               Lightning.Config.max_sandbox_nesting_depth() + 1
    end
  end

  describe "descendants_query/1 depth bound" do
    test "stops walking past max_project_tree_depth" do
      Mox.stub(Lightning.MockConfig, :max_sandbox_nesting_depth, fn -> 2 end)

      root = insert(:project)
      l1 = insert(:project, parent: root)
      l2 = insert(:project, parent: l1)
      l3 = insert(:project, parent: l2)
      l4 = insert(:project, parent: l3)
      l5 = insert(:project, parent: l4)

      ids = Projects.descendant_ids([root.id])

      assert l1.id in ids
      assert l2.id in ids
      assert l3.id in ids
      assert l4.id in ids
      refute l5.id in ids
    end
  end

  describe "list_workspace_projects/2 depth bound" do
    test "stops walking past max_project_tree_depth" do
      Mox.stub(Lightning.MockConfig, :max_sandbox_nesting_depth, fn -> 2 end)

      root = insert(:project)
      l1 = insert(:project, parent: root)
      l2 = insert(:project, parent: l1)
      l3 = insert(:project, parent: l2)
      l4 = insert(:project, parent: l3)
      l5 = insert(:project, parent: l4)

      %{descendants: descendants} = Projects.list_workspace_projects(root.id)
      ids = Enum.map(descendants, & &1.id)

      assert l1.id in ids
      assert l2.id in ids
      assert l3.id in ids
      assert l4.id in ids
      refute l5.id in ids
    end
  end

  describe "sandbox facade delegates" do
    test "provision_sandbox/3 creates a child project and sets parent_id" do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      {:ok, sandbox} =
        Projects.provision_sandbox(parent, owner, %{name: "sb-1"})

      assert sandbox.parent_id == parent.id
      assert sandbox.name == "sb-1"
    end

    test "update_sandbox/3 updates basic fields on the sandbox" do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      {:ok, sandbox} = Projects.provision_sandbox(parent, owner, %{name: "old"})

      {:ok, updated} =
        Projects.update_sandbox(sandbox, owner, %{name: "new"})

      assert updated.name == "new"
    end

    test "delete_sandbox/2 removes the child project" do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      {:ok, sandbox} =
        Projects.provision_sandbox(parent, owner, %{name: "to-delete"})

      assert {:ok, %Lightning.Projects.Project{}} =
               Projects.delete_sandbox(sandbox, owner)

      refute Repo.get(Lightning.Projects.Project, sandbox.id)
    end
  end

  describe "provision_editing_sandbox/4" do
    test "provisions a sandbox and returns the named clone as a disabled draft" do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      workflow = insert(:workflow, project: parent, name: "payroll")
      insert(:trigger, workflow: workflow, type: :webhook, enabled: true)

      assert {:ok, %{sandbox: sandbox, workflow: cloned}} =
               Projects.provision_editing_sandbox(parent, owner, "payroll", %{
                 name: "payroll-sandbox",
                 env: "dev",
                 color: "#111111"
               })

      assert sandbox.parent_id == parent.id
      assert cloned.name == "payroll"

      assert cloned.state == :draft

      cloned_triggers =
        Lightning.Workflows.get_workflow!(cloned.id, include: [:triggers]).triggers

      refute Enum.any?(cloned_triggers, & &1.enabled)
    end

    test "deletes the orphaned sandbox when the named workflow is not in the clone" do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      insert(:workflow, project: parent, name: "payroll")

      sandbox_ids_before =
        from(p in Project, where: p.parent_id == ^parent.id, select: p.id)
        |> Repo.all()

      assert {:error, :internal_error} =
               Projects.provision_editing_sandbox(
                 parent,
                 owner,
                 "does-not-exist",
                 %{name: "orphan-sandbox", env: "dev", color: "#111111"}
               )

      sandbox_ids_after =
        from(p in Project, where: p.parent_id == ^parent.id, select: p.id)
        |> Repo.all()

      assert sandbox_ids_after == sandbox_ids_before
      refute Repo.get_by(Project, name: "orphan-sandbox", parent_id: parent.id)
    end
  end

  describe "promote_workflow/2" do
    setup do
      owner = insert(:user)

      parent =
        insert(:project, project_users: [%{user_id: owner.id, role: :owner}])

      alpha = insert(:workflow, project: parent, name: "alpha")
      alpha_trigger = insert(:trigger, workflow: alpha, type: :webhook)

      alpha_job =
        insert(:job, workflow: alpha, name: "A1", body: "console.log('alpha');")

      insert(:edge,
        workflow: alpha,
        source_trigger: alpha_trigger,
        target_job: alpha_job,
        condition_type: :always
      )

      {:ok, live_alpha} = Lightning.Workflows.go_live(alpha, owner)

      beta = insert(:workflow, project: parent, name: "beta")
      beta_trigger = insert(:trigger, workflow: beta, type: :webhook)

      beta_job =
        insert(:job, workflow: beta, name: "B1", body: "console.log('beta');")

      insert(:edge,
        workflow: beta,
        source_trigger: beta_trigger,
        target_job: beta_job,
        condition_type: :always
      )

      {:ok, live_beta} = Lightning.Workflows.go_live(beta, owner)

      {:ok, sandbox} = Projects.provision_sandbox(parent, owner, %{name: "sb"})

      sandbox_alpha =
        Lightning.Workflows.get_workflow_by_name(sandbox.id, "alpha")

      %{
        owner: owner,
        parent: parent,
        sandbox: sandbox,
        sandbox_alpha: sandbox_alpha,
        parent_alpha: live_alpha,
        parent_beta: live_beta
      }
    end

    test "merges only the given workflow, leaves the sandbox alive, and keeps siblings live",
         %{
           owner: owner,
           parent: parent,
           sandbox: sandbox,
           sandbox_alpha: sandbox_alpha,
           parent_alpha: parent_alpha,
           parent_beta: parent_beta
         } do
      edit_single_job_body!(sandbox_alpha.id, "console.log('promoted');")

      assert {:ok,
              %{
                parent_project_id: parent_project_id,
                workflow_id: workflow_id
              } = result} = Projects.promote_workflow(sandbox_alpha, owner)

      refute Map.has_key?(result, :archived)
      assert parent_project_id == parent.id
      assert workflow_id == parent_alpha.id

      parent_alpha_jobs =
        Lightning.Workflows.get_workflow(parent_alpha.id, include: [:jobs]).jobs

      assert Enum.any?(
               parent_alpha_jobs,
               &(&1.body == "console.log('promoted');")
             )

      reloaded_alpha =
        Lightning.Workflows.get_workflow(parent_alpha.id, include: [:triggers])

      assert reloaded_alpha.state == :live
      assert Enum.all?(reloaded_alpha.triggers, & &1.enabled)

      assert Repo.reload!(sandbox).scheduled_deletion == nil

      reloaded_beta =
        Lightning.Workflows.get_workflow(parent_beta.id, include: [:triggers])

      assert reloaded_beta.state == :live
      assert Enum.all?(reloaded_beta.triggers, & &1.enabled)
      assert reloaded_beta.lock_version == parent_beta.lock_version
    end

    test "records a promote release on the parent workflow only", %{
      owner: owner,
      sandbox: sandbox,
      sandbox_alpha: sandbox_alpha,
      parent_alpha: parent_alpha,
      parent_beta: parent_beta
    } do
      edit_single_job_body!(sandbox_alpha.id, "console.log('promoted');")

      assert {:ok, %{workflow_id: workflow_id}} =
               Projects.promote_workflow(sandbox_alpha, owner)

      assert workflow_id == parent_alpha.id

      assert [
               %Lightning.Workflows.WorkflowRelease{
                 version_number: 2,
                 kind: :promote,
                 published_by_id: published_by_id,
                 source_project_id: source_project_id
               },
               %Lightning.Workflows.WorkflowRelease{
                 version_number: 1,
                 kind: :go_live
               }
             ] =
               Lightning.Workflows.WorkflowReleases.list_for_workflow(
                 workflow_id
               )

      assert published_by_id == owner.id
      assert source_project_id == sandbox.id

      assert [%Lightning.Workflows.WorkflowRelease{kind: :go_live}] =
               Lightning.Workflows.WorkflowReleases.list_for_workflow(
                 parent_beta.id
               )
    end

    test "returns {:error, :not_a_sandbox} for a workflow in a root project" do
      actor = insert(:user)
      root = insert(:project, project_users: [%{user: actor, role: :owner}])
      workflow = insert(:workflow, project: root, name: "root-wf")

      assert {:error, :not_a_sandbox} =
               Projects.promote_workflow(workflow, actor)
    end

    test "merges for an actor who can merge but cannot delete the sandbox",
         %{
           parent: parent,
           sandbox: sandbox,
           sandbox_alpha: sandbox_alpha,
           parent_alpha: parent_alpha
         } do
      editor = insert(:user)
      insert(:project_user, project: parent, user: editor, role: :editor)

      edit_single_job_body!(sandbox_alpha.id, "console.log('editor promoted');")

      assert {:ok, %{parent_project_id: parent_project_id} = result} =
               Projects.promote_workflow(sandbox_alpha, editor)

      refute Map.has_key?(result, :archived)
      assert parent_project_id == parent.id
      assert Repo.reload!(sandbox).scheduled_deletion == nil

      parent_alpha_jobs =
        Lightning.Workflows.get_workflow(parent_alpha.id, include: [:jobs]).jobs

      assert Enum.any?(
               parent_alpha_jobs,
               &(&1.body == "console.log('editor promoted');")
             )
    end

    defp edit_single_job_body!(workflow_id, body) do
      [job] =
        Lightning.Workflows.get_workflow(workflow_id, include: [:jobs]).jobs

      Repo.update!(Ecto.Changeset.change(job, body: body))
    end
  end

  describe "descendant_of?/3" do
    test "returns true when child is direct descendant of parent" do
      parent = insert(:project, name: "parent")
      child = insert(:project, name: "child", parent: parent)

      # Preload the parent association for the child
      child_with_parent = Repo.preload(child, :parent)

      assert Projects.descendant_of?(child_with_parent, parent)
    end

    test "returns false when projects are siblings (same parent)" do
      parent = insert(:project, name: "parent")
      sibling1 = insert(:project, name: "sibling1", parent: parent)
      sibling2 = insert(:project, name: "sibling2", parent: parent)

      # Preload parent associations
      sibling1_with_parent = Repo.preload(sibling1, :parent)
      sibling2_with_parent = Repo.preload(sibling2, :parent)

      refute Projects.descendant_of?(sibling1_with_parent, sibling2_with_parent)
      refute Projects.descendant_of?(sibling2_with_parent, sibling1_with_parent)
    end

    test "returns true for multi-level descendants (grandchild, great-grandchild, etc.)" do
      root = insert(:project, name: "root")
      child = insert(:project, name: "child", parent: root)
      grandchild = insert(:project, name: "grandchild", parent: child)

      great_grandchild =
        insert(:project, name: "great_grandchild", parent: grandchild)

      # Build the chain with preloaded parents
      great_grandchild = Repo.preload(great_grandchild, :parent)
      grandchild = Repo.preload(grandchild, :parent)
      child = Repo.preload(child, :parent)

      # Update the preloaded associations to form the complete chain
      great_grandchild = %{great_grandchild | parent: grandchild}
      grandchild = %{grandchild | parent: child}
      child = %{child | parent: root}

      great_grandchild = %{
        great_grandchild
        | parent: %{grandchild | parent: child}
      }

      assert Projects.descendant_of?(great_grandchild, root)
      assert Projects.descendant_of?(great_grandchild, child)
      assert Projects.descendant_of?(great_grandchild, grandchild)
      assert Projects.descendant_of?(grandchild, root)
      assert Projects.descendant_of?(grandchild, child)
      assert Projects.descendant_of?(child, root)
    end

    test "returns false when child is the root (no parent)" do
      root = insert(:project, name: "root")
      other_root = insert(:project, name: "other_root")

      # Preload to ensure parent is nil
      root_with_parent = Repo.preload(root, :parent)
      other_root_with_parent = Repo.preload(other_root, :parent)

      refute Projects.descendant_of?(root_with_parent, other_root_with_parent)
      refute Projects.descendant_of?(other_root_with_parent, root_with_parent)
    end

    test "returns false when child has reached the root in the recursive walk" do
      root = insert(:project, name: "root")
      other_root = insert(:project, name: "other_root")

      child_of_other =
        insert(:project, name: "child_of_other", parent: other_root)

      # Preload associations properly
      child_with_parent = Repo.preload(child_of_other, :parent)

      refute Projects.descendant_of?(child_with_parent, root)
    end

    test "returns false when child's parent_id equals root_project.id (stops recursion)" do
      root = insert(:project, name: "root")
      direct_child = insert(:project, name: "direct_child", parent: root)
      other_project = insert(:project, name: "other_project")

      # Preload the parent association
      child_with_parent = Repo.preload(direct_child, :parent)

      # When the child's parent is the root, it should not be considered a descendant of other_project
      refute Projects.descendant_of?(child_with_parent, other_project, root)
    end

    test "handles nil parent_id correctly (stops recursion)" do
      # This has nil parent_id
      root = insert(:project, name: "root")
      other_project = insert(:project, name: "other_project")

      # Preload to ensure parent is nil
      root_with_parent = Repo.preload(root, :parent)

      refute Projects.descendant_of?(root_with_parent, other_project)
    end

    test "uses provided root_project parameter correctly" do
      workspace_root = insert(:project, name: "workspace_root")
      child = insert(:project, name: "child", parent: workspace_root)
      grandchild = insert(:project, name: "grandchild", parent: child)

      # Different workspace
      other_root = insert(:project, name: "other_root")

      # Build proper parent chain
      grandchild = Repo.preload(grandchild, :parent)
      child = Repo.preload(child, :parent)
      grandchild = %{grandchild | parent: %{child | parent: workspace_root}}

      # When root_project is provided, recursion should stop at that root
      assert Projects.descendant_of?(grandchild, child, workspace_root)

      # Should return false when checking against different root
      refute Projects.descendant_of?(grandchild, other_root, workspace_root)
    end

    test "auto-discovers root when root_project parameter is nil" do
      root = insert(:project, name: "auto_discovered_root")
      child = insert(:project, name: "child", parent: root)
      grandchild = insert(:project, name: "grandchild", parent: child)

      # Build parent chain
      grandchild = Repo.preload(grandchild, :parent)
      child = Repo.preload(child, :parent)
      grandchild = %{grandchild | parent: %{child | parent: root}}

      # Should auto-discover root and work correctly
      assert Projects.descendant_of?(grandchild, child, nil)
      assert Projects.descendant_of?(grandchild, root, nil)
    end

    test "complex hierarchy with multiple branches" do
      # Create a complex tree structure
      root = insert(:project, name: "root")

      # Branch 1
      branch1 = insert(:project, name: "branch1", parent: root)
      branch1_child = insert(:project, name: "branch1_child", parent: branch1)

      # Branch 2
      branch2 = insert(:project, name: "branch2", parent: root)
      branch2_child = insert(:project, name: "branch2_child", parent: branch2)

      # Build proper parent chains
      branch1_child = Repo.preload(branch1_child, :parent)
      branch1 = Repo.preload(branch1, :parent)
      branch1_child = %{branch1_child | parent: %{branch1 | parent: root}}

      branch2_child = Repo.preload(branch2_child, :parent)
      branch2 = Repo.preload(branch2, :parent)
      branch2_child = %{branch2_child | parent: %{branch2 | parent: root}}

      # Test relationships within branches
      assert Projects.descendant_of?(branch1_child, branch1)
      assert Projects.descendant_of?(branch1_child, root)
      assert Projects.descendant_of?(branch2_child, branch2)
      assert Projects.descendant_of?(branch2_child, root)

      # Test cross-branch relationships (should be false)
      refute Projects.descendant_of?(branch1_child, branch2)
      refute Projects.descendant_of?(branch2_child, branch1)
      refute Projects.descendant_of?(branch1_child, branch2_child)
    end

    test "edge case: project compared to itself" do
      project = insert(:project, name: "self")
      project_with_parent = Repo.preload(project, :parent)

      # A project is not considered a descendant of itself
      refute Projects.descendant_of?(project_with_parent, project_with_parent)
    end

    test "edge case: deeply nested hierarchy performance" do
      # Test with a very deep hierarchy to ensure it doesn't hit stack overflow
      root = insert(:project, name: "deep_root")

      # Create a chain of 10 levels deep
      deepest =
        Enum.reduce(1..10, root, fn level, parent ->
          insert(:project, name: "level_#{level}", parent: parent)
        end)

      # Build the complete parent chain by preloading recursively
      current = Repo.preload(deepest, :parent)

      # Walk up the chain to build proper associations
      current = build_parent_chain(current)

      assert Projects.descendant_of?(current, root)
    end
  end

  describe "access_root_for_user/2" do
    test "returns the project itself when the user has direct membership on it" do
      user = insert(:user)
      project = insert(:project, project_users: [%{user: user, role: :owner}])

      assert Projects.access_root_for_user(project, user).id == project.id
    end

    test "returns the topmost accessible ancestor when the user is on the root and on a descendant" do
      user = insert(:user)
      root = insert(:project, project_users: [%{user: user, role: :owner}])
      middle = insert(:project, parent: root)

      leaf =
        insert(:project,
          parent: middle,
          project_users: [%{user: user, role: :viewer}]
        )

      assert Projects.access_root_for_user(leaf, user).id == root.id
    end

    test "returns the deepest ancestor the user has access to when intermediates are hidden" do
      user = insert(:user)
      root = insert(:project)

      middle =
        insert(:project,
          parent: root,
          project_users: [%{user: user, role: :admin}]
        )

      leaf =
        insert(:project,
          parent: middle,
          project_users: [%{user: user, role: :viewer}]
        )

      assert Projects.access_root_for_user(leaf, user).id == middle.id
    end

    test "falls back to the project itself when no ancestor is accessible" do
      user = insert(:user)
      root = insert(:project)
      middle = insert(:project, parent: root)

      leaf =
        insert(:project,
          parent: middle,
          project_users: [%{user: user, role: :admin}]
        )

      assert Projects.access_root_for_user(leaf, user).id == leaf.id
    end

    test "honors support users via per-project allow_support_access" do
      support_user = insert(:user, support_user: true)
      root = insert(:project, allow_support_access: true)

      leaf =
        insert(:project,
          parent: root,
          allow_support_access: true
        )

      assert Projects.access_root_for_user(leaf, support_user).id == root.id
    end

    test "does not surface an ancestor whose allow_support_access is false to a support user" do
      support_user = insert(:user, support_user: true)
      root = insert(:project, allow_support_access: false)

      leaf =
        insert(:project,
          parent: root,
          allow_support_access: true
        )

      assert Projects.access_root_for_user(leaf, support_user).id == leaf.id
    end
  end

  describe "display_name_within_access_root/2" do
    test "returns the project name alone when access_root is the project itself" do
      project = insert(:project, name: "acme-workspace")

      assert Projects.display_name_within_access_root(project, project) ==
               "acme-workspace"
    end

    test "joins names from the access root down to the project, stopping at the root" do
      root = insert(:project, name: "acme-workspace")
      middle = insert(:project, name: "acme-staging", parent: root)
      leaf = insert(:project, name: "acme-staging-dev", parent: middle)

      assert Projects.display_name_within_access_root(leaf, root) ==
               "acme-workspace/acme-staging/acme-staging-dev"
    end

    test "truncates at a deeper access root, hiding ancestors above it" do
      root = insert(:project, name: "hidden-root")
      access = insert(:project, name: "user-access-root", parent: root)
      leaf = insert(:project, name: "leaf", parent: access)

      assert Projects.display_name_within_access_root(leaf, access) ==
               "user-access-root/leaf"
    end

    test "falls back to the full ancestor chain when access_root is not in the project's chain" do
      root = insert(:project, name: "acme-workspace")
      project = insert(:project, name: "acme-staging", parent: root)
      unrelated = insert(:project, name: "beta-workspace")

      assert Projects.display_name_within_access_root(project, unrelated) ==
               "acme-workspace/acme-staging"
    end
  end

  describe "data retention notices and who may be sent the project's contents" do
    test "notifies an enrolled admin of a project that requires MFA" do
      user = insert(:user, mfa_enabled: true)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user_id: user.id, role: :admin}]
        )

      {:ok, updated_project} = change_retention_periods(project)

      recipient = Swoosh.Email.Recipient.format(user)
      %{subject: subject} = data_retention_email(updated_project)

      assert_received {:email,
                       %Swoosh.Email{to: [^recipient], subject: ^subject}}
    end

    test "withholds the notice from a disabled admin while a live owner is still notified" do
      disabled_user = insert(:user, disabled: true)
      live_user = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user_id: disabled_user.id, role: :admin},
            %{user_id: live_user.id, role: :owner}
          ]
        )

      {:ok, _updated_project} = change_retention_periods(project)

      live_recipient = Swoosh.Email.Recipient.format(live_user)
      assert_received {:email, %Swoosh.Email{to: [^live_recipient]}}

      disabled_recipient = Swoosh.Email.Recipient.format(disabled_user)
      refute_received {:email, %Swoosh.Email{to: [^disabled_recipient]}}
    end

    test "withholds the notice from an admin scheduled for deletion" do
      user = insert(:user, scheduled_deletion: DateTime.utc_now())

      project =
        insert(:project, project_users: [%{user_id: user.id, role: :admin}])

      {:ok, _updated_project} = change_retention_periods(project)

      recipient = Swoosh.Email.Recipient.format(user)
      refute_received {:email, %Swoosh.Email{to: [^recipient]}}
    end

    test "withholds the notice from an admin who has not enrolled in MFA when the project requires it" do
      user = insert(:user, mfa_enabled: false)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user_id: user.id, role: :admin}]
        )

      {:ok, _updated_project} = change_retention_periods(project)

      recipient = Swoosh.Email.Recipient.format(user)
      refute_received {:email, %Swoosh.Email{to: [^recipient]}}
    end
  end

  describe "visible_project_ids/1" do
    setup do
      user = insert(:user)
      member_of = insert(:project, project_users: [%{user_id: user.id}])
      other = insert(:project)
      %{user: user, member_of: member_of, other: other}
    end

    test "is the projects a person is a member of", %{
      user: user,
      member_of: member_of
    } do
      assert visible_ids(Scope.new(user)) == MapSet.new([member_of.id])
    end

    test "is the projects a superuser is a member of", %{member_of: member_of} do
      superuser = insert(:user, role: :superuser)
      insert(:project_user, project: member_of, user: superuser)

      assert visible_ids(Scope.new(superuser)) == MapSet.new([member_of.id])
    end

    test "is every project to the service account", %{
      member_of: member_of,
      other: other
    } do
      {account, _key} =
        Lightning.ServiceAccountHelpers.service_account_with_key()

      assert visible_ids(Scope.new(account)) ==
               MapSet.new([member_of.id, other.id])
    end

    test "is its own project to a repo connection", %{member_of: member_of} do
      connection = insert(:project_repo_connection, project: member_of)

      assert visible_ids(Scope.new(connection)) == MapSet.new([member_of.id])
    end

    defp visible_ids(scope),
      do: scope |> Projects.visible_project_ids() |> Repo.all() |> MapSet.new()
  end

  describe "paginate_projects_for/2" do
    test "pages the live, top-level projects a person is a member of, by name" do
      user = insert(:user)

      insert(:project, name: "b-project", project_users: [%{user_id: user.id}])
      insert(:project, name: "a-project", project_users: [%{user_id: user.id}])
      insert(:project, name: "c-project")

      insert(:project,
        name: "d-scheduled",
        scheduled_deletion: DateTime.utc_now(),
        project_users: [%{user_id: user.id}]
      )

      page =
        Projects.paginate_projects_for(Scope.new(user), page: 2, page_size: 1)

      assert %Scrivener.Page{
               page_number: 2,
               page_size: 1,
               total_entries: 2,
               total_pages: 2
             } = page

      assert Enum.map(page.entries, & &1.name) == ["b-project"]
    end
  end

  describe "subscribe/0" do
    test "delivers project lifecycle events to the calling process" do
      assert :ok = Projects.subscribe()

      project = insert(:project)
      Lightning.Projects.Events.project_created(project)

      assert_receive %Lightning.Projects.Events.ProjectCreated{project: ^project}

      Lightning.Projects.Events.project_deleted(project)

      assert_receive %Lightning.Projects.Events.ProjectDeleted{project: ^project}
    end
  end

  defp build_parent_chain(project) do
    case project.parent do
      nil ->
        project

      parent ->
        parent_with_chain = build_parent_chain(Repo.preload(parent, :parent))
        %{project | parent: parent_with_chain}
    end
  end

  @spec full_project_fixture(attrs :: Keyword.t()) :: %{optional(any) => any}
  def full_project_fixture(attrs \\ []) when is_list(attrs) do
    %{workflows: [workflow_1, workflow_2]} =
      project = build_full_project(attrs)

    insert(:job,
      name: "unrelated job"
    )

    %{
      project: project,
      workflow_1: workflow_1,
      workflow_2: workflow_2,
      workflow_1_job: hd(workflow_1.jobs),
      workflow_2_job: hd(workflow_2.jobs)
    }
  end

  defp change_retention_periods(project) do
    Projects.update_project(
      project,
      %{
        history_retention_period: 14,
        dataclip_retention_period: 7
      },
      insert(:user)
    )
  end

  defp data_retention_email(updated_project) do
    %{
      subject:
        "The data retention policy for #{updated_project.name} has been modified",
      body: """
      Hi anna,

      The data retention policy for your project, #{updated_project.name}, has been updated. Here are the new details:

      - 14 days history retention
      - input/output (I/O) data is saved for reprocessing
      - 7 days I/O data retention

      This policy can be changed by owners and administrators. If you haven't approved this change, please reset the policy by visiting the URL below:

      #{LightningWeb.Endpoint.url() <> "/projects/#{updated_project.id}/settings#data-storage"}

      OpenFn
      """
    }
  end

  defp dataclip_with_body_and_request(dataclip) do
    reloaded_dataclip = Repo.get(Dataclip, dataclip.id)

    from(Dataclip, select: [:wiped_at, :body, :request])
    |> Lightning.Repo.get(reloaded_dataclip.id)
  end

  # A storage path the local backend refuses to delete: it's a directory, so
  # File.rm/1 answers {:error, :eperm} rather than the {:error, :enoent} it
  # gives for a path that simply holds nothing.
  defp undeletable_path(project) do
    object_path = "exports/#{project.id}/undeletable.zip"

    local_path =
      Lightning.Config.storage(:path) |> Path.expand() |> Path.join(object_path)

    File.mkdir_p!(local_path)
    on_exit(fn -> File.rm_rf!(Path.dirname(local_path)) end)

    object_path
  end

  defp insert_workorder_with_step(
         %{triggers: [trigger], jobs: [job | _]} = workflow,
         days
       ) do
    last_activity = Timex.shift(Lightning.current_time(), days: days)

    insert(:workorder,
      workflow: workflow,
      trigger: trigger,
      dataclip: build(:dataclip),
      last_activity: last_activity,
      runs: [
        build(:run,
          starting_trigger: trigger,
          dataclip: build(:dataclip),
          steps: [build(:step, job: job, finished_at: last_activity)]
        )
      ]
    )
  end

  defp step_of(%WorkOrder{runs: [%Run{steps: [step]}]}), do: step

  defp steps_without_runs_query do
    from(s in Step,
      left_join: rs in RunStep,
      on: rs.step_id == s.id,
      where: is_nil(rs.id)
    )
  end
end
