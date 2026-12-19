defmodule Lightning.Projects.ProjectTest do
  use Lightning.DataCase, async: true
  import Lightning.Factories
  alias Lightning.Projects.Project
  alias Lightning.Repo

  describe "changeset/2 validations" do
    test "requires name and enforces slug format" do
      cs = Project.changeset(%Project{}, %{})
      refute cs.valid?
      assert "can't be blank" in errors_on(cs).name

      cs2 = Project.changeset(%Project{}, %{name: "not ok"})
      refute cs2.valid?
      assert "has invalid format" in errors_on(cs2).name
    end

    test "color must be hex and env must be short slug" do
      ok =
        Project.changeset(%Project{}, %{
          name: "p1",
          color: "#a1b2c3",
          env: "staging_1"
        })

      assert ok.valid?

      bad =
        Project.changeset(%Project{}, %{
          name: "p2",
          color: "blue",
          env: "NOPE!!"
        })

      refute bad.valid?
      assert "must be hex" in errors_on(bad).color
      assert "must be a short slug" in errors_on(bad).env
    end

    test "dataclip_retention_period <= history_retention_period" do
      cs =
        Project.changeset(%Project{}, %{
          name: "p3",
          history_retention_period: 7,
          dataclip_retention_period: 14
        })

      refute cs.valid?

      assert "dataclip retention period must be less or equal to the history retention period" in errors_on(
               cs
             ).dataclip_retention_period
    end

    test "dataclip_retention_period is nulled when history is nil or policy is :erase_all" do
      # history nil
      cs1 =
        Project.changeset(%Project{}, %{
          name: "p4",
          history_retention_period: nil,
          dataclip_retention_period: 7
        })

      assert Ecto.Changeset.get_change(cs1, :dataclip_retention_period) == nil

      # erase_all
      cs2 =
        Project.changeset(%Project{}, %{
          name: "p5",
          retention_policy: :erase_all,
          history_retention_period: 30,
          dataclip_retention_period: 7
        })

      assert Ecto.Changeset.get_change(cs2, :dataclip_retention_period) == nil
    end

    test "turning a project to :erase_all clears its stored dataclip period, and a change to anything but retention leaves it" do
      project =
        insert(:project,
          env: "main",
          history_retention_period: 30,
          dataclip_retention_period: 14
        )

      erasing = Project.changeset(project, %{retention_policy: :erase_all})

      assert erasing.valid?

      assert erasing.changes == %{
               retention_policy: :erase_all,
               dataclip_retention_period: nil
             }

      # A project stored as erase_all with a period, from before the rule.
      stale = %{project | retention_policy: :erase_all}

      assert Project.changeset(stale, %{description: "new"}).changes ==
               %{description: "new"}
    end

    test "refuses a concurrency below 1 or above what the column holds" do
      project = insert(:project)

      assert Project.changeset(project, %{concurrency: 0}).errors == [
               concurrency:
                 {"must be greater than or equal to %{number}",
                  [
                    validation: :number,
                    kind: :greater_than_or_equal_to,
                    number: 1
                  ]}
             ]

      assert Project.changeset(project, %{concurrency: 2_147_483_648}).errors ==
               [
                 concurrency:
                   {"must be less than or equal to %{number}",
                    [
                      validation: :number,
                      kind: :less_than_or_equal_to,
                      number: 2_147_483_647
                    ]}
               ]

      for valid <- [1, 2_147_483_647],
          do: assert(Project.changeset(project, %{concurrency: valid}).valid?)
    end

    test "validates dataclip_retention_period on existing project when only history changes" do
      # Simulate an existing project with dataclip > history (the bug scenario)
      project =
        insert(:project,
          history_retention_period: 30,
          dataclip_retention_period: 14
        )

      # When only history_retention_period is lowered below the existing
      # dataclip_retention_period, the validation should still catch it
      cs = Project.changeset(project, %{history_retention_period: 7})

      refute cs.valid?

      assert "dataclip retention period must be less or equal to the history retention period" in errors_on(
               cs
             ).dataclip_retention_period
    end

    test "disallows parent_id == id (self parent)" do
      proj = insert(:project)
      cs = Project.changeset(proj, %{parent_id: proj.id})
      refute cs.valid?
      assert "cannot be self" in errors_on(cs).parent_id
    end
  end

  describe "unique name scoped to parent (sandboxes)" do
    test "allows duplicate names at top-level and across different parents" do
      # two root projects with the same name are allowed
      assert {:ok, _} =
               %Project{} |> Project.changeset(%{name: "same"}) |> Repo.insert()

      assert {:ok, _} =
               %Project{} |> Project.changeset(%{name: "same"}) |> Repo.insert()

      # same sandbox name under different parents is allowed
      p1 = insert(:project, name: "parent-1")
      p2 = insert(:project, name: "parent-2")

      assert {:ok, _} =
               %Project{}
               |> Project.changeset(%{name: "sandbox", parent_id: p1.id})
               |> Repo.insert()

      assert {:ok, _} =
               %Project{}
               |> Project.changeset(%{name: "sandbox", parent_id: p2.id})
               |> Repo.insert()
    end

    test "rejects duplicate child names under the same parent" do
      parent = insert(:project, name: "parent-x")

      assert {:ok, _} =
               %Project{}
               |> Project.changeset(%{name: "sb", parent_id: parent.id})
               |> Repo.insert()

      {:error, cs} =
        %Project{}
        |> Project.changeset(%{name: "sb", parent_id: parent.id})
        |> Repo.insert()

      assert "has already been taken" in errors_on(cs).name
    end
  end

  describe "deletion_changeset/2" do
    test "requires name confirmation to match" do
      p = insert(:project, name: "demo")

      ok =
        Project.deletion_changeset(p, %{
          "name" => "demo",
          "name_confirmation" => "demo"
        })

      assert ok.valid?

      bad =
        Project.deletion_changeset(p, %{
          "name" => "demo",
          "name_confirmation" => "nope"
        })

      refute bad.valid?
      assert "doesn't match the project name" in errors_on(bad).name_confirmation
    end
  end

  describe "form_changeset/2" do
    test "casts raw_name and derives name via url_safe_name" do
      cs = Project.form_changeset(%Project{}, %{raw_name: "My Cool Project!"})
      assert cs.valid?
      assert Ecto.Changeset.get_change(cs, :raw_name) == "My Cool Project!"
      assert Ecto.Changeset.get_field(cs, :name) == "my-cool-project"
    end

    test "requires raw_name" do
      cs = Project.form_changeset(%Project{}, %{})
      refute cs.valid?
      assert "can't be blank" in errors_on(cs).raw_name
    end

    test "does not cast name directly" do
      cs =
        Project.form_changeset(%Project{}, %{
          raw_name: "good",
          name: "should-be-ignored"
        })

      assert Ecto.Changeset.get_field(cs, :name) == "good"
    end

    test "casts other fields like description and color" do
      cs =
        Project.form_changeset(%Project{}, %{
          raw_name: "test",
          description: "A test project",
          color: "#ff0000"
        })

      assert cs.valid?
      assert Ecto.Changeset.get_field(cs, :description) == "A test project"
      assert Ecto.Changeset.get_field(cs, :color) == "#ff0000"
    end

    test "sets default env for root projects" do
      cs = Project.form_changeset(%Project{}, %{raw_name: "root-proj"})
      assert Ecto.Changeset.get_field(cs, :env) == "main"
    end

    test "requires both raw_name and name when raw_name is blank" do
      for attrs <- [%{raw_name: ""}, %{"raw_name" => ""}] do
        cs = Project.form_changeset(%Project{}, attrs)
        refute cs.valid?

        assert [{"can't be blank", [validation: :required]}] =
                 Keyword.get_values(cs.errors, :raw_name)

        assert [{"can't be blank", [validation: :required]}] =
                 Keyword.get_values(cs.errors, :name)
      end
    end

    test "requires name when raw_name resolves to a blank slug" do
      form_cs = Project.form_changeset(%Project{}, %{raw_name: "!!!"})
      refute form_cs.valid?

      save_cs = Project.changeset(%Project{}, %{name: ""})
      refute save_cs.valid?

      assert "can't be blank" in errors_on(form_cs).name
      assert errors_on(form_cs).name == errors_on(save_cs).name
    end
  end

  describe "form_with_users_changeset/2" do
    test "casts raw_name, derives name, and validates project_users" do
      user = insert(:user)

      cs =
        Project.form_with_users_changeset(%Project{}, %{
          raw_name: "Team Project",
          project_users: [%{user_id: user.id, role: :owner}]
        })

      assert cs.valid?
      assert Ecto.Changeset.get_field(cs, :name) == "team-project"
    end

    test "requires at least one owner" do
      user = insert(:user)

      cs =
        Project.form_with_users_changeset(%Project{}, %{
          raw_name: "no-owner",
          project_users: [%{user_id: user.id, role: :editor}]
        })

      refute cs.valid?
      assert errors_on(cs).owner
    end
  end

  describe "sandbox?/1" do
    test "false for root, true for child" do
      root = insert(:project)
      child = insert(:project, parent: root)
      refute Project.sandbox?(root)
      assert Project.sandbox?(child)
    end
  end
end
