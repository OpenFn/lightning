defmodule Lightning.Collections.Audit do
  @moduledoc """
  Audit events for collections: who created one, renamed it or deleted it.
  """
  use Lightning.Auditing.Audit,
    repo: Lightning.Repo,
    item: "collection",
    events: ["created", "updated", "deleted"]
end
