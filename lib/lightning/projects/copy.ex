defmodule Lightning.Projects.Copy do
  @moduledoc """
  Copies a project into a new root project that the copier owns.

  The copy gets the source's description and its workflows, with their jobs,
  triggers and edges under fresh ids. Every trigger in the copy starts disabled,
  so the copy runs nothing until someone turns it on. Credentials, members,
  collections, channels and history are not copied: the copier is the only
  member, and jobs that used a credential lose the link.

  The copy goes through `Lightning.Projects.Provisioner.import_document/4`, so it
  is validated, limited, audited and snapshotted as a deploy would be.
  """
  alias Lightning.Accounts.User
  alias Lightning.Projects.Project
  alias Lightning.Projects.Provisioner

  @doc """
  Creates a copy of `source` owned by `user`, named `name`.

  Returns the new project, a changeset refused on its fields, or a usage
  limiter refusal.
  """
  @spec copy_project(Project.t(), User.t(), String.t() | nil) ::
          {:ok, Project.t()}
          | {:error, Ecto.Changeset.t()}
          | {:error, :concurrent_edit}
          | Lightning.Extensions.UsageLimiting.error()
  def copy_project(%Project{} = source, %User{} = user, name) do
    Provisioner.import_document(nil, user, document(source, name))
  end

  @doc """
  The name a copy of `source` takes when none is given.
  """
  @spec default_name(Project.t()) :: String.t()
  def default_name(%Project{name: name}), do: "#{name}-copy"

  defp document(source, name) do
    source = Provisioner.preload_dependencies(source)

    %{
      "id" => Ecto.UUID.generate(),
      "name" => name || default_name(source),
      "description" => source.description,
      "workflows" => Enum.map(source.workflows, &workflow/1)
    }
  end

  defp workflow(workflow) do
    ids =
      Map.new(
        Enum.map(workflow.jobs, & &1.id) ++ Enum.map(workflow.triggers, & &1.id),
        &{&1, Ecto.UUID.generate()}
      )

    %{
      "id" => Ecto.UUID.generate(),
      "name" => workflow.name,
      "jobs" =>
        Enum.map(workflow.jobs, fn job ->
          %{
            "id" => ids[job.id],
            "name" => job.name,
            "adaptor" => job.adaptor,
            "body" => job.body
          }
        end),
      "triggers" =>
        Enum.map(workflow.triggers, fn trigger ->
          %{
            "id" => ids[trigger.id],
            "type" => to_string(trigger.type),
            "cron_expression" => trigger.cron_expression,
            "enabled" => false
          }
        end),
      "edges" =>
        Enum.map(workflow.edges, fn edge ->
          %{
            "id" => Ecto.UUID.generate(),
            "source_trigger_id" => ids[edge.source_trigger_id],
            "source_job_id" => ids[edge.source_job_id],
            "target_job_id" => ids[edge.target_job_id],
            "condition_type" => to_string(edge.condition_type),
            "condition_expression" => edge.condition_expression,
            "condition_label" => edge.condition_label,
            "enabled" => edge.enabled
          }
        end)
    }
  end
end
