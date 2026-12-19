defmodule Lightning.Extensions.OpenSourceEdition do
  @moduledoc """
  The open-source build: no billing.
  """
  @behaviour Lightning.Extensions.Edition

  @impl true
  def edition, do: :open_source

  @impl true
  def features, do: %{billing: false, billing_accounts: false}
end
