defmodule LightningWeb.API.Types.UUID do
  @moduledoc """
  A UUID written out in lower case, the form Lightning stores and answers
  with. `Ecto.UUID` also takes upper case, which it lowers, and any 16-byte
  string as a raw UUID. A client that chose an id matches it by string in
  every answer, so an id Lightning would rewrite is refused instead: upper
  case with a `format` entry saying so, anything else as not a UUID.
  """
  use Ecto.Type

  @lower ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  @any_case ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  @doc """
  The `pattern` the OpenAPI spec gives every UUID a request sends. Written
  apart from the regex above, since a spec pattern's `$` is the end of the
  string, where an Elixir regex's `$` also matches before a final newline.
  """
  @spec pattern() :: String.t()
  def pattern,
    do: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

  @impl Ecto.Type
  def type, do: :string

  @impl Ecto.Type
  def cast(value) when is_binary(value) do
    cond do
      value =~ @lower ->
        {:ok, value}

      value =~ @any_case ->
        {:error, message: "must be written in lower case", code: :format}

      true ->
        {:error, message: "is not a valid UUID", code: :format}
    end
  end

  def cast(_value), do: :error

  @impl Ecto.Type
  def load(value), do: {:ok, value}

  @impl Ecto.Type
  def dump(value), do: {:ok, value}
end
