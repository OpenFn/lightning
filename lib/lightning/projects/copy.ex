defmodule Lightning.Projects.Copy do
  @moduledoc """
  Turns a project's provisioning document into the document of a new,
  separate project that copies it, for `Lightning.Projects.Provisioner`.

  Every record in the document, the project, its workflows, jobs, triggers,
  edges, credential links and collections, gets a new id, and every reference
  to an old id follows it. What the copy carries:

    * its workflows, each with its triggers turned off, so the copy never runs
      beside the original until someone turns it on;
    * its collections, by name and empty;
    * the links to credentials the copier owns. A link to someone else's
      credential is left out, and a job that used it has none, since only a
      credential's owner may share it into a project.

  It leaves out the channels, the members other than the copier, and the
  workflow version history, which belongs to the original.
  """

  @doc """
  The copy's document. `doc` is the original's, with string keys, as
  `LightningWeb.API.ProvisioningJSON.as_json/1` gives it. `attrs` sets the
  copy's `"name"` and `"description"`; `owner_email` is the copier's.
  """
  @spec document(map(), map(), String.t()) :: map()
  def document(doc, attrs, owner_email) do
    {kept, dropped} =
      Enum.split_with(
        doc["project_credentials"] || [],
        &(String.downcase(&1["owner"] || "") == String.downcase(owner_email))
      )

    dropped_ids = MapSet.new(dropped, & &1["id"])

    doc =
      doc
      |> Map.take(
        ~w(description retention_policy history_retention_period dataclip_retention_period concurrency)
      )
      |> Map.merge(%{
        "id" => doc["id"],
        "name" => attrs["name"],
        "description" => Map.get(attrs, "description", doc["description"]),
        "project_credentials" => kept,
        "collections" => doc["collections"] || [],
        "workflows" =>
          Enum.map(doc["workflows"] || [], &workflow(&1, dropped_ids))
      })

    ids = doc |> collect_ids() |> Map.new(&{&1, Ecto.UUID.generate()})
    remap(doc, ids)
  end

  defp workflow(workflow, dropped_credentials) do
    workflow
    |> Map.take(~w(id name concurrency jobs triggers edges))
    |> Map.update("jobs", [], fn jobs ->
      Enum.map(jobs, fn job ->
        if MapSet.member?(dropped_credentials, job["project_credential_id"]),
          do: Map.put(job, "project_credential_id", nil),
          else: job
      end)
    end)
    |> Map.update("triggers", [], fn triggers ->
      Enum.map(
        triggers,
        &(&1 |> Map.put("enabled", false) |> Map.delete("custom_path"))
      )
    end)
  end

  defp collect_ids(%{} = map) do
    own = if is_binary(map["id"]), do: [map["id"]], else: []

    own ++
      Enum.flat_map(map, fn
        {_key, value} when is_list(value) -> Enum.flat_map(value, &collect_ids/1)
        {_key, %{} = value} -> collect_ids(value)
        _other -> []
      end)
  end

  defp collect_ids(_value), do: []

  defp remap(%{} = map, ids),
    do: Map.new(map, fn {k, v} -> {k, remap(v, ids)} end)

  defp remap(list, ids) when is_list(list), do: Enum.map(list, &remap(&1, ids))
  defp remap(value, ids) when is_binary(value), do: Map.get(ids, value, value)
  defp remap(value, _ids), do: value
end
