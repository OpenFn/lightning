defmodule LightningWeb.API.Types.Integer do
  @moduledoc """
  A JSON integer, and nothing else. Ecto's `:integer` also takes `"5"`, so a
  request schema that used it would accept a string the OpenAPI spec says is
  refused.
  """
  use Ecto.Type

  @impl Ecto.Type
  def type, do: :integer

  @impl Ecto.Type
  def cast(value) when is_integer(value), do: {:ok, value}
  def cast(_value), do: :error

  @impl Ecto.Type
  def load(value), do: {:ok, value}

  @impl Ecto.Type
  def dump(value), do: {:ok, value}
end
