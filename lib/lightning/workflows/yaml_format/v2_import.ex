defmodule Lightning.Workflows.YamlFormat.V2Import do
  @moduledoc """
  Reads one workflow in the v2 YAML format (the format
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` writes) into the
  params `Lightning.Workflows.Workflow.changeset/2` takes.

  The params name jobs and triggers by their YAML step ids, the way a client
  names them in `POST /api/projects/:project_id/workflows`, so the caller still
  has to swap those for UUIDs. `cron_cursor` is carried as
  `cron_cursor_job_id` holding the step id, for the same swap.

  A step's `configuration` (a credential key) is not read: a key names a
  credential by its owner and name, which another project or instance needn't
  have, so an imported job starts with no credential.

  Refusals are `{:error, [{location, {message, opts}}]}`, each located under
  `["code"]` so a route can report them as body entries.
  """

  @conditions ~w(always on_job_success on_job_failure)

  @type entry :: {[String.t() | non_neg_integer()], {String.t(), keyword()}}

  @spec parse(String.t()) :: {:ok, map()} | {:error, [entry()]}
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, %{} = doc} ->
        to_params(doc)

      {:ok, _not_a_map} ->
        refuse([], "must be a YAML mapping with a name and steps", :type)

      {:error, %{line: line, column: column}} ->
        refuse(
          [],
          "is not valid YAML (line %{line}, column %{column})",
          :invalid,
          line: line,
          column: column
        )

      {:error, _reason} ->
        refuse([], "is not valid YAML", :invalid)
    end
  end

  def parse(_not_a_string),
    do: refuse([], "must be a string of YAML", :type)

  defp to_params(doc) do
    steps = Map.get(doc, "steps")

    cond do
      not is_binary(Map.get(doc, "name")) ->
        refuse(["name"], "is required", :required)

      not is_list(steps) ->
        refuse(["steps"], "must be a list of steps", :required)

      true ->
        steps_to_params(doc["name"], steps)
    end
  end

  defp steps_to_params(name, steps) do
    entries =
      steps
      |> Enum.with_index()
      |> Enum.flat_map(fn
        {%{"id" => id}, _index} when is_binary(id) ->
          []

        {_step, index} ->
          [{["code", "steps", index, "id"], {"is required", code: :required}}]
      end)

    if entries == [] do
      {triggers, jobs} = Enum.split_with(steps, &Map.has_key?(&1, "type"))

      {:ok,
       %{
         "name" => name,
         "jobs" => Enum.map(jobs, &job/1),
         "triggers" => Enum.map(triggers, &trigger/1),
         "edges" => Enum.flat_map(steps, &edges(&1, triggers))
       }}
    else
      {:error, entries}
    end
  end

  defp job(step) do
    %{
      "id" => step["id"],
      "name" => step["name"] || step["id"],
      "adaptor" => step["adaptor"] || "@openfn/language-common@latest",
      "body" => step["expression"] || ""
    }
  end

  defp trigger(step) do
    %{
      "id" => step["id"],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "cron_cursor_job_id" => step["cron_cursor"],
      "webhook_reply" => step["webhook_reply"],
      "webhook_response_config" => step["webhook_response_config"]
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp edges(%{"id" => source, "next" => next} = _step, triggers)
       when is_map(next) do
    source_key =
      if Enum.any?(triggers, &(&1["id"] == source)),
        do: "source_trigger_id",
        else: "source_job_id"

    Enum.map(next, fn {target, edge} ->
      edge = if is_map(edge), do: edge, else: %{}

      %{
        source_key => source,
        "target_job_id" => target,
        "enabled" => not Map.get(edge, "disabled", false),
        "condition_label" => edge["label"]
      }
      |> Map.merge(condition(edge))
    end)
  end

  defp edges(%{"id" => source, "next" => target}, triggers)
       when is_binary(target),
       do: edges(%{"id" => source, "next" => %{target => %{}}}, triggers)

  defp edges(_step, _triggers), do: []

  defp condition(%{"condition" => condition}) when condition in @conditions,
    do: %{"condition_type" => condition}

  defp condition(%{"condition" => body}) when is_binary(body),
    do: %{
      "condition_type" => "js_expression",
      "condition_expression" => String.trim_trailing(body)
    }

  defp condition(_edge), do: %{"condition_type" => "always"}

  defp refuse(path, message, code, opts \\ []),
    do: {:error, [{["code" | path], {message, Keyword.put(opts, :code, code)}}]}
end
