defmodule Lightning.Collections.Audit do
  @moduledoc """
  Audit events for collections: who created, renamed or deleted one.
  """
  use Lightning.Auditing.Audit,
    repo: Lightning.Repo,
    item: "collection",
    events: ["created", "updated", "deleted"]
end
