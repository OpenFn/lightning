defmodule Lightning.Extensions.Edition do
  @moduledoc """
  Extension that says which build of Lightning this is and which of the hosted
  build's features it has, for `GET /api/capabilities`. Lightning answers
  `Lightning.Extensions.OpenSourceEdition`; the hosted build plugs in its own.
  """

  @typedoc "`:saas` for the hosted build."
  @type edition :: :open_source | :saas

  @typedoc """
  The hosted build's features this Lightning has. A key left out is off, so a
  feature added here later needs no change to an existing implementation.
  """
  @type features :: %{optional(:billing | :billing_accounts) => boolean()}

  @callback edition() :: edition()
  @callback features() :: features()
end
