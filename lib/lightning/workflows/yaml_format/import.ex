defmodule Lightning.Workflows.YamlFormat.Import do
  @moduledoc """
  Reads a workflow written in the v2 (CLI-aligned) YAML format, the one
  `Lightning.Workflows.YamlFormat.V2.serialize_workflow/1` writes, into the
  params a new workflow is built from: `name`, `jobs`, `triggers` and `edges`,
  each job and trigger keyed by its step id, as a client sends them on create.

  A step with a `type` of `webhook`, `cron` or `kafka` is a trigger; every other
  step is a job. A step's `next` becomes its edges. A job's `configuration`
  names a credential by its owner and name; an import never links credentials,
  so it is ignored, as are `cron_cursor` and `start`.

  Answers `{:error, reasons}` with each reason as `{path, message}`, the path a
  list of keys and indexes into the YAML document.
  """

  @trigger_types ~w(webhook cron kafka)

  @type reason :: {[String.t() | non_neg_integer()], String.t()}

  @spec parse(String.t()) :: {:ok, map()} | {:error, [reason()]}
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, %{} = document} ->
        from_document(document)

      {:ok, _other} ->
        {:error, [{[], "must be a YAML mapping with name and steps"}]}

      {:error, error} ->
        {:error, [{[], "is not valid YAML: " <> message(error)}]}
    end
  end

  defp message(%{message: message}) when is_binary(message), do: message
  defp message(error), do: inspect(error)

  defp from_document(document) do
    steps = Map.get(document, "steps")

    reasons =
      cond do
        not is_binary(Map.get(document, "name")) ->
          [{["name"], "can't be blank"}]

        true ->
          []
      end ++
        cond do
          is_nil(steps) -> [{["steps"], "can't be blank"}]
          not is_list(steps) -> [{["steps"], "must be a list"}]
          true -> step_reasons(steps)
        end

    if reasons == [],
      do: {:ok, to_params(document["name"], steps)},
      else: {:error, reasons}
  end

  defp step_reasons(steps) do
    ids =
      for %{"id" => id} <- steps, is_binary(id), do: id

    steps
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"id" => id} = step, index} when is_binary(id) ->
        next_reasons(step, index, ids)

      {_step, index} ->
        [{["steps", index, "id"], "can't be blank"}]
    end)
    |> Kernel.++(duplicate_reasons(ids))
  end

  defp duplicate_reasons(ids) do
    for {id, count} <- Enum.frequencies(ids),
        count > 1,
        do: {["steps"], "has more than one step with id #{id}"}
  end

  defp next_reasons(%{"next" => next}, index, ids) when is_map(next) do
    for {target, _edge} <- next,
        target not in ids,
        do: {["steps", index, "next", target], "names no step"}
  end

  defp next_reasons(%{"next" => next}, index, ids) when is_binary(next),
    do: next_reasons(%{"next" => %{next => %{}}}, index, ids)

  defp next_reasons(%{"next" => nil}, _index, _ids), do: []

  defp next_reasons(%{"next" => _other}, index, _ids),
    do: [{["steps", index, "next"], "must be a mapping of step ids"}]

  defp next_reasons(_step, _index, _ids), do: []

  defp to_params(name, steps) do
    {triggers, jobs} = Enum.split_with(steps, &(&1["type"] in @trigger_types))
    trigger_ids = MapSet.new(triggers, & &1["id"])

    %{
      "name" => name,
      "jobs" => Enum.map(jobs, &job/1),
      "triggers" => Enum.map(triggers, &trigger/1),
      "edges" =>
        Enum.flat_map(steps, &edges(&1, MapSet.member?(trigger_ids, &1["id"])))
    }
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

  defp trigger(step) do
    %{
      "id" => step["id"],
      "type" => step["type"],
      "enabled" => Map.get(step, "enabled", false),
      "cron_expression" => step["cron_expression"],
      "webhook_reply" => step["webhook_reply"]
    }
    |> reject_nil()
  end

  defp edges(%{"next" => next} = step, trigger?) when is_binary(next),
    do: edges(%{step | "next" => %{next => %{}}}, trigger?)

  defp edges(%{"id" => source, "next" => next}, trigger?) when is_map(next) do
    source_key = if trigger?, do: "source_trigger_id", else: "source_job_id"

    for {target, edge} <- next do
      edge = if is_map(edge), do: edge, else: %{}

      Map.merge(
        %{
          "id" => Ecto.UUID.generate(),
          source_key => source,
          "target_job_id" => target,
          "enabled" => not Map.get(edge, "disabled", false),
          "condition_label" => edge["label"]
        },
        condition(edge["condition"], trigger?)
      )
      |> reject_nil()
    end
  end

  defp edges(_step, _trigger?), do: []

  defp condition(nil, true), do: %{"condition_type" => "always"}
  defp condition(nil, false), do: %{"condition_type" => "on_job_success"}

  defp condition(type, _trigger?)
       when type in ~w(always on_job_success on_job_failure),
       do: %{"condition_type" => type}

  defp condition(expression, _trigger?) when is_binary(expression),
    do: %{
      "condition_type" => "js_expression",
      "condition_expression" => String.trim_trailing(expression)
    }

  defp condition(_other, _trigger?), do: %{"condition_type" => "always"}

  defp reject_nil(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)
end
