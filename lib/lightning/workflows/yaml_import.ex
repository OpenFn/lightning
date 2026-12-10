defmodule Lightning.Workflows.YamlImport do
  @moduledoc """
  Reads a workflow written in the v2 portability YAML that
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` writes, and turns it
  into the parameters `Lightning.Workflows.Workflow.changeset/2` takes, with
  each job and trigger carrying its step id as its `id`, which the edges name.

  The caller replaces those ids with UUIDs before saving, as a workflow created
  through the API has them replaced.

  A document that can't be read answers `{:error, reason}`, where `reason` is a
  sentence saying what is wrong with it.

  Steps' `configuration` (a credential key) is not carried: a credential is
  attached to a project, and the YAML names it by a key that means nothing in
  another project.
  """

  @trigger_types ~w(webhook cron kafka)
  @literal_conditions ~w(always on_job_success on_job_failure)

  @spec to_params(String.t()) :: {:ok, map()} | {:error, String.t()}
  def to_params(yaml) when is_binary(yaml) do
    with {:ok, document} <- read(yaml),
         {:ok, name, steps} <- shape(document),
         {:ok, steps} <- check_steps(steps) do
      {triggers, jobs} = Enum.split_with(steps, &trigger?/1)

      {:ok,
       %{
         "name" => name,
         "triggers" => Enum.map(triggers, &trigger/1),
         "jobs" => Enum.map(jobs, &job/1),
         "edges" => Enum.flat_map(steps, &edges/1)
       }}
    end
  end

  def to_params(_yaml), do: {:error, "must be a string of YAML"}

  defp read(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, document} ->
        {:ok, document}

      {:error, %{message: message}} ->
        {:error, "is not valid YAML: #{message}"}

      {:error, _other} ->
        {:error, "is not valid YAML"}
    end
  rescue
    _error -> {:error, "is not valid YAML"}
  end

  defp shape(%{"steps" => steps} = document) when is_list(steps) do
    case document["name"] do
      name when is_binary(name) and name != "" -> {:ok, name, steps}
      _missing -> {:error, "has no workflow name: add a top-level `name`"}
    end
  end

  defp shape(%{} = _document),
    do: {:error, "has no steps: add a top-level `steps` list"}

  defp shape(_document),
    do: {:error, "is not a workflow: expected a mapping with `name` and `steps`"}

  defp check_steps(steps) do
    steps
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, MapSet.new()}, fn
      {%{"id" => id}, index}, {:ok, seen} when is_binary(id) and id != "" ->
        if MapSet.member?(seen, id),
          do: {:halt, {:error, "step #{index} repeats the id `#{id}`"}},
          else: {:cont, {:ok, MapSet.put(seen, id)}}

      {_step, index}, _acc ->
        {:halt, {:error, "step #{index} has no `id`"}}
    end)
    |> case do
      {:ok, _seen} -> {:ok, steps}
      error -> error
    end
  end

  defp trigger?(step), do: step["type"] in @trigger_types

  defp trigger(step) do
    %{
      "id" => step["id"],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"]
    }
    |> reject_nil()
  end

  defp job(step) do
    %{
      "id" => step["id"],
      "name" => step["name"] || step["id"],
      "adaptor" => step["adaptor"],
      "body" => step["expression"]
    }
    |> reject_nil()
  end

  defp edges(step) do
    source_key =
      if trigger?(step), do: "source_trigger_id", else: "source_job_id"

    step
    |> Map.get("next")
    |> next_targets()
    |> Enum.map(fn {target, options} ->
      Map.merge(
        %{source_key => step["id"], "target_job_id" => target},
        condition(options)
      )
    end)
  end

  defp next_targets(nil), do: []
  defp next_targets(target) when is_binary(target), do: [{target, %{}}]

  defp next_targets(%{} = targets),
    do: Enum.map(targets, fn {target, opts} -> {target, opts || %{}} end)

  defp next_targets(_other), do: []

  defp condition(options) when is_map(options) do
    {type, expression} =
      case options["condition"] do
        nil -> {"always", nil}
        literal when literal in @literal_conditions -> {literal, nil}
        body -> {"js_expression", options["expression"] || body}
      end

    %{
      "condition_type" => type,
      "condition_expression" => expression,
      "condition_label" => options["label"],
      "enabled" => options["disabled"] != true
    }
    |> reject_nil()
  end

  defp condition(_options), do: %{"condition_type" => "always"}

  defp reject_nil(map),
    do: Map.reject(map, fn {_key, value} -> is_nil(value) end)
end
