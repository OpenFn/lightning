defmodule Lightning.Auditing do
  @moduledoc """
  Context for working with Audit records.
  """

  import Ecto.Query

  alias Lightning.Accounts.User
  alias Lightning.Auditing.Audit
  alias Lightning.Repo
  alias Lightning.VersionControl.ProjectRepoConnection
  alias Lightning.Workflows.Trigger

  def list_all(params \\ %{}) do
    from(a in Audit,
      left_join: p in ProjectRepoConnection,
      on: p.id == a.actor_id and a.actor_type == :project_repo_connection,
      left_join: t in Trigger,
      on: t.id == a.actor_id and a.actor_type == :trigger,
      left_join: u in User,
      on: u.id == a.actor_id and a.actor_type == :user,
      select: %{audit: a, user: u, trigger: t, project_repo_connection: p},
      order_by: [desc: a.inserted_at]
    )
    |> Repo.paginate(params)
    |> then(fn %{entries: entries} = result ->
      Map.put(result, :entries, Enum.map(entries, &assign_actor_display/1))
    end)
  end

  @filters %{
    item_type: :string,
    item_id: Ecto.UUID,
    actor_id: Ecto.UUID,
    event: :string,
    inserted_after: :utc_datetime_usec,
    inserted_before: :utc_datetime_usec
  }

  @doc """
  A page of audit events, newest first, narrowed by any of `item_type`,
  `item_id`, `actor_id`, `event`, `inserted_after` and `inserted_before`.
  Each event carries `actor_display`, as `list_all/1` gives it.

  Returns `{:error, changeset}` for a filter that can't be read.
  """
  @spec paginate_events(map(), keyword()) ::
          {:ok, Scrivener.Page.t()} | {:error, Ecto.Changeset.t()}
  def paginate_events(params, page) do
    with {:ok, filters} <-
           {%{}, @filters}
           |> Ecto.Changeset.cast(params, Map.keys(@filters))
           |> Ecto.Changeset.apply_action(:validate) do
      filters
      |> Enum.reduce(base_query(), &filter/2)
      |> Repo.paginate(page)
      |> then(fn %{entries: entries} = result ->
        {:ok,
         Map.put(result, :entries, Enum.map(entries, &assign_actor_display/1))}
      end)
    end
  end

  defp base_query do
    from(a in Audit,
      left_join: p in ProjectRepoConnection,
      on: p.id == a.actor_id and a.actor_type == :project_repo_connection,
      left_join: t in Trigger,
      on: t.id == a.actor_id and a.actor_type == :trigger,
      left_join: u in User,
      on: u.id == a.actor_id and a.actor_type == :user,
      select: %{audit: a, user: u, trigger: t, project_repo_connection: p},
      order_by: [desc: a.inserted_at, desc: a.id]
    )
  end

  defp filter({:inserted_after, at}, query),
    do: where(query, [a], a.inserted_at > ^at)

  defp filter({:inserted_before, at}, query),
    do: where(query, [a], a.inserted_at < ^at)

  defp filter({field, value}, query),
    do: where(query, [a], field(a, ^field) == ^value)

  defp assign_actor_display(%{audit: %{actor_type: :service_account} = audit}) do
    %{
      audit
      | actor_display: %{
          identifier: audit.metadata["service_account_id"],
          label: "Service account"
        }
    }
  end

  defp assign_actor_display(%{audit: %{actor_type: actor_type} = audit} = entry) do
    %{audit | actor_display: actor_display_for(entry[actor_type], actor_type)}
  end

  defp actor_display_for(actor, actor_type) do
    case {actor, actor_type} do
      {nil, :project_repo_connection} ->
        %{
          identifier: nil,
          label: "(Project Repo Connection Deleted)"
        }

      {%ProjectRepoConnection{}, :project_repo_connection} ->
        %{
          identifier: nil,
          label: "GitHub"
        }

      {nil, :trigger} ->
        %{
          identifier: nil,
          label: "(Trigger Deleted)"
        }

      {%Trigger{type: type}, :trigger} ->
        %{
          identifier: nil,
          label: Atom.to_string(type) |> String.capitalize()
        }

      {nil, :user} ->
        %{
          identifier: nil,
          label: "(User deleted)"
        }

      {%User{} = actor, :user} ->
        %{
          identifier: actor.email,
          label: "#{actor.first_name} #{actor.last_name}"
        }
    end
  end
end
