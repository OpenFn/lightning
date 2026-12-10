defmodule Lightning.Workflows.YamlFormat.V2Import do
  @moduledoc """
  Reads one workflow written in the v2 (CLI-aligned) YAML format that
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` writes, and turns it
  into the attributes `Lightning.Workflows.Workflow.changeset/2` takes.

  Each step's `id` becomes the job's or trigger's id, so the attributes carry
  the YAML's own ids, as a create request's body does; the caller replaces them
  with UUIDs. Edges come from each step's `next`. A step's `configuration` (a
  credential key) is dropped: a key names a credential in the exporting
  project, not this one.

  Errors name where in the YAML they are, never what it said.
  """

  @literal_conditions ~w(always on_job_success on_job_failure)

  @type error :: {[String.t() | non_neg_integer()], String.t(), atom()}

  @doc """
  The workflow attributes `yaml` describes, or every problem found, each as
  `{location, message, code}` where location is a list of keys into the YAML
  document.
  """
  @spec to_workflow_attrs(String.t()) :: {:ok, map()} | {:error, [error()]}
  def to_workflow_attrs(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, %{} = doc} -> from_document(doc)
      {:ok, _not_a_map} -> {:error, [{[], "is not a YAML mapping", :type}]}
      {:error, error} -> {:error, [{[], syntax_message(error), :format}]}
    end
  rescue
    _error -> {:error, [{[], "is not valid YAML", :format}]}
  end

  defp syntax_message(%{line: line, column: column})
       when is_integer(line) and is_integer(column),
       do: "is not valid YAML (line #{line}, column #{column})"

  defp syntax_message(_error), do: "is not valid YAML"

  defp from_document(doc) do
    steps = Map.get(doc, "steps")

    {steps_errors, steps} =
      case steps do
        list when is_list(list) and list != [] ->
          {[], list}

        _missing ->
          {[{["steps"], "must be a non-empty list of steps", :required}], []}
      end

    {triggers, jobs, step_errors} =
      steps
      |> Enum.with_index()
      |> Enum.reduce({[], [], []}, fn {step, index}, {ts, js, errs} ->
        case read_step(step, index) do
          {:trigger, trigger} -> {[trigger | ts], js, errs}
          {:job, job} -> {ts, [job | js], errs}
          {:error, step_errs} -> {ts, js, errs ++ step_errs}
        end
      end)

    trigger_ids = MapSet.new(triggers, & &1["id"])

    edges =
      steps
      |> Enum.with_index()
      |> Enum.flat_map(fn {step, index} ->
        read_next(step, index, trigger_ids)
      end)

    {edges, edge_errors} =
      Enum.split_with(edges, &match?(%{}, &1))

    errors =
      name_errors(doc["name"]) ++ steps_errors ++ step_errors ++ edge_errors

    if errors == [] do
      {:ok,
       %{
         "name" => doc["name"],
         "jobs" => Enum.reverse(jobs),
         "triggers" => Enum.reverse(triggers),
         "edges" => edges
       }}
    else
      {:error, errors}
    end
  end

  defp name_errors(name) when is_binary(name) and name != "", do: []
  defp name_errors(_name), do: [{["name"], "can't be blank", :required}]

  defp read_step(%{"id" => id} = step, index) when is_binary(id) and id != "" do
    case step do
      %{"type" => type} when type in ["webhook", "cron"] ->
        {:trigger, trigger_attrs(step)}

      %{"type" => _other} ->
        {:error,
         [{["steps", index, "type"], "must be webhook or cron", :not_allowed}]}

      _job ->
        {:job,
         %{
           "id" => id,
           "name" => step["name"] || id,
           "adaptor" => step["adaptor"],
           "body" => step["expression"]
         }
         |> reject_nil()}
    end
  end

  defp read_step(%{}, index),
    do: {:error, [{["steps", index, "id"], "can't be blank", :required}]}

  defp read_step(_step, index),
    do: {:error, [{["steps", index], "must be a mapping", :type}]}

  defp trigger_attrs(step) do
    response_config =
      case step["webhook_response_config"] do
        %{} = config ->
          Map.take(config, ["success_code", "error_code"])

        _none ->
          nil
      end

    %{
      "id" => step["id"],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "cron_cursor_job_id" => step["cron_cursor"],
      "webhook_reply" => step["webhook_reply"],
      "webhook_response_config" => response_config,
      "custom_path" => step["custom_path"],
      "comment" => step["comment"]
    }
    |> reject_nil()
  end

  defp read_next(%{"id" => source} = step, index, trigger_ids)
       when is_binary(source) do
    source_key =
      if MapSet.member?(trigger_ids, source),
        do: "source_trigger_id",
        else: "source_job_id"

    case Map.get(step, "next") do
      nil ->
        []

      target when is_binary(target) ->
        [
          %{
            source_key => source,
            "target_job_id" => target,
            "condition_type" => "always"
          }
        ]

      %{} = targets ->
        Enum.map(targets, fn {target, edge} ->
          edge_attrs(source_key, source, target, edge || %{})
        end)

      _other ->
        [{["steps", index, "next"], "must be a step id or a mapping", :type}]
    end
  end

  defp read_next(_step, _index, _trigger_ids), do: []

  defp edge_attrs(source_key, source, target, edge) when is_map(edge) do
    {condition_type, expression} =
      case edge["condition"] do
        nil -> {"always", nil}
        literal when literal in @literal_conditions -> {literal, nil}
        js when is_binary(js) -> {"js_expression", String.trim(js)}
        _other -> {"always", nil}
      end

    %{
      source_key => source,
      "target_job_id" => target,
      "condition_type" => condition_type,
      "condition_expression" => expression,
      "condition_label" => edge["label"],
      "enabled" => !Map.get(edge, "disabled", false)
    }
    |> reject_nil()
  end

  defp edge_attrs(source_key, source, target, _edge),
    do: edge_attrs(source_key, source, target, %{})

  defp reject_nil(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
