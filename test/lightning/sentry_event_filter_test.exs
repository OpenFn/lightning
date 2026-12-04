defmodule Lightning.SentryEventFilterTest do
  use ExUnit.Case, async: true

  alias Lightning.SentryEventFilter

  test "ignores an invalid CSRF token raised from a plug" do
    assert SentryEventFilter.exclude_exception?(
             %Plug.CSRFProtection.InvalidCSRFTokenError{},
             :plug
           )
  end

  test "still reports other exceptions raised from a plug" do
    refute SentryEventFilter.exclude_exception?(%RuntimeError{}, :plug)
  end
end
