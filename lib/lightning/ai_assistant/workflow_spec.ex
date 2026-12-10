defmodule Lightning.AiAssistant.WorkflowSpec do
  @moduledoc """
  Reads the workflow YAML the AI assistant suggests (Lightning's v1 workflow
  spec, which the assistant speaks) into attributes for
  `Lightning.Workflows.Workflow.changeset/2`.

  The same reading the editor does in the browser (`assets/js/yaml/v1.ts`),
  kept to what a suggestion carries: jobs, webhook and cron triggers, and
  edges. A key that names a job or trigger already in the workflow, by its
  `id`, keeps that record, so its credential and history stay with it; anything
  else is new. Positions and webhook paths are left as they are.
  """
  alias Lightning.Workflows.Workflow

  @doc """
  The workflow attributes the YAML describes, against `workflow` (an existing
  workflow with its jobs and triggers loaded, or `nil` for a new one).
  """
  @spec to_attrs(String.t(), Workflow.t() | nil) ::
          {:ok, map()} | {:error, String.t()}
  def to_attrs(yaml, workflow) do
    with {:ok, %{} = spec} <- parse(yaml),
         {:ok, jobs} <- section(spec, "jobs"),
         {:ok, triggers} <- section(spec, "triggers"),
         {:ok, edges} <- section(spec, "edges") do
      known_jobs = ids(workflow, :jobs)
      known_triggers = ids(workflow, :triggers)

      job_ids =
        Map.new(jobs, fn {key, job} -> {key, id_for(job, known_jobs)} end)

      trigger_ids =
        Map.new(triggers, fn {key, trigger} ->
          {key, id_for(trigger, known_triggers)}
        end)

      with {:ok, trigger_attrs} <- triggers(triggers, trigger_ids, job_ids),
           {:ok, edge_attrs} <- edges(edges, job_ids, trigger_ids) do
        {:ok,
         %{
           "name" => spec["name"] || (workflow && workflow.name),
           "jobs" => jobs(jobs, job_ids),
           "triggers" => trigger_attrs,
           "edges" => edge_attrs
         }}
      end
    else
      {:ok, _not_a_map} -> {:error, "is not a workflow"}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  The attributes that put `workflow` (with its jobs, triggers and edges loaded)
  back as it is now, for reverting a change made over it.
  """
  @spec state_of(Workflow.t()) :: map()
  def state_of(workflow) do
    %{
      "name" => workflow.name,
      "jobs" =>
        Enum.map(workflow.jobs, fn job ->
          %{
            "id" => job.id,
            "name" => job.name,
            "body" => job.body,
            "adaptor" => job.adaptor,
            "project_credential_id" => job.project_credential_id,
            "keychain_credential_id" => job.keychain_credential_id
          }
        end),
      "triggers" =>
        Enum.map(workflow.triggers, fn trigger ->
          %{
            "id" => trigger.id,
            "type" => to_string(trigger.type),
            "enabled" => trigger.enabled,
            "cron_expression" => trigger.cron_expression,
            "cron_cursor_job_id" => trigger.cron_cursor_job_id
          }
        end),
      "edges" =>
        Enum.map(workflow.edges, fn edge ->
          %{
            "id" => edge.id,
            "source_job_id" => edge.source_job_id,
            "source_trigger_id" => edge.source_trigger_id,
            "target_job_id" => edge.target_job_id,
            "condition_type" => to_string(edge.condition_type),
            "condition_expression" => edge.condition_expression,
            "condition_label" => edge.condition_label,
            "enabled" => edge.enabled
          }
        end)
    }
  end

  defp parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, spec} -> {:ok, spec}
      {:error, _reason} -> {:error, "is not valid YAML"}
    end
  end

  defp section(spec, key) do
    case Map.get(spec, key, %{}) do
      nil -> {:ok, %{}}
      %{} = entries -> {:ok, Enum.filter(entries, &match?({_key, %{}}, &1))}
      _other -> {:error, "has #{key} that aren't a map"}
    end
  end

  defp ids(nil, _assoc), do: MapSet.new()

  defp ids(workflow, assoc),
    do: workflow |> Map.fetch!(assoc) |> MapSet.new(& &1.id)

  defp id_for(%{"id" => id}, known) when is_binary(id) do
    if MapSet.member?(known, id), do: id, else: Ecto.UUID.generate()
  end

  defp id_for(_entry, _known), do: Ecto.UUID.generate()

  defp jobs(jobs, job_ids) do
    Enum.map(jobs, fn {key, job} ->
      %{
        "id" => Map.fetch!(job_ids, key),
        "name" => job["name"] || key,
        "adaptor" => job["adaptor"],
        "body" => job["body"]
      }
    end)
  end

  defp triggers(triggers, trigger_ids, job_ids) do
    Enum.reduce_while(triggers, {:ok, []}, fn {key, trigger}, {:ok, acc} ->
      base = %{
        "id" => Map.fetch!(trigger_ids, key),
        "enabled" => Map.get(trigger, "enabled", true)
      }

      case trigger["type"] do
        "webhook" ->
          {:cont, {:ok, [Map.put(base, "type", "webhook") | acc]}}

        "cron" ->
          attrs =
            Map.merge(base, %{
              "type" => "cron",
              "cron_expression" => trigger["cron_expression"],
              "cron_cursor_job_id" => job_ids[trigger["cron_cursor_job"]]
            })

          {:cont, {:ok, [attrs | acc]}}

        _other ->
          {:halt, {:error, "has a trigger of a type it can't apply"}}
      end
    end)
    |> reverse()
  end

  defp edges(edges, job_ids, trigger_ids) do
    Enum.reduce_while(edges, {:ok, []}, fn {_key, edge}, {:ok, acc} ->
      case edge_attrs(edge, job_ids, trigger_ids) do
        {:ok, attrs} -> {:cont, {:ok, [attrs | acc]}}
        error -> {:halt, error}
      end
    end)
    |> reverse()
  end

  defp edge_attrs(edge, job_ids, trigger_ids) do
    with {:ok, target} <- lookup(job_ids, edge["target_job"], "to a job"),
         {:ok, source_job} <- lookup(job_ids, edge["source_job"], "from a job"),
         {:ok, source_trigger} <-
           lookup(trigger_ids, edge["source_trigger"], "from a trigger") do
      {:ok,
       %{
         "id" => Ecto.UUID.generate(),
         "target_job_id" => target,
         "source_job_id" => source_job,
         "source_trigger_id" => source_trigger,
         "condition_type" => edge["condition_type"] || "always",
         "condition_expression" => edge["condition_expression"],
         "condition_label" => edge["condition_label"],
         "enabled" => Map.get(edge, "enabled", true)
       }}
    end
  end

  # A source may be left out; the target may not.
  defp lookup(_ids, nil, "to a job"),
    do: {:error, "has an edge to a job it doesn't define"}

  defp lookup(_ids, nil, _what), do: {:ok, nil}

  defp lookup(ids, key, what) do
    case Map.fetch(ids, key) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, "has an edge #{what} it doesn't define"}
    end
  end

  defp reverse({:ok, list}), do: {:ok, Enum.reverse(list)}
  defp reverse(error), do: error
end
