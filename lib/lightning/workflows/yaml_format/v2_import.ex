defmodule Lightning.Workflows.YamlFormat.V2Import do
  @moduledoc """
  Reads one workflow in the v2 (CLI-aligned) YAML format that
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` writes, and answers
  the attributes `Lightning.Workflows.Workflow.changeset/2` takes, with the
  YAML's step ids as the jobs' and triggers' ids.

  Those ids are the client's own, as on `POST /api/projects/:id/workflows`, so
  the caller replaces them with new UUIDs before saving.

  Not read: a job's `configuration` (a credential key, which names nothing in
  another project) and the workflow's `id`. A cron trigger's `cron_cursor`
  names a step id, and comes back as `cron_cursor_job_id`.
  """

  @literal_conditions ~w(always on_job_success on_job_failure)

  @typedoc "Why a document could not be read: where, and a reason for people."
  @type error :: {:error, {:yaml, String.t()}} | {:error, {:shape, String.t()}}

  @doc """
  Parses `yaml` into workflow attributes with string keys: `name`, `jobs`,
  `triggers` and `edges`.

  Answers `{:error, {:yaml, reason}}` when the text is not YAML, and
  `{:error, {:shape, reason}}` when it is YAML but not a workflow.
  """
  @spec parse(String.t()) :: {:ok, map()} | error()
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, %{} = document} ->
        from_document(document)

      {:ok, _other} ->
        {:error, {:shape, "is not a workflow: expected a mapping"}}

      {:error, error} ->
        {:error, {:yaml, yaml_reason(error)}}
    end
  rescue
    error -> {:error, {:yaml, yaml_reason(error)}}
  end

  defp yaml_reason(%{line: line, column: column})
       when is_integer(line) and is_integer(column),
       do: "is not valid YAML (line #{line}, column #{column})"

  defp yaml_reason(_error), do: "is not valid YAML"

  defp from_document(document) do
    steps = Map.get(document, "steps", [])

    cond do
      not is_list(steps) ->
        {:error, {:shape, "is not a workflow: steps must be a list"}}

      not Enum.all?(steps, &is_map/1) ->
        {:error, {:shape, "is not a workflow: each step must be a mapping"}}

      true ->
        {triggers, jobs} = Enum.split_with(steps, &Map.has_key?(&1, "type"))

        {:ok,
         %{
           "name" => Map.get(document, "name"),
           "jobs" => Enum.map(jobs, &job/1),
           "triggers" => Enum.map(triggers, &trigger/1),
           "edges" =>
             Enum.flat_map(triggers, &edges(&1, "source_trigger_id")) ++
               Enum.flat_map(jobs, &edges(&1, "source_job_id"))
         }}
    end
  end

  defp job(step) do
    %{
      "id" => to_id(step["id"]),
      "name" => step["name"] || to_id(step["id"]),
      "adaptor" => step["adaptor"],
      "body" => step["expression"]
    }
    |> reject_nil()
  end

  defp trigger(step) do
    %{
      "id" => to_id(step["id"]),
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "cron_cursor_job_id" => to_id(step["cron_cursor"]),
      "webhook_reply" => step["webhook_reply"],
      "webhook_response_config" => step["webhook_response_config"]
    }
    |> reject_nil()
  end

  defp edges(step, source_key) do
    source = to_id(step["id"])

    case Map.get(step, "next") do
      target when is_binary(target) ->
        [%{source_key => source, "target_job_id" => target}]
        |> Enum.map(&Map.put(&1, "condition_type", "always"))

      %{} = targets ->
        Enum.map(targets, fn {target, spec} ->
          spec = if is_map(spec), do: spec, else: %{}

          spec
          |> condition()
          |> Map.merge(%{
            source_key => source,
            "target_job_id" => to_id(target),
            "condition_label" => spec["label"],
            "enabled" => not Map.get(spec, "disabled", false)
          })
          |> reject_nil()
        end)

      _none ->
        []
    end
  end

  defp condition(%{"condition" => literal}) when literal in @literal_conditions,
    do: %{"condition_type" => literal}

  defp condition(%{"condition" => js} = spec) when is_binary(js),
    do: %{
      "condition_type" => "js_expression",
      "condition_expression" => Map.get(spec, "expression", js)
    }

  defp condition(_spec), do: %{"condition_type" => "always"}

  defp to_id(nil), do: nil
  defp to_id(id), do: to_string(id)

  defp reject_nil(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
