defmodule LightningWeb.API.People do
  @moduledoc """
  Refuses the service account on routes the spec opens to personal access
  tokens only, such as reading a dataclip or retrying work orders. The service
  account holds every project role (`Lightning.Scope.operator?/1`), so a
  project policy alone would let it through.
  """
  alias Lightning.Scope

  @doc "`:ok` for a person, `{:error, :forbidden}` for the service account."
  @spec only(Scope.t()) :: :ok | {:error, :forbidden}
  def only(%Scope{} = scope) do
    if Scope.operator?(scope), do: {:error, :forbidden}, else: :ok
  end
end
