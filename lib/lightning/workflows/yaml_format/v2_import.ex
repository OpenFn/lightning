defmodule Lightning.Workflows.YamlFormat.V2Import do
  @moduledoc """
  Reads one workflow written in the v2 YAML format that
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` emits, into the
  attributes `Lightning.Workflows.Workflow.changeset/2` takes: `name`, `jobs`,
  `triggers` and `edges`. Each job and trigger gets a new UUID, and the edges
  and cron cursors that named its step id name that instead.

  Credentials (`configuration:`) are not imported: a YAML names a credential
  by its owner and name, which another project needs not have. Each job comes
  in without one.

  Returns `{:error, reason}`, a sentence a person can act on, when the text
  isn't YAML, isn't a workflow, or a step refers to a step that isn't there.
  """

  @trigger_types ~w(webhook cron kafka)
  @literal_conditions ~w(always on_job_success on_job_failure)

  @spec parse(String.t()) :: {:ok, map()} | {:error, String.t()}
  def parse(yaml) when is_binary(yaml) do
    with {:ok, doc} <- read(yaml),
         {:ok, name, steps} <- workflow(doc),
         {:ok, triggers, jobs} <- split(steps),
         {:ok, edges} <- edges(steps, MapSet.new(jobs, & &1["id"])) do
      ids = Map.new(triggers ++ jobs, &{&1["id"], Ecto.UUID.generate()})

      {:ok,
       %{
         "name" => name,
         "jobs" => Enum.map(jobs, &new_ids(&1, ids)),
         "triggers" => Enum.map(triggers, &(&1 |> cursor() |> new_ids(ids))),
         "edges" => Enum.map(edges, &new_ids(&1, ids))
       }}
    end
  end

  def parse(_yaml), do: {:error, "is not YAML text"}

  defp read(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, doc} ->
        {:ok, doc}

      {:error, %{message: message}} ->
        {:error, "is not valid YAML: #{message}"}

      {:error, _other} ->
        {:error, "is not valid YAML"}
    end
  rescue
    _error -> {:error, "is not valid YAML"}
  end

  defp workflow(%{"name" => name, "steps" => steps})
       when is_binary(name) and is_list(steps),
       do: {:ok, name, steps}

  defp workflow(%{"steps" => steps}) when not is_list(steps),
    do: {:error, "has `steps` that is not a list"}

  defp workflow(%{} = doc) when not is_map_key(doc, "steps"),
    do: {:error, "has no `steps` list"}

  defp workflow(%{}), do: {:error, "has no `name`"}

  defp workflow(_doc), do: {:error, "is not a workflow: expected a mapping"}

  defp split(steps) do
    Enum.reduce_while(Enum.with_index(steps), {:ok, [], []}, fn
      {%{"id" => id} = step, _index}, {:ok, triggers, jobs}
      when is_binary(id) ->
        if Map.get(step, "type") in @trigger_types,
          do: {:cont, {:ok, [trigger(step) | triggers], jobs}},
          else: {:cont, {:ok, triggers, [job(step) | jobs]}}

      {_step, index}, _acc ->
        {:halt, {:error, "has a step with no `id` (step #{index + 1})"}}
    end)
    |> case do
      {:ok, triggers, jobs} -> {:ok, Enum.reverse(triggers), Enum.reverse(jobs)}
      error -> error
    end
  end

  defp trigger(step) do
    %{
      "id" => step["id"],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "webhook_reply" => step["webhook_reply"],
      "cron_cursor" => step["cron_cursor"]
    }
    |> reject_nils()
  end

  defp job(step) do
    %{
      "id" => step["id"],
      "name" => step["name"] || step["id"],
      "adaptor" => step["adaptor"],
      "body" => step["expression"]
    }
    |> reject_nils()
  end

  defp cursor(%{"cron_cursor" => step_id} = trigger),
    do:
      trigger
      |> Map.delete("cron_cursor")
      |> Map.put("cron_cursor_job_id", step_id)

  defp cursor(trigger), do: trigger

  @id_keys ~w(id source_job_id source_trigger_id target_job_id cron_cursor_job_id)

  defp new_ids(record, ids) do
    Map.new(record, fn
      {key, step_id} when key in @id_keys -> {key, Map.get(ids, step_id)}
      pair -> pair
    end)
  end

  defp edges(steps, job_ids) do
    steps
    |> Enum.flat_map(fn step ->
      case Map.get(step, "next") do
        next when is_map(next) -> Enum.map(next, &{step, &1})
        _none -> []
      end
    end)
    |> Enum.reduce_while({:ok, []}, fn {step, {target, spec}}, {:ok, acc} ->
      if MapSet.member?(job_ids, target),
        do: {:cont, {:ok, [edge(step, target, spec || %{}) | acc]}},
        else:
          {:halt,
           {:error,
            "has a step `#{step["id"]}` whose `next` names `#{target}`, which is not a job step"}}
    end)
    |> case do
      {:ok, edges} -> {:ok, Enum.reverse(edges)}
      error -> error
    end
  end

  defp edge(step, target, spec) do
    source =
      if Map.get(step, "type") in @trigger_types,
        do: %{"source_trigger_id" => step["id"]},
        else: %{"source_job_id" => step["id"]}

    source
    |> Map.merge(%{
      "target_job_id" => target,
      "enabled" => edge_enabled?(step, spec),
      "condition_label" => spec["label"]
    })
    |> Map.merge(condition(Map.get(spec, "condition", "always")))
    |> reject_nils()
  end

  # An edge out of a trigger is on exactly when its trigger is, as the
  # workflow editor keeps it; the YAML carries that on the trigger alone.
  defp edge_enabled?(step, spec) do
    if Map.get(step, "type") in @trigger_types,
      do: Map.get(step, "enabled", false) == true,
      else: not Map.get(spec, "disabled", false)
  end

  defp condition(literal) when literal in @literal_conditions,
    do: %{"condition_type" => literal}

  defp condition(expression) when is_binary(expression),
    do: %{
      "condition_type" => "js_expression",
      "condition_expression" => String.trim(expression)
    }

  defp condition(_other), do: %{"condition_type" => "always"}

  defp reject_nils(map),
    do: map |> Enum.reject(&is_nil(elem(&1, 1))) |> Map.new()
end
