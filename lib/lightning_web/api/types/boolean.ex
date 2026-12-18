defmodule LightningWeb.API.Types.Boolean do
  @moduledoc """
  A JSON boolean, and nothing else. Ecto's `:boolean` also takes `"true"`,
  `"false"`, `"1"` and `"0"`, so a request schema that used it would accept a
  string the OpenAPI spec says is refused.
  """
  use Ecto.Type

  @impl Ecto.Type
  def type, do: :boolean

  @impl Ecto.Type
  def cast(value) when is_boolean(value), do: {:ok, value}
  def cast(_value), do: :error

  @impl Ecto.Type
  def load(value), do: {:ok, value}

  @impl Ecto.Type
  def dump(value), do: {:ok, value}
end
