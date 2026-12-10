defmodule Lightning.Workflows.YamlFormat.Import do
  @moduledoc """
  Reads one workflow written in the v2 (CLI-aligned) YAML format that
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` writes, and turns it
  into the attributes a new workflow is created from: `name`, and `jobs`,
  `triggers` and `edges` that name each other by the YAML's step ids, the
  client ids `LightningWeb.API.WorkflowsController` replaces with UUIDs.

  A step's `configuration` (its credential) is not read: credentials are
  linked in the editor after the import.

  Anything that can't be read answers `{:error, reason}`, a sentence naming
  what is wrong and where.
  """

  @named_conditions ~w(always on_job_success on_job_failure)
  @webhook_replies ~w(before_start after_completion custom)

  @spec to_attrs(String.t()) :: {:ok, map()} | {:error, String.t()}
  def to_attrs(yaml) when is_binary(yaml) do
    with {:ok, document} <- read(yaml),
         :ok <- check_document(document),
         {:ok, steps} <- steps(document["steps"]) do
      {triggers, jobs} = Enum.split_with(steps, &Map.has_key?(&1, "type"))

      with {:ok, edges} <- edges(steps, triggers) do
        {:ok,
         %{
           "name" => document["name"],
           "jobs" => Enum.map(jobs, &job/1),
           "triggers" => Enum.map(triggers, &trigger/1),
           "edges" => edges
         }}
      end
    end
  end

  defp read(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, document} ->
        {:ok, document}

      {:error, %{message: message}} ->
        {:error, "is not valid YAML: " <> message}

      {:error, _other} ->
        {:error, "is not valid YAML"}
    end
  end

  defp check_document(document) when is_map(document) do
    cond do
      not is_binary(document["name"]) or document["name"] == "" ->
        {:error, "has no workflow name: give the document a top-level `name`"}

      not is_list(document["steps"]) ->
        {:error, "has no steps: give the document a top-level `steps` list"}

      true ->
        :ok
    end
  end

  defp check_document(_document),
    do: {:error, "is not a workflow: its top level must be a mapping"}

  defp steps(steps) do
    steps
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {step, index},
                                                     {:ok, acc, seen} ->
      case check_step(step, index, seen) do
        :ok -> {:cont, {:ok, [step | acc], MapSet.put(seen, step["id"])}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, steps, _seen} -> {:ok, Enum.reverse(steps)}
      error -> error
    end
  end

  defp check_step(step, index, seen) when is_map(step) do
    id = step["id"]

    cond do
      not is_binary(id) or id == "" ->
        {:error, "has a step without an `id` at steps[#{index}]"}

      MapSet.member?(seen, id) ->
        {:error, "has two steps with the id `#{id}`"}

      Map.has_key?(step, "type") and step["type"] not in ["webhook", "cron"] ->
        {:error,
         "has a trigger `#{id}` of unknown type: use `webhook` or `cron`"}

      not is_nil(step["next"]) and not is_map(step["next"]) ->
        {:error, "has a step `#{id}` whose `next` is not a mapping"}

      true ->
        :ok
    end
  end

  defp check_step(_step, index, _seen),
    do: {:error, "has a step at steps[#{index}] that is not a mapping"}

  defp job(step) do
    %{
      "id" => step["id"],
      "name" => step["name"] || step["id"],
      "adaptor" => step["adaptor"],
      "body" => step["expression"]
    }
    |> reject_nil()
  end

  defp trigger(step) do
    %{
      "id" => step["id"],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "webhook_reply" =>
        if(step["webhook_reply"] in @webhook_replies,
          do: step["webhook_reply"]
        )
    }
    |> reject_nil()
  end

  defp edges(steps, triggers) do
    trigger_ids = MapSet.new(triggers, & &1["id"])
    ids = MapSet.new(steps, & &1["id"])

    steps
    |> Enum.flat_map(fn step ->
      for {target, edge} <- step["next"] || %{},
          do: {step["id"], target, edge || %{}}
    end)
    |> Enum.reduce_while({:ok, []}, fn {source, target, edge}, {:ok, acc} ->
      if MapSet.member?(ids, target) do
        source_key =
          if MapSet.member?(trigger_ids, source),
            do: "source_trigger_id",
            else: "source_job_id"

        {:cont,
         {:ok, [Map.merge(%{source_key => source}, edge(target, edge)) | acc]}}
      else
        {:halt,
         {:error,
          "has a step `#{source}` whose `next` names `#{target}`, which is not a step"}}
      end
    end)
    |> case do
      {:ok, edges} -> {:ok, Enum.reverse(edges)}
      error -> error
    end
  end

  defp edge(target, edge) when is_map(edge) do
    condition =
      case edge["condition"] do
        nil ->
          %{"condition_type" => "always"}

        named when named in @named_conditions ->
          %{"condition_type" => named}

        js ->
          %{"condition_type" => "js_expression", "condition_expression" => js}
      end

    %{
      "target_job_id" => target,
      "enabled" => edge["disabled"] != true,
      "condition_label" => edge["label"]
    }
    |> Map.merge(condition)
    |> reject_nil()
  end

  defp edge(target, _edge), do: edge(target, %{})

  defp reject_nil(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
