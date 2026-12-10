defmodule Lightning.Projects.Sandboxes do
  @moduledoc """
  Manage **sandbox projects** - isolated copies of existing projects for safe experimentation.

  Sandboxes allow developers to test changes, experiment with workflows, and collaborate
  without affecting production projects. They share credentials with their parent but
  maintain separate workflow execution environments.

  ## What gets copied to a sandbox

  * **Project settings**: retention policies, concurrency limits, MFA requirements
  * **Workflow structure**: jobs, triggers (disabled), edges, and node positions
  * **Credentials**: references to parent credentials (no secrets duplicated)
  * **Keychain metadata**: cloned for jobs that use them
  * **Version history**: latest workflow version per workflow
  * **Optional dataclips**: named clips of specific types can be selectively copied

  ## Operations

  * `provision/3` - Create a new sandbox from a parent project
  * `merge/4` - Merge a sandbox into its target (workflows + collections)
  * `update_sandbox/3` - Update sandbox name, color, or environment
  * `schedule_sandbox_deletion/2` - Soft-delete a sandbox and its descendants;
    they remain in the database for a grace period before being purged
  * `cancel_scheduled_sandbox_deletion/2` - Restore a scheduled sandbox subtree
    while it is still within its grace period (admin recovery path)
  * `delete_sandbox/2` - Hard-delete a sandbox and all its descendants
    immediately (used by the Oban purge worker after the grace period elapses)

  ## Authorization

  * **Provisioning**: Requires `:editor`, `:admin`, or `:owner` role on the parent project
  * **Merge**: Requires `:editor`, `:admin`, or `:owner` role on the target project
  * **Updates/Deletion**: Requires `:owner` or `:admin` role on the sandbox itself,
                          or `:owner` or `:admin` on the root project

  ## Transaction safety

  All operations are performed within database transactions to ensure consistency.
  Failed operations leave no partial state behind.
  """
  import Ecto.Query

  alias Lightning.Accounts.User
  alias Lightning.Collaboration.WorkflowReconciler
  alias Lightning.Collections
  alias Lightning.Collections.Collection
  alias Lightning.Credentials.KeychainCredential
  alias Lightning.Credentials.Scoping
  alias Lightning.Invocation.Dataclip
  alias Lightning.Policies.Permissions
  alias Lightning.Projects.Events
  alias Lightning.Projects.MergeProjects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectCredential
  alias Lightning.Projects.ProjectLimiter
  alias Lightning.Projects.Provisioner
  alias Lightning.Projects.SandboxPromExPlugin
  alias Lightning.Repo
  alias Lightning.Workflows
  alias Lightning.Workflows.Edge
  alias Lightning.Workflows.Job
  alias Lightning.Workflows.Trigger
  alias Lightning.Workflows.Workflow
  alias Lightning.Workflows.WorkflowVersion
  alias Lightning.WorkflowVersions

  require Logger

  @typedoc """
  Attributes for creating a new sandbox via `provision/3`.

  ## Required
  * `:name` - Sandbox name (must be unique within the parent project)

  ## Optional
  * `:color` - UI color hex string (e.g. `"#336699"`)
  * `:env` - Environment identifier (e.g. `"staging"`, `"dev"`)
  * `:dataclip_ids` - UUIDs of dataclips to copy (only copies named dataclips
    of types `:global`, `:saved_input`, or `:http_request`)
  * `:starting_dataclip` - a `%{body: json_string, name: string | nil}` map. The
    body is created in the sandbox as a `:saved_input` dataclip rather than
    copied from the parent, so what the caller reviewed is what lands.

  The sandbox's `project_users` are derived from the parent project: every
  parent user is copied across with their role preserved, except the parent
  owner who is demoted to `:admin`. The `actor` is then set as the sandbox
  owner (replacing any other role they may have had on the parent). To add
  a user to the sandbox who is not on the parent, call
  `Lightning.Projects.add_project_users/4` after provision returns — that
  path goes through the seat-limit check.
  """
  @type provision_attrs :: %{
          required(:name) => String.t(),
          optional(:color) => String.t() | nil,
          optional(:env) => String.t() | nil,
          optional(:dataclip_ids) => [Ecto.UUID.t()],
          optional(:starting_dataclip) => %{
            required(:body) => String.t(),
            optional(:name) => String.t() | nil
          }
        }

  @cloned_project_fields ~w(
    allow_support_access concurrency description requires_mfa
    retention_policy history_retention_period dataclip_retention_period
  )a

  @allowed_dataclip_types [:global, :saved_input, :http_request]

  @doc """
  Creates a new sandbox project by cloning from a parent project.

  The creator becomes the sandbox owner, and all workflow triggers are disabled.
  Credentials are shared (not duplicated) between parent and sandbox.

  ## Parameters
  * `parent` - Project to clone from
  * `actor` - User creating the sandbox (needs `:editor`, `:admin`, or `:owner` role on parent)
  * `attrs` - Creation attributes (see `t:provision_attrs/0`)

  ## Returns
  * `{:ok, sandbox_project}` - Successfully created sandbox
  * `{:error, :unauthorized}` - Actor lacks permission on parent
  * `{:error, :nesting_too_deep}` - Parent is already at `Lightning.Config.max_sandbox_nesting_depth/0`
  * `{:error, changeset}` - Validation or database error

  ## Example
      {:ok, sandbox} = Sandboxes.provision(parent_project, user, %{
        name: "test-environment",
        color: "#336699"
      })

  ## Concurrency note

  The nesting-depth check runs inside the same `Repo.transaction` as the
  sandbox insert, but PostgreSQL's default READ COMMITTED isolation does
  not lock the parent's ancestry. A concurrent committed reparent of
  `parent` or any of its ancestors between the depth read and the insert
  could place the new sandbox one level above the cap. Lightning has no
  reparenting code path today, so this is theoretical; if a re-homing
  feature ships, this check should be tightened with `SELECT FOR UPDATE`
  on the ancestor chain.
  """
  @spec provision(Project.t(), User.t(), provision_attrs) ::
          {:ok, Project.t()}
          | {:error,
             :unauthorized
             | :nesting_too_deep
             | Ecto.Changeset.t()
             | term()}
  def provision(%Project{} = parent, %User{} = actor, attrs) do
    with true <- Permissions.can?(:sandboxes, :provision_sandbox, actor, parent),
         {:ok, attrs} <- cast_starting_dataclip(attrs) do
      create_sandbox_from_parent(parent, actor, attrs)
    else
      false -> {:error, :unauthorized}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Whether every id names a dataclip this parent can copy into a sandbox.

  `provision/3` drops ineligible ids silently, which suits a bulk selection but
  not a caller offering one deliberate choice: that caller wants to say why
  nothing arrived.
  """
  @spec copyable_dataclips?(Project.t(), [Ecto.UUID.t()]) :: boolean()
  def copyable_dataclips?(%Project{} = parent, ids) when is_list(ids) do
    Enum.all?(ids, &valid_uuid?/1) and
      eligible_dataclip_count(parent.id, ids) == length(Enum.uniq(ids))
  end

  defp valid_uuid?(value) when is_binary(value) do
    match?({:ok, _}, Ecto.UUID.cast(value))
  end

  defp valid_uuid?(_value), do: false

  defp eligible_dataclip_count(parent_id, ids) do
    from(dataclip in Dataclip,
      where:
        dataclip.project_id == ^parent_id and dataclip.id in ^ids and
          dataclip.type in ^@allowed_dataclip_types and
          not is_nil(dataclip.name) and is_nil(dataclip.wiped_at)
    )
    |> Repo.aggregate(:count)
  end

  defp cast_starting_dataclip(attrs) do
    case Map.get(attrs, :starting_dataclip) do
      nil ->
        {:ok, attrs}

      %{} = starting ->
        with {:ok, body} <-
               decode_dataclip_body(get_either(starting, :body)),
             {:ok, name} <- cast_dataclip_name(get_either(starting, :name)) do
          {:ok, Map.put(attrs, :starting_dataclip, %{body: body, name: name})}
        end

      _other ->
        {:error, :invalid_starting_dataclip}
    end
  end

  defp get_either(map, key) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  @starting_dataclip_fallback_name "Reviewed input"

  defp cast_dataclip_name(nil), do: {:ok, @starting_dataclip_fallback_name}

  defp cast_dataclip_name(name) when is_binary(name) do
    case String.trim(name) do
      "" ->
        {:ok, @starting_dataclip_fallback_name}

      trimmed when byte_size(trimmed) > 255 ->
        {:error, :invalid_starting_dataclip}

      trimmed ->
        if contains_null_byte?(trimmed),
          do: {:error, :invalid_starting_dataclip},
          else: {:ok, trimmed}
    end
  end

  defp cast_dataclip_name(_name), do: {:error, :invalid_starting_dataclip}

  defp decode_dataclip_body(body) when is_binary(body) do
    if byte_size(body) > Lightning.Config.max_dataclip_size_bytes() do
      {:error, :starting_dataclip_too_large}
    else
      case Jason.decode(body) do
        {:ok, %{} = decoded} ->
          if contains_null_byte?(decoded),
            do: {:error, :starting_dataclip_invalid_json},
            else: {:ok, decoded}

        {:ok, _not_an_object} ->
          {:error, :starting_dataclip_not_an_object}

        {:error, _} ->
          {:error, :starting_dataclip_invalid_json}
      end
    end
  end

  defp decode_dataclip_body(_body), do: {:error, :invalid_starting_dataclip}

  defp contains_null_byte?(value) when is_binary(value),
    do: String.contains?(value, <<0>>)

  defp contains_null_byte?(value) when is_map(value) do
    Enum.any?(value, fn {key, nested} ->
      contains_null_byte?(key) or contains_null_byte?(nested)
    end)
  end

  defp contains_null_byte?(value) when is_list(value),
    do: Enum.any?(value, &contains_null_byte?/1)

  defp contains_null_byte?(_value), do: false

  defp nesting_depth_exceeded?(%Project{id: parent_id}) do
    Lightning.Projects.depth_of(parent_id) >=
      Lightning.Config.max_sandbox_nesting_depth()
  end

  @doc """
  Promotes everything `sandbox` changes against its parent into the parent as
  a new version: its new and changed workflows, and the deletion of the
  parent's workflows it removed. Unlike `merge_and_retire/4` the sandbox stays
  live, and the parent records a `:promote` release. Callers must authorise
  `:promote_sandbox` on the sandbox and `:merge_sandbox` on the parent first.

  Returns `{:ok, parent, changes}`, where `changes` are the preview's rows that
  weren't `unchanged`, `{:error, :unchanged}` when there is nothing to promote,
  or `merge/4`'s error.
  """
  @spec promote(Project.t(), User.t()) ::
          {:ok, Project.t(), [map()]} | {:error, :unchanged | merge_error()}
  def promote(%Project{parent_id: parent_id} = sandbox, %User{} = actor)
      when not is_nil(parent_id) do
    parent = Lightning.Projects.get_project!(parent_id)

    changes =
      sandbox
      |> merge_preview(parent)
      |> Map.fetch!(:workflows)
      |> Enum.reject(&(&1.change == "unchanged"))

    {deleted, promoted} = Enum.split_with(changes, &(&1.change == "deleted"))

    if changes == [] do
      {:error, :unchanged}
    else
      sync_to_repo(parent, "pre-promotion commit")

      with {:ok, parent} <-
             merge(sandbox, parent, actor, %{
               selected_workflow_ids:
                 Enum.map(promoted, & &1.source_workflow_id),
               deleted_target_workflow_ids:
                 Enum.map(deleted, & &1.target_workflow_id),
               record_release: :promote
             }) do
        sync_to_repo(parent, "Promoted sandbox #{sandbox.name}")
        {:ok, parent, changes}
      end
    end
  end

  @doc """
  Merges `source` into `target` as the sandbox merge does end to end: a
  GitHub-connected target is synced to its repo before and after, and once the
  merge has landed the sandbox is scheduled for deletion.

  Callers must authorise the merge first, as for `merge/4`. Returns
  `{:ok, target, scheduled?}`, where `scheduled?` says whether scheduling the
  sandbox's deletion worked, or `merge/4`'s error.
  """
  @spec merge_and_retire(Project.t(), Project.t(), User.t(), map()) ::
          {:ok, Project.t(), boolean()} | {:error, merge_error()}
  def merge_and_retire(
        %Project{} = source,
        %Project{} = target,
        %User{} = actor,
        opts
      ) do
    sync_to_repo(target, "pre-merge commit")

    with {:ok, updated_target} <- merge(source, target, actor, opts) do
      sync_to_repo(target, "Merged sandbox #{source.name}")
      SandboxPromExPlugin.fire_sandbox_merged_event()

      scheduled? =
        match?({:ok, _}, schedule_sandbox_deletion(source, actor))

      {:ok, updated_target, scheduled?}
    end
  end

  defp sync_to_repo(%Project{id: project_id}, commit_message) do
    with %{} = connection <-
           Lightning.VersionControl.get_repo_connection_for_project(project_id) do
      Lightning.VersionControl.initiate_sync(connection, commit_message)
    end
  end

  @doc """
  Merges a sandbox into its target project, in one transaction.

  Imports the sandbox's workflows into the target through the provisioner and
  synchronises collection names; collection data is never copied. Each merged
  workflow also gains the target's resulting head in its version history, so a
  later merge can tell the target has moved on.

  Callers must authorise the merge first (`:merge_sandbox`).

  ## Options
  * `:selected_workflow_ids`, `:deleted_target_workflow_ids` - scope the merge
  * `:selected_credential_ids` - sandbox-only credentials to attach to the
    target first, so the remap matches them instead of dropping them. Keychains
    follow the same rule, and are skipped rather than failing the merge when the
    actor cannot create one in the target.
  * `:skip_collections` - names to leave out. A merge never deletes collections.
  * `:record_release`

  Returns `{:ok, updated_target}` or `{:error, merge_error}`, typed so callers
  can render copy without reading changesets.
  """
  @type merge_error ::
          :merge_failed | Lightning.Extensions.UsageLimiting.message()

  @spec merge(Project.t(), Project.t(), User.t(), map()) ::
          {:ok, Project.t()} | {:error, merge_error()}
  def merge(
        %Project{} = source,
        %Project{} = target,
        %User{} = actor,
        opts \\ %{}
      ) do
    selected_credential_ids = Map.get(opts, :selected_credential_ids, [])

    # A malformed skip list raises rather than silently changing what gets
    # created. A merge never deletes target collections, whatever options a
    # caller passes.
    skip_collection_names =
      validate_skip_collections!(Map.get(opts, :skip_collections, []))

    Repo.transact(fn ->
      # Preload once so both attach_sandbox_keychains and merge_project derive
      # the carried-workflow set from the same in-memory assoc (their
      # carried_source_workflows/2 calls use a non-forced preload and skip the query).
      source = Repo.preload(source, workflows: [:jobs, :triggers, :edges])

      with :ok <-
             attach_selected_credentials(source, target, selected_credential_ids),
           :ok <- attach_sandbox_keychains(source, target, actor, opts),
           # Re-preload so the credential and keychain remaps see the
           # just-attached associations; merge_project skips the preload if
           # they're already loaded.
           target =
             Repo.preload(
               target,
               [project_credentials: [], keychain_credentials: []],
               force: true
             ),
           merge_doc = MergeProjects.merge_project(source, target, opts),
           selected_target_ids = selected_target_ids(source, opts, merge_doc),
           {:ok, updated_target} <-
             Provisioner.import_document(
               target,
               actor,
               merge_doc,
               [allow_stale: true, reconcile_collaboration: false] ++
                 release_import_opts(source, opts, selected_target_ids)
             ),
           :ok <- reject_out_of_project_credentials(target),
           {:ok, _} <-
             sync_collections(source, target, skip_names: skip_collection_names),
           :ok <-
             record_merge_sync_points(source, merge_doc, selected_target_ids) do
        {:ok, {updated_target, merge_doc, selected_target_ids}}
      end
    end)
    |> case do
      {:ok, {updated_target, merge_doc, selected_target_ids}} ->
        merge_doc
        |> Provisioner.reconcilable_workflow_ids()
        |> reconcilable_after_merge(selected_target_ids)
        |> WorkflowReconciler.request_reconciliation()

        {:ok, updated_target}

      {:error, reason} ->
        {:error, classify_merge_error(reason)}
    end
  end

  defp reconcilable_after_merge(workflow_ids, nil), do: workflow_ids

  defp reconcilable_after_merge(workflow_ids, selected_target_ids) do
    selected = MapSet.new(selected_target_ids)
    Enum.filter(workflow_ids, &MapSet.member?(selected, &1))
  end

  defp release_import_opts(source, opts, selected_target_ids) do
    with :promote <- Map.get(opts, :record_release),
         [_ | _] <- Map.get(opts, :selected_workflow_ids) do
      [
        release: %{
          kind: :promote,
          source_project_id: source.id,
          workflow_ids: selected_target_ids
        }
      ]
    else
      _ -> []
    end
  end

  defp selected_target_ids(source, opts, merge_doc) do
    case Map.get(opts, :selected_workflow_ids) do
      nil -> nil
      selected_ids -> promoted_target_ids(source, selected_ids, merge_doc)
    end
  end

  defp record_merge_sync_points(source, merge_doc, selected_target_ids) do
    merged = merged_workflow_pairs(source, merge_doc, selected_target_ids)
    source_hashes = existing_hashes(Map.values(merged))

    merged
    |> Map.keys()
    |> latest_versions_by_workflow()
    |> Enum.reduce_while(:ok, fn %{workflow_id: target_id, hash: hash}, :ok ->
      source_id = Map.fetch!(merged, target_id)

      if hash in Map.get(source_hashes, source_id, []) do
        {:cont, :ok}
      else
        %WorkflowVersion{}
        |> WorkflowVersion.changeset(%{
          workflow_id: source_id,
          hash: hash,
          source: "cli"
        })
        |> Repo.insert()
        |> case do
          {:ok, _} -> {:cont, :ok}
          {:error, changeset} -> {:halt, {:error, changeset}}
        end
      end
    end)
  end

  defp merged_workflow_pairs(source, merge_doc, selected_target_ids) do
    entries =
      merge_doc
      |> Map.get("workflows", [])
      |> Enum.reject(&(&1["delete"] == true))

    entries =
      if selected_target_ids do
        Enum.filter(entries, &MapSet.member?(selected_target_ids, &1["id"]))
      else
        entries
      end

    source_ids_by_name = Map.new(source.workflows, &{&1.name, &1.id})

    entries
    |> Enum.flat_map(fn entry ->
      case Map.fetch(source_ids_by_name, entry["name"]) do
        {:ok, source_id} -> [{entry["id"], source_id}]
        :error -> []
      end
    end)
    |> Map.new()
  end

  defp latest_versions_by_workflow([]), do: []

  defp latest_versions_by_workflow(workflow_ids) do
    from(version in WorkflowVersion,
      where: version.workflow_id in ^workflow_ids,
      distinct: version.workflow_id,
      order_by: [
        asc: version.workflow_id,
        desc: version.inserted_at,
        desc: version.id
      ],
      select: %{workflow_id: version.workflow_id, hash: version.hash}
    )
    |> Repo.all()
  end

  defp existing_hashes([]), do: %{}

  defp existing_hashes(workflow_ids) do
    from(version in WorkflowVersion,
      where: version.workflow_id in ^workflow_ids,
      select: {version.workflow_id, version.hash}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp promoted_target_ids(source, selected_source_ids, merge_doc) do
    selected_names =
      from(w in Workflow,
        where:
          w.id in ^selected_source_ids and w.project_id == ^source.id and
            is_nil(w.deleted_at),
        select: w.name
      )
      |> Repo.all()
      |> MapSet.new()

    merge_doc
    |> Map.get("workflows", [])
    |> Enum.filter(fn wf ->
      wf["delete"] != true and MapSet.member?(selected_names, wf["name"])
    end)
    |> Enum.map(& &1["id"])
    |> MapSet.new()
  end

  # Defence-in-depth backstop: after the document lands, re-read the target's
  # persisted jobs and roll the whole merge back if any references a credential
  # or keychain owned by a different project. On the live path
  # Provisioner.import_document runs its own project-wide scoping guard (a strict
  # superset of this scan, covering jobs and channels) and rolls back first, so
  # this firing at all means an upstream guard regressed — most concretely the
  # fail-open Map.get identity fallthrough in MergeProjects.merge_project/3's
  # keychain remap, or a future change that stops the merge routing through the
  # provisioner chokepoint. Scanning every target job is a safe superset:
  # untouched, already-valid jobs scope clean.
  defp reject_out_of_project_credentials(%Project{id: target_id}) do
    case Scoping.out_of_project_references(
           target_id,
           Scoping.job_refs_for_project(target_id)
         ) do
      [] -> :ok
      violations -> {:error, {:out_of_project_credentials, violations}}
    end
  end

  # Attaches the chosen sandbox-only credentials to the target so the merge
  # remap can match them. The credential diff is recomputed from the database
  # rather than trusting the caller's list verbatim: only sandbox
  # project_credentials whose underlying credential the target still lacks are
  # attached, and ON CONFLICT DO NOTHING guards against a concurrent attach.
  defp attach_selected_credentials(_source, _target, []), do: :ok

  defp attach_selected_credentials(source, target, selected_credential_ids) do
    selected_set = MapSet.new(selected_credential_ids)

    target_credential_ids =
      from(pc in ProjectCredential,
        where: pc.project_id == ^target.id,
        select: pc.credential_id
      )
      |> Repo.all()
      |> MapSet.new()

    rows =
      from(pc in ProjectCredential,
        where: pc.project_id == ^source.id,
        select: %{id: pc.id, credential_id: pc.credential_id}
      )
      |> Repo.all()
      |> Enum.filter(fn pc ->
        MapSet.member?(selected_set, pc.id) and
          not MapSet.member?(target_credential_ids, pc.credential_id)
      end)
      |> build_target_credential_rows(target.id)

    Repo.insert_all(ProjectCredential, rows,
      on_conflict: :nothing,
      conflict_target: [:project_id, :credential_id]
    )

    :ok
  end

  defp build_target_credential_rows(source_credentials, target_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Enum.map(source_credentials, fn pc ->
      %{
        id: Ecto.UUID.generate(),
        project_id: target_id,
        credential_id: pc.credential_id,
        inserted_at: now,
        updated_at: now
      }
    end)
  end

  # Attaches any sandbox-only keychain used by a to-be-merged source job to the
  # target so the keychain remap in merge_project/3 can name-match it. Derives
  # the keychains from the same carried-workflow set the merge document is built
  # from (MergeProjects.carried_source_workflows/2), so it shares the merge's
  # live-only and `:selected_workflow_ids` scope: soft-deleted or unselected
  # source workflows' keychains are never attached, matching what the document
  # actually carries. A keychain whose name already exists in the target is left
  # alone (the remap resolves it to the target's own keychain). For a genuinely
  # sandbox-only keychain we also attach its default credential first, so the
  # KeychainCredential changeset's validate_default_credential_belongs_to_project
  # passes against the target. Returns `{:error, changeset}` on the first genuine
  # insert failure so the merge transaction rolls back.
  defp attach_sandbox_keychains(source, target, actor, opts) do
    target_keychain_names =
      from(k in KeychainCredential,
        where: k.project_id == ^target.id,
        select: k.name
      )
      |> Repo.all()
      |> MapSet.new()

    to_attach =
      source
      |> MergeProjects.carried_source_workflows(opts)
      |> Enum.flat_map(& &1.jobs)
      |> Enum.map(& &1.keychain_credential_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> load_source_keychains(source.id)
      |> Enum.reject(&MapSet.member?(target_keychain_names, &1.name))

    # Attaching one of these creates a keychain in the target, which is an
    # owner/admin action, while merging is not: `:merge_sandbox` allows editors.
    # Without asking, an editor could make a keychain in a sandbox they own,
    # where they are allowed to, and carry it into a project where they are not.
    #
    # Not attaching it is enough. `build_keychain_remap/2` maps a source
    # keychain with no counterpart in the target to nil, so the job arrives
    # without one rather than pointing at the sandbox's. That matches the
    # collection
    # deletions gated a few lines up, which an editor also merges without
    # performing, rather than failing the whole merge over one part of it.
    if may_create_keychain?(actor, target) do
      Enum.reduce_while(to_attach, :ok, fn keychain, :ok ->
        case attach_keychain_to_target(keychain, target) do
          {:ok, _} -> {:cont, :ok}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      :ok
    end
  end

  defp may_create_keychain?(%User{} = actor, %Project{} = target) do
    Permissions.can?(
      :credentials,
      :create_keychain_credential,
      actor,
      %KeychainCredential{project_id: target.id}
    )
  end

  # Only ever loads source-owned keychains: a job could, via changeset bypass,
  # point at a foreign keychain, but we attach only ones the sandbox owns. The
  # provisioner guard and backstop reject anything else.
  defp load_source_keychains([], _source_id), do: []

  defp load_source_keychains(ids, source_id) do
    from(k in KeychainCredential,
      where: k.id in ^ids and k.project_id == ^source_id
    )
    |> Repo.all()
  end

  defp attach_keychain_to_target(keychain, target) do
    attach_keychain_default_credential(keychain, target)

    # `project_id` on the base struct is what
    # validate_default_credential_belongs_to_project reads first, so it is set
    # here rather than put_assoc'd afterwards, where the guard would not see it.
    %KeychainCredential{
      project: target,
      project_id: target.id,
      created_by_id: keychain.created_by_id
    }
    |> KeychainCredential.changeset(%{
      name: keychain.name,
      path: keychain.path,
      default_credential_id: keychain.default_credential_id
    })
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:name, :project_id])
  end

  defp attach_keychain_default_credential(
         %{default_credential_id: nil},
         _target
       ),
       do: :ok

  defp attach_keychain_default_credential(
         %{default_credential_id: credential_id},
         target
       ) do
    rows =
      build_target_credential_rows([%{credential_id: credential_id}], target.id)

    Repo.insert_all(ProjectCredential, rows,
      on_conflict: :nothing,
      conflict_target: [:project_id, :credential_id]
    )

    :ok
  end

  # A failed merge is sensitive (it can block or lose a user's work), so every
  # failure is logged at :error to surface in Sentry. A usage-limit message is
  # an expected, user-actionable block, so it passes through unlogged.
  defp classify_merge_error(%Ecto.Changeset{} = changeset) do
    Logger.error(
      "Sandbox merge failed. #{inspect(merge_error_details(changeset))}"
    )

    :merge_failed
  end

  defp classify_merge_error(%{text: _} = usage_limit_message),
    do: usage_limit_message

  defp classify_merge_error({:out_of_project_credentials, violations}) do
    details =
      Enum.map_join(violations, "; ", fn %{key: job_id, field: field} ->
        "job #{job_id} #{field}: #{Scoping.violation_message(field)}"
      end)

    Logger.error(
      "Sandbox merge failed. Out-of-project credential references " <>
        "survived the provisioner guard (backstop caught): #{details}"
    )

    :merge_failed
  end

  defp classify_merge_error(reason) do
    Logger.error("Sandbox merge failed. #{inspect(reason)}")
    :merge_failed
  end

  defp merge_error_details(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)
  end

  @doc """
  Sets the environment `sandbox`'s runs resolve credentials in, such as
  `staging`. Callers must authorise `:choose_environment` first. A root
  project always runs in `main`, so only a sandbox's can be set here.
  """
  @spec set_environment(Project.t(), User.t(), String.t() | nil) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def set_environment(
        %Project{parent_id: parent_id} = sandbox,
        %User{} = actor,
        env
      )
      when not is_nil(parent_id) do
    Lightning.Projects.update_project(sandbox, %{env: env}, actor)
  end

  @doc """
  Updates a sandbox project's basic attributes.

  ## Parameters
  * `sandbox` - Sandbox project to update (or sandbox ID as string)
  * `actor` - User performing the update (needs `:owner` or `:admin` role on sandbox)
  * `attrs` - Map with `:name`, `:color`, and/or `:env` keys

  ## Returns
  * `{:ok, updated_sandbox}` - Successfully updated sandbox
  * `{:error, :unauthorized}` - Actor lacks permission on sandbox
  * `{:error, :not_found}` - Sandbox ID not found (when using string ID)
  * `{:error, :audit_failed}` - The audit event was refused
  * `{:error, :concurrent_edit}` - Another request deleted the sandbox while
    this one ran
  * `{:error, changeset}` - Validation error

  ## Example

  ```elixir
  {:ok, updated} = Sandboxes.update_sandbox(sandbox, user, %{
    name: "new-name",
    color: "#ff6b35"
  })
  ```
  """
  @spec update_sandbox(Project.t() | Ecto.UUID.t(), User.t(), map()) ::
          {:ok, Project.t()}
          | {:error,
             :unauthorized
             | :not_found
             | :audit_failed
             | :concurrent_edit
             | Ecto.Changeset.t()}
  def update_sandbox(%Project{} = sandbox, %User{} = actor, attrs)
      when is_map(attrs) do
    Permissions.can?(
      :sandboxes,
      :update_sandbox,
      actor,
      sandbox
    )
    |> if do
      allowed_attrs = Map.take(attrs, [:name, :color])
      Lightning.Projects.update_project(sandbox, allowed_attrs, actor)
    else
      {:error, :unauthorized}
    end
  end

  def update_sandbox(sandbox_id, %User{} = actor, attrs)
      when is_binary(sandbox_id) and is_map(attrs) do
    case Lightning.Projects.get_project(sandbox_id) do
      %Project{} = sandbox -> update_sandbox(sandbox, actor, attrs)
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Returns `true` when `user` has an `:admin` or `:owner` role on any ancestor
  of `project`, walking the parent chain.

  Used to enforce the parent-admin floor rule: a user who is admin/owner on
  any ancestor project cannot be removed from, or downgraded within, a
  sandbox descended from that project.
  """
  @spec parent_admin?(Project.t(), User.t()) :: boolean()
  def parent_admin?(%Project{} = project, %User{} = user) do
    project
    |> ancestors()
    |> Enum.any?(fn ancestor ->
      Lightning.Projects.get_project_user_role(user, ancestor) in [
        :admin,
        :owner
      ]
    end)
  end

  defp ancestors(%Project{parent_id: nil}), do: []

  defp ancestors(%Project{parent_id: parent_id}) do
    case Lightning.Projects.get_project(parent_id) do
      nil -> []
      %Project{} = parent -> [parent | ancestors(parent)]
    end
  end

  @doc """
  Deletes a sandbox and all its descendant projects.

  ## Parameters
  * `sandbox` - Sandbox project to delete (or sandbox ID as string)
  * `actor` - User performing the deletion (needs `:owner` or `:admin` role on sandbox)

  ## Returns
  * `{:ok, deleted_sandbox}` - Successfully deleted sandbox and descendants
  * `{:error, :unauthorized}` - Actor lacks permission on sandbox
  * `{:error, :not_found}` - Sandbox ID not found (when using string ID)
  * `{:error, reason}` - Database or other deletion error

  ## Example
      {:ok, deleted} = Sandboxes.delete_sandbox(sandbox, user)
  """
  @spec delete_sandbox(Project.t() | Ecto.UUID.t(), User.t()) ::
          {:ok, Project.t()} | {:error, :unauthorized | :not_found | term()}
  def delete_sandbox(%Project{} = sandbox, %User{} = actor) do
    if Permissions.can?(:sandboxes, :delete_sandbox, actor, sandbox) do
      Lightning.Projects.delete_project(sandbox)
    else
      {:error, :unauthorized}
    end
  end

  def delete_sandbox(sandbox_id, %User{} = actor) when is_binary(sandbox_id) do
    case Lightning.Projects.get_project(sandbox_id) do
      %Project{} = sandbox -> delete_sandbox(sandbox, actor)
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Schedules a sandbox and its entire descendant subtree for deletion.

  The sandbox stays in the database for a grace period (controlled by
  `PURGE_DELETED_AFTER_DAYS`) before the Oban purge worker permanently
  deletes it. During the grace period the sandbox is hidden from the
  parent's sandbox listing but remains recoverable via
  `cancel_scheduled_sandbox_deletion/2`.

  All triggers in the subtree are disabled so that scheduled work stops
  immediately. The scheduled timestamp is applied to the target and every
  descendant in a single transaction so the entire subtree shares a grace
  period and gets purged together.

  ## Cascade semantics

  Scheduling cascades through every descendant unconditionally. If a child
  sandbox was already scheduled separately (with an earlier timestamp), that
  earlier timestamp is overwritten with the new one. The intent is that
  scheduling a parent always synchronises the whole subtree's grace window;
  if you need a child to be purged on its original earlier timestamp, do not
  schedule the parent.

  ## Parameters
  * `sandbox` - Sandbox project to schedule (or sandbox ID as string)
  * `actor` - User performing the action (needs `:delete_sandbox` permission)

  ## Returns
  * `{:ok, scheduled_sandbox}` - Sandbox subtree scheduled for deletion
  * `{:error, :unauthorized}` - Actor lacks permission on the sandbox
  * `{:error, :not_found}` - Sandbox ID not found (when using a string ID)
  * `{:error, reason}` - Database or other failure
  """
  @spec schedule_sandbox_deletion(Project.t() | Ecto.UUID.t(), User.t()) ::
          {:ok, Project.t()} | {:error, :unauthorized | :not_found | term()}
  def schedule_sandbox_deletion(%Project{} = sandbox, %User{} = actor) do
    if Permissions.can?(:sandboxes, :delete_sandbox, actor, sandbox) do
      do_schedule_sandbox_deletion(sandbox)
    else
      {:error, :unauthorized}
    end
  end

  def schedule_sandbox_deletion(sandbox_id, %User{} = actor)
      when is_binary(sandbox_id) do
    case Lightning.Projects.get_project(sandbox_id) do
      %Project{} = sandbox -> schedule_sandbox_deletion(sandbox, actor)
      nil -> {:error, :not_found}
    end
  end

  @doc """
  Clears the scheduled deletion on a sandbox subtree, restoring it to active use.

  Walks every descendant of `sandbox` and clears `scheduled_deletion` on any
  row that has it set. Triggers are not automatically re-enabled: this is an
  admin recovery path and the operator decides whether the subtree should
  resume firing triggers.

  ## Cascade semantics

  The cancel clears `scheduled_deletion` on every descendant that has it set,
  regardless of whether the schedule originated from this subtree's parent
  or from a separate scheduling action on the descendant itself. Any row
  whose `scheduled_deletion` is already nil is left alone.

  ## Limit

  Restoring a sandbox moves it back into the active count, so the same
  usage-limit action that gates new sandbox creation also gates restore.
  When the active-sandbox count is already at the limit, restore is
  refused with `{:error, :too_many_sandboxes, message}`; the operator
  needs to delete an active sandbox first.

  ## Parameters
  * `sandbox` - Sandbox project to restore (or sandbox ID as string)
  * `actor` - User performing the action (needs `:cancel_scheduled_deletion`
    permission — the same owner/admin rule as `:delete_sandbox`, read directly
    rather than through Scope, since the subject is by definition a project
    scheduled for deletion)

  ## Returns
  * `{:ok, restored_sandbox}` - Sandbox subtree restored
  * `{:error, :unauthorized}` - Actor lacks permission on the sandbox
  * `{:error, :not_found}` - Sandbox ID not found (when using a string ID)
  * `Lightning.Extensions.UsageLimiting.error()` - Limit reached
  """
  @spec cancel_scheduled_sandbox_deletion(
          Project.t() | Ecto.UUID.t(),
          User.t()
        ) ::
          {:ok, Project.t()}
          | {:error, :unauthorized | :not_found | term()}
          | Lightning.Extensions.UsageLimiting.error()
  def cancel_scheduled_sandbox_deletion(%Project{} = sandbox, %User{} = actor) do
    if Permissions.can?(:sandboxes, :cancel_scheduled_deletion, actor, sandbox) do
      case ProjectLimiter.limit_new_sandbox(sandbox.id) do
        :ok -> do_cancel_scheduled_sandbox_deletion(sandbox)
        {:error, _reason, _message} = error -> error
      end
    else
      {:error, :unauthorized}
    end
  end

  def cancel_scheduled_sandbox_deletion(sandbox_id, %User{} = actor)
      when is_binary(sandbox_id) do
    case Lightning.Projects.get_project(sandbox_id) do
      %Project{} = sandbox -> cancel_scheduled_sandbox_deletion(sandbox, actor)
      nil -> {:error, :not_found}
    end
  end

  defp do_schedule_sandbox_deletion(%Project{} = sandbox) do
    date = scheduled_deletion_date()
    subtree_ids = subtree_ids(sandbox)

    Repo.transact(fn ->
      {_count, _} =
        Repo.update_all(
          from(p in Project, where: p.id in ^subtree_ids),
          set: [scheduled_deletion: date]
        )

      {_count, _} =
        Repo.update_all(
          from(t in Trigger,
            join: w in assoc(t, :workflow),
            where: w.project_id in ^subtree_ids and t.enabled == true
          ),
          set: [enabled: false]
        )

      SandboxPromExPlugin.fire_sandbox_scheduled_for_deletion_event()

      {:ok, %{sandbox | scheduled_deletion: date}}
    end)
    # Every descendant was wound down too, so every descendant's sessions have
    # to hear about it. After the commit, not inside it: a subscriber that
    # re-reads its project must not see it still live.
    |> tap(fn result ->
      with {:ok, _sandbox} <- result do
        Enum.each(subtree_ids, &Events.project_deletion_scheduled/1)
      end
    end)
  end

  defp do_cancel_scheduled_sandbox_deletion(%Project{} = sandbox) do
    subtree_ids = subtree_ids(sandbox)

    {_count, _} =
      Repo.update_all(
        from(p in Project,
          where: p.id in ^subtree_ids and not is_nil(p.scheduled_deletion)
        ),
        set: [scheduled_deletion: nil]
      )

    SandboxPromExPlugin.fire_sandbox_deletion_cancelled_event()

    {:ok, %{sandbox | scheduled_deletion: nil}}
  end

  @doc "The ids of every sandbox below `project`, at any depth."
  @spec descendant_ids(Project.t()) :: [Ecto.UUID.t()]
  def descendant_ids(%Project{} = project), do: tl(subtree_ids(project))

  @doc """
  The ids of `sandbox`'s project credential rows for `credential_ids`, the
  form `merge/4` takes them in. Credentials not linked to the sandbox are
  dropped.
  """
  @spec project_credential_ids(Project.t(), [Ecto.UUID.t()]) :: [Ecto.UUID.t()]
  def project_credential_ids(_sandbox, []), do: []

  def project_credential_ids(%Project{id: sandbox_id}, credential_ids) do
    from(pc in ProjectCredential,
      where:
        pc.project_id == ^sandbox_id and pc.credential_id in ^credential_ids,
      select: pc.id
    )
    |> Repo.all()
  end

  @doc """
  What merging `source` into `target` would do, writing nothing.

  Workflows are paired by name. Each has a `change`: `new` (only in the
  source), `changed`, `unchanged`, or `deleted` (only in the target, and made
  before the source was). `diverged` is `true` when the target's workflow
  changed since the source was made, so a merge would overwrite that work.
  `credentials` are the source's credentials the target isn't linked to, and
  `collections` the names a merge would create in the target.
  """
  @spec merge_preview(Project.t(), Project.t()) :: map()
  def merge_preview(%Project{} = source, %Project{} = target) do
    source_workflows = live_workflows(source.id)
    target_workflows = live_workflows(target.id)
    target_by_name = Map.new(target_workflows, &{&1.name, &1})
    source_names = MapSet.new(source_workflows, & &1.name)

    # `diverged_workflows(sandbox, target)` names the target's workflows whose
    # head the sandbox never saw; reversed, the sandbox's own changes.
    diverged = MapSet.new(MergeProjects.diverged_workflows(source, target))
    changed = MapSet.new(MergeProjects.diverged_workflows(target, source))

    paired =
      Enum.map(source_workflows, fn workflow ->
        target_workflow = Map.get(target_by_name, workflow.name)

        change =
          cond do
            is_nil(target_workflow) -> "new"
            MapSet.member?(changed, workflow.name) -> "changed"
            true -> "unchanged"
          end

        %{
          name: workflow.name,
          source_workflow_id: workflow.id,
          target_workflow_id: target_workflow && target_workflow.id,
          change: change,
          diverged: MapSet.member?(diverged, workflow.name)
        }
      end)

    deleted =
      for workflow <- target_workflows,
          not MapSet.member?(source_names, workflow.name),
          NaiveDateTime.compare(
            to_naive(workflow.inserted_at),
            to_naive(source.inserted_at)
          ) != :gt do
        %{
          name: workflow.name,
          source_workflow_id: nil,
          target_workflow_id: workflow.id,
          change: "deleted",
          diverged: false
        }
      end

    %{
      target_project_id: target.id,
      workflows: Enum.sort_by(paired ++ deleted, & &1.name),
      credentials: source_only_credentials(source, target),
      collections: preview_collections(source, target).to_create
    }
  end

  defp to_naive(%DateTime{} = value), do: DateTime.to_naive(value)
  defp to_naive(%NaiveDateTime{} = value), do: value

  defp live_workflows(project_id) do
    from(w in Workflow,
      where: w.project_id == ^project_id and is_nil(w.deleted_at),
      order_by: w.name
    )
    |> Repo.all()
  end

  defp source_only_credentials(source, target) do
    target_credential_ids =
      from(pc in ProjectCredential,
        where: pc.project_id == ^target.id,
        select: pc.credential_id
      )

    from(pc in ProjectCredential,
      join: c in assoc(pc, :credential),
      where:
        pc.project_id == ^source.id and
          pc.credential_id not in subquery(target_credential_ids),
      order_by: c.name,
      select: %{credential_id: c.id, name: c.name}
    )
    |> Repo.all()
  end

  defp subtree_ids(%Project{id: id}) do
    descendant_ids =
      [id]
      |> Lightning.Projects.descendants_query()
      |> Repo.all()

    [id | descendant_ids]
  end

  defp scheduled_deletion_date do
    case Lightning.Config.purge_deleted_after_days() do
      nil -> DateTime.utc_now()
      integer -> DateTime.utc_now() |> Timex.shift(days: integer)
    end
    |> DateTime.truncate(:second)
  end

  defp create_sandbox_from_parent(parent, actor, attrs) do
    sandbox_name = Map.fetch!(attrs, :name)
    sandbox_color = Map.get(attrs, :color)
    sandbox_env = Map.get(attrs, :env)

    Repo.transaction(fn ->
      if nesting_depth_exceeded?(parent) do
        Repo.rollback(:nesting_too_deep)
      end

      parent_with_data = load_parent_associations(parent)

      sandbox_attrs =
        build_sandbox_project_attributes(
          parent_with_data,
          actor,
          sandbox_name,
          sandbox_color,
          sandbox_env
        )
        |> maybe_put_id(Map.get(attrs, :id))

      case Lightning.Projects.create_sandbox(
             parent_with_data,
             sandbox_attrs,
             actor
           ) do
        {:ok, sandbox} ->
          sandbox
          |> Repo.preload(:project_users)
          |> clone_credentials_from_parent(parent_with_data)
          |> clone_keychains_from_parent(parent_with_data, actor)
          |> clone_workflows_from_parent(parent_with_data)
          |> finalize_sandbox_setup(parent_with_data, attrs)

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
    |> case do
      {:ok, project} ->
        SandboxPromExPlugin.fire_sandbox_created_event()
        {:ok, project}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp maybe_put_id(attrs, nil), do: attrs
  defp maybe_put_id(attrs, id), do: Map.put(attrs, :id, id)

  defp load_parent_associations(parent) do
    Repo.preload(parent,
      workflows: [
        jobs: [:project_credential, :keychain_credential],
        triggers: [:webhook_auth_methods],
        edges: []
      ],
      project_credentials: [:credential],
      project_users: []
    )
  end

  defp build_sandbox_project_attributes(parent, actor, name, color, env) do
    owner_membership = %{user_id: actor.id, role: :owner}

    additional_memberships =
      parent.project_users
      |> Enum.reject(&(&1.user_id == actor.id))
      |> Enum.map(fn pu ->
        role = if pu.role == :owner, do: :admin, else: pu.role
        %{user_id: pu.user_id, role: role}
      end)

    parent
    |> Map.take(@cloned_project_fields)
    |> Map.merge(%{
      name: name,
      color: color,
      env: env,
      project_users: [owner_membership | additional_memberships]
    })
  end

  defp clone_credentials_from_parent(sandbox, parent) do
    current_time = DateTime.utc_now() |> DateTime.truncate(:second)

    credential_rows =
      Enum.map(parent.project_credentials, fn parent_credential ->
        %{
          project_id: sandbox.id,
          credential_id: parent_credential.credential_id,
          inserted_at: current_time,
          updated_at: current_time
        }
      end)

    {_, inserted_credentials} =
      Repo.insert_all(ProjectCredential, credential_rows,
        on_conflict: :nothing,
        returning: [:id, :credential_id]
      )

    credential_id_mapping =
      Map.new(inserted_credentials, &{&1.credential_id, &1.id})

    Map.put(sandbox, :credential_id_mapping, credential_id_mapping)
  end

  defp clone_keychains_from_parent(sandbox, parent, actor) do
    used_keychains = collect_keychains_used_by_parent_jobs(parent)

    keychain_id_mapping =
      Enum.reduce(used_keychains, %{}, fn original_keychain, mapping ->
        cloned_keychain =
          create_or_find_keychain_in_sandbox(original_keychain, sandbox, actor)

        Map.put(mapping, original_keychain.id, cloned_keychain.id)
      end)

    Map.put(sandbox, :keychain_id_mapping, keychain_id_mapping)
  end

  defp collect_keychains_used_by_parent_jobs(parent) do
    parent.workflows
    |> Enum.flat_map(& &1.jobs)
    |> Enum.map(& &1.keychain_credential)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
  end

  defp create_or_find_keychain_in_sandbox(original_keychain, sandbox, actor) do
    Repo.get_by(KeychainCredential,
      project_id: sandbox.id,
      name: original_keychain.name
    ) ||
      create_keychain_in_sandbox(original_keychain, sandbox, actor)
  end

  defp create_keychain_in_sandbox(original_keychain, sandbox, actor) do
    # `project_id` on the base struct is what
    # validate_default_credential_belongs_to_project reads first, so it is set
    # here rather than put_assoc'd afterwards, where the guard would not see it.
    %KeychainCredential{
      project: sandbox,
      project_id: sandbox.id,
      created_by_id: actor.id
    }
    |> KeychainCredential.changeset(%{
      name: original_keychain.name,
      path: original_keychain.path,
      default_credential_id: original_keychain.default_credential_id
    })
    |> Repo.insert!()
  end

  defp clone_workflows_from_parent(sandbox, parent) do
    workflow_id_mapping = create_sandbox_workflows(parent, sandbox)

    updated_sandbox =
      sandbox
      |> Map.put(:workflow_id_mapping, workflow_id_mapping)

    job_id_mapping =
      clone_jobs_with_updated_references(
        parent,
        updated_sandbox.workflow_id_mapping,
        updated_sandbox.credential_id_mapping,
        updated_sandbox.keychain_id_mapping
      )

    trigger_id_mapping =
      clone_triggers_with_disabled_state(parent, workflow_id_mapping)

    updated_sandbox
    |> Map.put(:job_id_mapping, job_id_mapping)
    |> Map.put(:trigger_id_mapping, trigger_id_mapping)
    |> clone_workflow_edges(parent)
    |> update_node_positions(parent)
  end

  defp create_sandbox_workflows(parent, sandbox) do
    Enum.reduce(parent.workflows, %{}, fn parent_workflow, mapping ->
      {:ok, _} = WorkflowVersions.ensure_version_recorded(parent_workflow)

      {:ok, sandbox_workflow} =
        %Workflow{}
        |> Workflow.changeset(%{
          name: parent_workflow.name,
          project_id: sandbox.id,
          concurrency: parent_workflow.concurrency,
          enable_job_logs: parent_workflow.enable_job_logs,
          positions: %{}
        })
        |> Ecto.Changeset.put_change(:state, :draft)
        |> Repo.insert()

      Map.put(mapping, parent_workflow.id, sandbox_workflow.id)
    end)
  end

  defp clone_jobs_with_updated_references(
         parent,
         workflow_id_mapping,
         credential_id_mapping,
         keychain_id_mapping
       ) do
    parent.workflows
    |> Enum.flat_map(
      &clone_jobs_for_workflow(
        &1,
        workflow_id_mapping,
        credential_id_mapping,
        keychain_id_mapping
      )
    )
    |> Map.new()
  end

  defp clone_jobs_for_workflow(
         parent_workflow,
         workflow_id_mapping,
         credential_id_mapping,
         keychain_id_mapping
       ) do
    sandbox_workflow_id = Map.fetch!(workflow_id_mapping, parent_workflow.id)

    Enum.map(parent_workflow.jobs, fn parent_job ->
      sandbox_keychain_id =
        get_sandbox_keychain_id(parent_job, keychain_id_mapping)

      sandbox_credential_id =
        get_sandbox_credential_id(
          parent_job,
          sandbox_keychain_id,
          credential_id_mapping
        )

      sandbox_job =
        parent_job
        |> build_job_attributes(
          sandbox_workflow_id,
          sandbox_credential_id,
          sandbox_keychain_id
        )
        |> create_sandbox_job()

      {parent_job.id, sandbox_job.id}
    end)
  end

  defp clone_triggers_with_disabled_state(parent, workflow_id_mapping) do
    parent.workflows
    |> Enum.flat_map(fn parent_workflow ->
      sandbox_workflow_id = Map.fetch!(workflow_id_mapping, parent_workflow.id)

      Enum.map(parent_workflow.triggers, fn parent_trigger ->
        sandbox_trigger_attrs = %{
          id: Ecto.UUID.generate(),
          workflow_id: sandbox_workflow_id,
          type: parent_trigger.type,
          enabled: false,
          comment: parent_trigger.comment,
          custom_path: parent_trigger.custom_path,
          cron_expression: parent_trigger.cron_expression,
          webhook_reply: parent_trigger.webhook_reply,
          webhook_response_config:
            webhook_response_config_attrs(parent_trigger.webhook_response_config)
        }

        {:ok, sandbox_trigger} = insert_sandbox_trigger(sandbox_trigger_attrs)

        if parent_trigger.webhook_auth_methods &&
             parent_trigger.webhook_auth_methods != [] do
          sandbox_trigger
          |> Repo.preload(:webhook_auth_methods)
          |> Ecto.Changeset.change()
          |> Ecto.Changeset.put_assoc(
            :webhook_auth_methods,
            parent_trigger.webhook_auth_methods
          )
          |> Repo.update!()
        end

        {parent_trigger.id, sandbox_trigger.id}
      end)
    end)
    |> Map.new()
  end

  defp webhook_response_config_attrs(nil), do: nil

  defp webhook_response_config_attrs(config) do
    %{success_code: config.success_code, error_code: config.error_code}
  end

  # A parent can hold a pre-migration path the clone's changeset rejects. The
  # clone is written without it and the value copied in directly. Verbatim
  # matters: an empty clone would clear the parent's path on promote.
  defp insert_sandbox_trigger(attrs) do
    # `mode: :savepoint` so a DB-level failure leaves the retry below usable.
    %Trigger{}
    |> Trigger.changeset(attrs)
    |> Repo.insert(mode: :savepoint)
    |> case do
      {:ok, trigger} ->
        {:ok, trigger}

      {:error, changeset} ->
        # Only a format failure. The other two rules keyed to `:custom_path`,
        # a duplicate and a missing project, must not end with the path being
        # written back. Neither is reachable through a provision today.
        if Trigger.custom_path_shape_error?(changeset) do
          insert_with_legacy_custom_path(attrs)
        else
          {:error, changeset}
        end
    end
  end

  defp insert_with_legacy_custom_path(attrs) do
    with {:ok, trigger} <-
           %Trigger{}
           |> Trigger.changeset(%{attrs | custom_path: nil})
           |> Repo.insert() do
      {1, _} =
        Repo.update_all(
          from(t in Trigger, where: t.id == ^trigger.id),
          set: [custom_path: attrs.custom_path]
        )

      {:ok, %{trigger | custom_path: attrs.custom_path}}
    end
  end

  defp clone_workflow_edges(sandbox, parent) do
    Enum.each(parent.workflows, fn parent_workflow ->
      sandbox_workflow_id =
        Map.fetch!(sandbox.workflow_id_mapping, parent_workflow.id)

      Enum.each(parent_workflow.edges, fn parent_edge ->
        %Edge{}
        |> Edge.changeset(%{
          id: Ecto.UUID.generate(),
          workflow_id: sandbox_workflow_id,
          condition_type: parent_edge.condition_type,
          condition_expression: parent_edge.condition_expression,
          condition_label: parent_edge.condition_label,
          enabled: parent_edge.enabled,
          source_job_id:
            parent_edge.source_job_id &&
              Map.fetch!(sandbox.job_id_mapping, parent_edge.source_job_id),
          source_trigger_id:
            parent_edge.source_trigger_id &&
              Map.fetch!(
                sandbox.trigger_id_mapping,
                parent_edge.source_trigger_id
              ),
          target_job_id:
            parent_edge.target_job_id &&
              Map.fetch!(sandbox.job_id_mapping, parent_edge.target_job_id)
        })
        |> Repo.insert!()
      end)
    end)

    sandbox
  end

  defp update_node_positions(sandbox, parent) do
    Enum.each(parent.workflows, fn parent_workflow ->
      sandbox_workflow_id =
        Map.fetch!(sandbox.workflow_id_mapping, parent_workflow.id)

      parent_job_ids = Enum.map(parent_workflow.jobs, & &1.id)
      parent_trigger_ids = Enum.map(parent_workflow.triggers, & &1.id)

      combined_id_mapping =
        Map.merge(
          Map.take(sandbox.job_id_mapping, parent_job_ids),
          Map.take(sandbox.trigger_id_mapping, parent_trigger_ids)
        )

      updated_positions =
        remap_node_positions(
          parent_workflow.positions || %{},
          combined_id_mapping
        )

      Repo.get!(Workflow, sandbox_workflow_id)
      |> Ecto.Changeset.change(positions: updated_positions)
      |> Repo.update!()
    end)

    sandbox
  end

  defp finalize_sandbox_setup(sandbox, parent, original_attrs) do
    sandbox
    |> copy_workflow_version_history(sandbox.workflow_id_mapping)
    |> create_initial_workflow_snapshots()
    |> copy_selected_dataclips(parent.id, Map.get(original_attrs, :dataclip_ids))
    |> create_starting_dataclip(Map.get(original_attrs, :starting_dataclip))
    |> clone_collections_from_parent(parent)
    |> clone_channels_from_parent(parent)
  end

  # Channels arrive with their name, destination and switch. Their auth methods
  # point at the parent's webhook auth methods and project credentials, which a
  # sandbox doesn't share, so they are not copied.
  defp clone_channels_from_parent(sandbox, parent) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    rows =
      from(c in Lightning.Channels.Channel,
        where: c.project_id == ^parent.id,
        select: %{
          name: c.name,
          destination_url: c.destination_url,
          enabled: c.enabled
        }
      )
      |> Repo.all()
      |> Enum.map(
        &Map.merge(&1, %{
          id: Ecto.UUID.generate(),
          project_id: sandbox.id,
          lock_version: 0,
          inserted_at: now,
          updated_at: now
        })
      )

    Repo.insert_all(Lightning.Channels.Channel, rows)
    sandbox
  end

  defp clone_collections_from_parent(sandbox, parent) do
    parent_names = parent |> Collections.list_project_collections() |> names()
    insert_empty_collections(sandbox.id, parent_names)
    sandbox
  end

  @doc """
  Computes the collections a merge from `source` into `target` would create,
  without applying anything.

  Returns a map with:

  * `:to_create` - sorted names that exist only in the source and would be
    created empty in the target

  Used by the merge screen to show what a merge would change before the
  user commits to it. Callers pass the names the user explicitly unchecked
  back as `:skip_collections`; the merge recomputes the missing names at
  merge time, so a collection added to the source after the preview is
  still created. A merge never deletes collections, so there is nothing
  else to preview.
  """
  @spec preview_collections(Project.t(), Project.t()) :: %{
          to_create: [String.t()]
        }
  def preview_collections(%Project{} = source, %Project{} = target) do
    %{
      to_create:
        source
        |> source_only_collection_names(target)
        |> MapSet.to_list()
        |> Enum.sort()
    }
  end

  @doc """
  Creates the source's collections in its merge target.

  Names only in the source are created empty in the target; collection data
  is never copied. Collections that exist only in the target are never
  touched - a merge cannot delete a collection.

  ## Options

    * `:skip_names` - collection names not to create even though the target
      lacks them; everything else missing is created. Defaults to `[]`.
      The merge passes the names the user explicitly unchecked, so any
      collection added to the source since the preview is still created.
  """
  @spec sync_collections(Project.t(), Project.t(), keyword()) ::
          {:ok, %{created: non_neg_integer()}}
  def sync_collections(%Project{} = source, %Project{} = target, opts \\ []) do
    skip_names = Keyword.get(opts, :skip_names, [])

    to_create =
      source
      |> source_only_collection_names(target)
      |> MapSet.difference(MapSet.new(skip_names))

    {created, _} = insert_empty_collections(target.id, to_create)

    {:ok, %{created: created}}
  end

  defp validate_skip_collections!(names) when is_list(names) do
    if Enum.all?(names, &is_binary/1) do
      names
    else
      raise ArgumentError,
            ":skip_collections must be a list of collection names, " <>
              "got: #{inspect(names)}"
    end
  end

  defp validate_skip_collections!(other) do
    raise ArgumentError,
          ":skip_collections must be a list of collection names, " <>
            "got: #{inspect(other)}"
  end

  # Shared by the merge-time sync and the merge screen's preview so the two
  # cannot disagree.
  defp source_only_collection_names(source, target) do
    source_names = source |> Collections.list_project_collections() |> names()
    target_names = target |> Collections.list_project_collections() |> names()

    MapSet.difference(source_names, target_names)
  end

  defp names(collections), do: MapSet.new(collections, & &1.name)

  defp insert_empty_collections(project_id, names) do
    if Enum.empty?(names) do
      {0, nil}
    else
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      rows =
        Enum.map(names, fn name ->
          %{
            id: Ecto.UUID.generate(),
            name: name,
            project_id: project_id,
            byte_size_sum: 0,
            inserted_at: now,
            updated_at: now
          }
        end)

      # Concurrent merges may race to create the same collection.
      Repo.insert_all(Collection, rows, on_conflict: :nothing)
    end
  end

  defp copy_workflow_version_history(sandbox, workflow_id_mapping) do
    latest_versions =
      from(version in WorkflowVersion,
        where: version.workflow_id in ^Map.keys(workflow_id_mapping),
        distinct: version.workflow_id,
        order_by: [
          asc: version.workflow_id,
          desc: version.inserted_at,
          desc: version.id
        ],
        select: %{
          workflow_id: version.workflow_id,
          hash: version.hash,
          source: version.source
        }
      )
      |> Repo.all()

    Enum.each(latest_versions, fn %{
                                    workflow_id: parent_workflow_id,
                                    hash: version_hash,
                                    source: version_source
                                  } ->
      Repo.insert!(%WorkflowVersion{
        workflow_id: Map.fetch!(workflow_id_mapping, parent_workflow_id),
        hash: version_hash,
        source: version_source
      })
    end)

    sandbox
  end

  defp create_initial_workflow_snapshots(sandbox) do
    sandbox_workflow_ids = Map.values(sandbox.workflow_id_mapping)

    Enum.each(sandbox_workflow_ids, fn workflow_id ->
      Lightning.Workflows.Workflow
      |> Repo.get!(workflow_id)
      |> Workflows.maybe_create_latest_snapshot()
    end)

    sandbox
  end

  defp copy_selected_dataclips(sandbox, _parent_id, nil), do: sandbox
  defp copy_selected_dataclips(sandbox, _parent_id, []), do: sandbox

  defp copy_selected_dataclips(sandbox, parent_id, dataclip_ids)
       when is_list(dataclip_ids) do
    selected_dataclips =
      from(dataclip in Dataclip,
        where:
          dataclip.project_id == ^parent_id and
            dataclip.id in ^dataclip_ids and
            dataclip.type in ^@allowed_dataclip_types and
            not is_nil(dataclip.name) and is_nil(dataclip.wiped_at),
        select: %{
          name: dataclip.name,
          body: type(dataclip.body, :map),
          request:
            fragment(
              "case when ? = 'http_request' then ? else null end",
              dataclip.type,
              dataclip.request
            ),
          type: dataclip.type
        }
      )
      |> Repo.all()

    copied =
      Enum.map(selected_dataclips, fn dataclip_attrs ->
        dataclip_attrs
        |> Map.put(:project_id, sandbox.id)
        |> Dataclip.new()
        |> Repo.insert!()
      end)

    case copied do
      [%Dataclip{id: id}] -> %{sandbox | starting_dataclip_id: id}
      _ -> sandbox
    end
  end

  defp create_starting_dataclip(sandbox, nil), do: sandbox

  defp create_starting_dataclip(sandbox, %{body: body, name: name}) do
    dataclip =
      %{project_id: sandbox.id, body: body, name: name, type: :saved_input}
      |> Dataclip.new()
      |> Repo.insert!()

    %{sandbox | starting_dataclip_id: dataclip.id}
  end

  defp get_sandbox_keychain_id(
         %{keychain_credential: %KeychainCredential{id: parent_keychain_id}},
         keychain_id_mapping
       ) do
    Map.get(keychain_id_mapping, parent_keychain_id)
  end

  defp get_sandbox_keychain_id(_job, _keychain_id_mapping), do: nil

  defp get_sandbox_credential_id(
         _job,
         sandbox_keychain_id,
         _credential_id_mapping
       )
       when not is_nil(sandbox_keychain_id) do
    nil
  end

  defp get_sandbox_credential_id(
         %{project_credential: %ProjectCredential{credential_id: credential_id}},
         nil,
         credential_id_mapping
       ) do
    Map.get(credential_id_mapping, credential_id)
  end

  defp get_sandbox_credential_id(
         _job,
         _sandbox_keychain_id,
         _credential_id_mapping
       ),
       do: nil

  defp build_job_attributes(
         parent_job,
         sandbox_workflow_id,
         sandbox_credential_id,
         sandbox_keychain_id
       ) do
    %{
      id: Ecto.UUID.generate(),
      name: parent_job.name,
      body: parent_job.body,
      adaptor: parent_job.adaptor,
      workflow_id: sandbox_workflow_id,
      project_credential_id: sandbox_credential_id,
      keychain_credential_id: sandbox_keychain_id
    }
  end

  defp create_sandbox_job(job_attrs) do
    %Job{} |> Job.changeset(job_attrs) |> Repo.insert!()
  end

  defp remap_node_positions(parent_positions, id_mapping)
       when is_map(parent_positions) do
    parent_positions
    |> Enum.reduce(%{}, fn {parent_node_id, coordinates}, updated_positions ->
      case Map.get(id_mapping, parent_node_id) do
        nil ->
          updated_positions

        sandbox_node_id ->
          Map.put(updated_positions, sandbox_node_id, coordinates)
      end
    end)
    |> case do
      empty_map when map_size(empty_map) == 0 -> nil
      positions_map -> positions_map
    end
  end
end
