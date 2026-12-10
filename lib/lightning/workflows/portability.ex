defmodule Lightning.Workflows.Portability do
  @moduledoc """
  Moves a workflow in and out of a project as data: reading the v2 workflow
  YAML (`Lightning.Workflows.YamlFormat.V2`) into the attributes a new
  workflow is created from, and building the attributes of a copy of a saved
  workflow.

  Both answer attributes for `Lightning.Workflows.Workflow.changeset/2`, with
  fresh UUIDs on every job, trigger and edge, so the caller validates and saves
  them as any new workflow.
  """
  alias Lightning.Workflows.Workflow

  @trigger_types ~w(webhook cron kafka)
  @conditions ~w(always on_job_success on_job_failure)

  @doc """
  Reads workflow YAML in the v2 format into new-workflow attributes.

  Returns `{:error, reason}` with a sentence saying why when the text isn't
  YAML, or isn't a mapping with a `steps` list. A step's `configuration`
  (credential) is not read: credentials are linked in the editor after an
  import.
  """
  @spec from_yaml(String.t()) :: {:ok, map()} | {:error, String.t()}
  def from_yaml(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, %{} = doc} -> from_document(doc)
      {:ok, _other} -> {:error, "is not a YAML mapping"}
      {:error, %{message: message}} -> {:error, "is not valid YAML: " <> message}
      {:error, _other} -> {:error, "is not valid YAML"}
    end
  end

  defp from_document(%{"steps" => steps} = doc) when is_list(steps) do
    if Enum.all?(steps, &(is_map(&1) and is_binary(&1["id"]))) do
      ids = Map.new(steps, &{&1["id"], Ecto.UUID.generate()})
      {triggers, jobs} = Enum.split_with(steps, &(&1["type"] in @trigger_types))

      {:ok,
       %{
         "name" => doc["name"],
         "jobs" => Enum.map(jobs, &job(&1, ids)),
         "triggers" => Enum.map(triggers, &trigger(&1, ids)),
         "edges" => Enum.flat_map(steps, &edges(&1, ids, &1 in triggers))
       }}
    else
      {:error, "has a step without an id"}
    end
  end

  defp from_document(_doc), do: {:error, "has no steps list"}

  defp job(step, ids) do
    %{
      "id" => ids[step["id"]],
      "name" => step["name"] || step["id"],
      "adaptor" => step["adaptor"],
      "body" => step["expression"]
    }
    |> reject_nil()
  end

  defp trigger(step, ids) do
    %{
      "id" => ids[step["id"]],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "webhook_reply" => step["webhook_reply"]
    }
    |> reject_nil()
  end

  defp edges(step, ids, from_trigger?) do
    source_key = if from_trigger?, do: "source_trigger_id", else: "source_job_id"

    step
    |> Map.get("next")
    |> next_targets()
    |> Enum.map(fn {target, rule} ->
      %{
        "id" => Ecto.UUID.generate(),
        source_key => ids[step["id"]],
        # An unknown target keeps its name, so the changeset refuses it.
        "target_job_id" => Map.get(ids, target, target),
        "enabled" => not Map.get(rule, "disabled", false),
        "condition_label" => rule["label"]
      }
      |> Map.merge(condition(rule["condition"], from_trigger?))
      |> reject_nil()
    end)
  end

  defp next_targets(nil), do: []
  defp next_targets(target) when is_binary(target), do: [{target, %{}}]

  defp next_targets(%{} = next),
    do: Enum.map(next, fn {target, rule} -> {target, rule || %{}} end)

  defp next_targets(_other), do: []

  defp condition(nil, true), do: %{"condition_type" => "always"}
  defp condition(nil, false), do: %{"condition_type" => "on_job_success"}

  defp condition(condition, _from_trigger?) when condition in @conditions,
    do: %{"condition_type" => condition}

  defp condition(expression, _from_trigger?),
    do: %{
      "condition_type" => "js_expression",
      "condition_expression" => String.trim_trailing(to_string(expression))
    }

  @doc """
  The attributes of a copy of `workflow`, which must have its jobs, triggers
  and edges loaded, named `name`. Every trigger of the copy is disabled, so a
  copy never starts runs until someone turns it on; a webhook trigger gets a
  new URL from its new id.
  """
  @spec copy_attrs(Workflow.t(), String.t()) :: map()
  def copy_attrs(%Workflow{} = workflow, name) do
    ids =
      Map.new(
        Enum.map(workflow.jobs, & &1.id) ++ Enum.map(workflow.triggers, & &1.id),
        &{&1, Ecto.UUID.generate()}
      )

    %{
      "name" => name,
      "concurrency" => workflow.concurrency,
      "enable_job_logs" => workflow.enable_job_logs,
      "positions" => copy_positions(workflow.positions, ids),
      "jobs" =>
        Enum.map(workflow.jobs, fn job ->
          %{
            "id" => ids[job.id],
            "name" => job.name,
            "adaptor" => job.adaptor,
            "body" => job.body,
            "project_credential_id" => job.project_credential_id,
            "keychain_credential_id" => job.keychain_credential_id
          }
        end),
      "triggers" =>
        Enum.map(workflow.triggers, fn trigger ->
          %{
            "id" => ids[trigger.id],
            "type" => trigger.type,
            "enabled" => false,
            "comment" => trigger.comment,
            "cron_expression" => trigger.cron_expression,
            "cron_cursor_job_id" => ids[trigger.cron_cursor_job_id],
            "webhook_reply" => trigger.webhook_reply
          }
        end),
      "edges" =>
        Enum.map(workflow.edges, fn edge ->
          %{
            "id" => Ecto.UUID.generate(),
            "source_job_id" => ids[edge.source_job_id],
            "source_trigger_id" => ids[edge.source_trigger_id],
            "target_job_id" => ids[edge.target_job_id],
            "condition_type" => edge.condition_type,
            "condition_expression" => edge.condition_expression,
            "condition_label" => edge.condition_label,
            "enabled" => edge.enabled
          }
        end)
    }
  end

  defp copy_positions(nil, _ids), do: nil

  defp copy_positions(positions, ids) do
    for {id, position} <- positions, Map.has_key?(ids, id), into: %{} do
      {ids[id], position}
    end
  end

  defp reject_nil(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
