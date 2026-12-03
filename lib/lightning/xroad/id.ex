defmodule Lightning.XRoad.Id do
  @moduledoc """
  X-Road identifiers, parsed and checked before any of them goes into a
  request path.

  A subsystem id is `INSTANCE/CLASS/MEMBER/SUBSYSTEM` and a service id adds
  the service code. Each part is letters, digits, `.`, `_` and `-`, and never
  only dots, so a part can't climb out of the path it's put in.
  """

  @enforce_keys [:instance, :member_class, :member_code, :subsystem_code]
  defstruct [
    :instance,
    :member_class,
    :member_code,
    :subsystem_code,
    :service_code
  ]

  @type t :: %__MODULE__{
          instance: String.t(),
          member_class: String.t(),
          member_code: String.t(),
          subsystem_code: String.t(),
          service_code: String.t() | nil
        }

  @part ~r/\A[A-Za-z0-9._\-]{1,255}\z/

  @doc "Parses `INSTANCE/CLASS/MEMBER/SUBSYSTEM`."
  @spec parse_subsystem(term()) :: {:ok, t()} | :error
  def parse_subsystem(value) when is_binary(value) do
    case String.split(value, "/") do
      [_i, _c, _m, _s] = parts -> build(parts)
      _other -> :error
    end
  end

  def parse_subsystem(_value), do: :error

  @doc "Parses `INSTANCE/CLASS/MEMBER/SUBSYSTEM/SERVICE`."
  @spec parse_service(term()) :: {:ok, t()} | :error
  def parse_service(value) when is_binary(value) do
    case String.split(value, "/") do
      [_i, _c, _m, _s, _v] = parts -> build(parts)
      _other -> :error
    end
  end

  def parse_service(_value), do: :error

  @doc """
  An id from X-Road's own JSON (`xroad_instance`, `member_class`,
  `member_code`, `subsystem_code` and, for a service, `service_code`), checked
  the same way.
  """
  @spec from_map(map()) :: {:ok, t()} | :error
  def from_map(%{} = map) do
    base = [
      map["xroad_instance"],
      map["member_class"],
      map["member_code"],
      map["subsystem_code"]
    ]

    case map["service_code"] do
      nil -> build(base)
      service -> build(base ++ [service])
    end
  end

  @doc "Whether `value` may be one part of an id, such as a service code."
  @spec part?(term()) :: boolean()
  def part?(value) when is_binary(value),
    do: Regex.match?(@part, value) and String.trim(value, ".") != ""

  def part?(_value), do: false

  @doc "The subsystem's id as a path: `INSTANCE/CLASS/MEMBER/SUBSYSTEM`."
  @spec subsystem_path(t()) :: String.t()
  def subsystem_path(%__MODULE__{} = id),
    do:
      Enum.join(
        [id.instance, id.member_class, id.member_code, id.subsystem_code],
        "/"
      )

  @doc "The service's id as a path, `subsystem_path/1` and the service code."
  @spec service_path(t()) :: String.t()
  def service_path(%__MODULE__{service_code: code} = id) when is_binary(code),
    do: subsystem_path(id) <> "/" <> code

  defp build(parts) do
    if Enum.all?(parts, &part?/1) do
      [instance, class, member, subsystem | rest] = parts

      {:ok,
       %__MODULE__{
         instance: instance,
         member_class: class,
         member_code: member,
         subsystem_code: subsystem,
         service_code: List.first(rest)
       }}
    else
      :error
    end
  end
end
