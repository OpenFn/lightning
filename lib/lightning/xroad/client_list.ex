defmodule Lightning.XRoad.ClientList do
  @moduledoc """
  Reads a Security Server's `listClients` answer: JSON when it honours
  `Accept: application/json`, or the XML `clientList` an older one sends.
  Each entry is a member or a subsystem, with its name. Entries whose ids
  aren't valid X-Road ids are left out. XML entities are refused, so a
  document can't pull in a local file.
  """

  alias Lightning.XRoad.Id

  @doc "The members and subsystems in a `listClients` body."
  @spec parse(binary()) ::
          {:ok, [Lightning.XRoad.Client.member()]} | {:error, :unreadable}
  def parse(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{"member" => members}} when is_list(members) ->
        {:ok, members |> Enum.map(&from_json/1) |> Enum.filter(& &1)}

      {:ok, _other} ->
        {:error, :unreadable}

      {:error, _not_json} ->
        parse_xml(body)
    end
  end

  def parse(_body), do: {:error, :unreadable}

  defp from_json(%{"id" => %{} = id} = entry) do
    entry(%{
      object_type: id["object_type"],
      instance: id["xroad_instance"],
      member_class: id["member_class"],
      member_code: id["member_code"],
      subsystem_code: id["subsystem_code"],
      name: entry["name"]
    })
  end

  defp from_json(_entry), do: nil

  defp parse_xml(body) do
    {document, _rest} =
      body
      |> String.to_charlist()
      |> :xmerl_scan.string(quiet: true, allow_entities: false)

    members =
      document
      |> elements_named("member")
      |> Enum.map(&from_xml/1)
      |> Enum.filter(& &1)

    {:ok, members}
  catch
    _kind, _reason -> {:error, :unreadable}
  end

  defp from_xml(member) do
    case child(member, "id") do
      nil ->
        nil

      id ->
        entry(%{
          object_type: attribute(id, "objectType"),
          instance: child_text(id, "xRoadInstance"),
          member_class: child_text(id, "memberClass"),
          member_code: child_text(id, "memberCode"),
          subsystem_code: child_text(id, "subsystemCode"),
          name: child_text(member, "name")
        })
    end
  end

  defp entry(%{object_type: type} = entry) do
    base = [entry.instance, entry.member_class, entry.member_code]

    valid? =
      case type do
        "MEMBER" -> Enum.all?(base, &Id.part?/1)
        "SUBSYSTEM" -> Enum.all?(base ++ [entry.subsystem_code], &Id.part?/1)
        _other -> false
      end

    if valid?, do: entry
  end

  # xmerl keeps namespace prefixes in names (`ns2:member`), so elements are
  # matched on their local name.
  defp elements_named(element, name) do
    children = children(element)
    here = Enum.filter(children, &(local_name(&1) == name))
    here ++ Enum.flat_map(children -- here, &elements_named(&1, name))
  end

  defp children({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}),
    do: Enum.filter(content, &(elem(&1, 0) == :xmlElement))

  defp children(_node), do: []

  defp child(element, name),
    do: element |> children() |> Enum.find(&(local_name(&1) == name))

  defp child_text(element, name) do
    case child(element, name) do
      nil -> nil
      found -> found |> text() |> String.trim()
    end
  end

  defp text({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    Enum.map_join(content, fn
      {:xmlText, _, _, _, value, _} -> to_string(value)
      _other -> ""
    end)
  end

  defp attribute({:xmlElement, _, _, _, _, _, _, attributes, _, _, _, _}, name) do
    Enum.find_value(attributes, fn {:xmlAttribute, attr, _, _, _, _, _, _, value,
                                    _} ->
      if local(attr) == name, do: to_string(value)
    end)
  end

  defp local_name({:xmlElement, name, _, _, _, _, _, _, _, _, _, _}),
    do: local(name)

  defp local(name),
    do: name |> Atom.to_string() |> String.split(":") |> List.last()
end
