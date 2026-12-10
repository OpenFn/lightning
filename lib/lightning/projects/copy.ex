defmodule Lightning.Projects.Copy do
  @moduledoc """
  Copies a project into a new main project the actor owns: its workflows,
  with their jobs, triggers and edges under new ids, its credential links and
  its collections (empty). Run history, dataclips, members other than the
  actor, sandboxes and the GitHub connection stay behind.

  The copy's triggers are all off, so it doesn't run beside the original
  until someone turns them on, and its webhook triggers get new URLs.

  The workflows travel as a sandbox merge carries them
  (`Lightning.Projects.Sandboxes.merge/4`) into the new, empty project.
  """
  alias Lightning.Accounts.User
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.Sandboxes
  alias Lightning.Repo
  alias Lightning.Workflows

  @doc """
  The changeset the copy's own fields are checked with, as
  `Lightning.Projects.change_own_project/2` checks them.
  """
  @spec change(User.t(), Project.t(), map()) :: Ecto.Changeset.t()
  def change(%User{} = actor, %Project{} = source, attrs),
    do: Projects.change_own_project(actor, attrs(source, attrs))

  @doc """
  Copies `source`. `attrs` may give the copy's `name`, by default the
  source's with `-copy` after it, and `description`, by default the source's.
  """
  @spec copy(Project.t(), User.t(), map()) ::
          {:ok, Project.t()} | {:error, term()}
  def copy(%Project{} = source, %User{} = actor, attrs) do
    Repo.transact(fn ->
      source = Repo.preload(source, :project_credentials, force: true)

      with {:ok, copy} <-
             Projects.create_own_project(actor, attrs(source, attrs)),
           {:ok, copy} <-
             Sandboxes.merge(source, copy, actor, %{
               selected_credential_ids:
                 Enum.map(source.project_credentials, & &1.id)
             }),
           :ok <- turn_triggers_off(copy, actor) do
        {:ok, copy}
      end
    end)
  end

  defp attrs(source, attrs) do
    %{
      "name" => Map.get(attrs, "name") || source.name <> "-copy",
      "description" => Map.get(attrs, "description", source.description)
    }
  end

  defp turn_triggers_off(copy, actor) do
    copy
    |> Repo.preload([workflows: [:jobs, :triggers, :edges]], force: true)
    |> Map.get(:workflows)
    |> Enum.filter(fn workflow -> Enum.any?(workflow.triggers, & &1.enabled) end)
    |> Enum.reduce_while(:ok, fn workflow, :ok ->
      triggers =
        Enum.map(workflow.triggers, &%{"id" => &1.id, "enabled" => false})

      workflow
      |> Workflows.change_workflow(%{"triggers" => triggers})
      |> Workflows.save_workflow(actor)
      |> case do
        {:ok, _workflow} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end
end
