defmodule LightningWeb.ApiWorkflowsHelpers do
  @moduledoc false
  import ExUnit.Assertions
  import Lightning.Factories

  alias Lightning.Workflows

  def encode_decode(item) do
    item
    |> Jason.encode!()
    |> Jason.decode!()
    |> drop_workflow_state()
  end

  defp drop_workflow_state(%{"state" => _} = workflow),
    do: Map.delete(workflow, "state")

  defp drop_workflow_state(other), do: other

  # Sorted, because the database returns a workflow's jobs, edges and triggers
  # in no particular order.
  def remove_timestamps(list) when is_list(list) do
    list
    |> Enum.map(&Map.drop(&1, ["inserted_at", "updated_at"]))
    |> Enum.sort_by(& &1["id"])
  end

  def remove_timestamps(workflow) do
    Map.merge(workflow, %{
      "inserted_at" => nil,
      "updated_at" => nil,
      "edges" => remove_timestamps(workflow["edges"]),
      "jobs" => remove_timestamps(workflow["jobs"]),
      "triggers" => remove_timestamps(workflow["triggers"])
    })
  end

  @doc """
  A flat workflow, decoded, with its jobs, edges and triggers sorted by id, so
  two reads of one workflow compare equal whatever order the database gave.
  """
  def sort_children(workflow) do
    Enum.reduce(["edges", "jobs", "triggers"], workflow, fn key, workflow ->
      Map.update!(workflow, key, &Enum.sort_by(&1, fn child -> child["id"] end))
    end)
  end

  def get_saved_workflow(%{id: workflow_id}),
    do: get_saved_workflow(workflow_id)

  def get_saved_workflow(workflow_id),
    do: Workflows.get_workflow(workflow_id, include: [:edges, :jobs, :triggers])

  def assert_response(response_workflow) do
    response_workflow = encode_decode(response_workflow)

    saved_workflow =
      response_workflow["id"] |> get_saved_workflow() |> encode_decode()

    assert MapSet.new(response_workflow["jobs"]) ==
             MapSet.new(saved_workflow["jobs"])

    assert MapSet.new(response_workflow["edges"]) ==
             MapSet.new(saved_workflow["edges"])

    assert MapSet.new(response_workflow["triggers"]) ==
             MapSet.new(saved_workflow["triggers"])
  end

  def pluck_to_mapset(map, keys) do
    map
    |> Enum.into(MapSet.new(), fn e ->
      Map.take(e, keys)
    end)
  end

  def graph_body(project_id, edges, opts \\ []) do
    %{
      "name" => Keyword.get(opts, :name, "ordered"),
      "project_id" => project_id,
      "triggers" => [
        %{"id" => "t", "type" => "webhook", "enabled" => true}
      ],
      "jobs" =>
        for(
          id <- ["a", "b", "c"],
          do: %{"id" => id, "name" => "job #{id}", "body" => "fn(s => s)"}
        ),
      "edges" =>
        Enum.map(edges, fn
          {"t", to} ->
            %{
              "source_trigger_id" => "t",
              "target_job_id" => to,
              "condition_type" => "always"
            }

          {from, to} ->
            %{
              "source_job_id" => from,
              "target_job_id" => to,
              "condition_type" => "on_job_success"
            }
        end)
    }
  end

  @doc """
  A whole create document for `2026-12-01`: a webhook trigger, a job and the
  edge between them, each with a fresh id of the client's choosing.
  `attributes` are merged over the workflow's.
  """
  def workflow_document(attributes \\ %{}) do
    [trigger_id, job_id, edge_id] = for _n <- 1..3, do: Ecto.UUID.generate()

    %{
      "data" => %{
        "type" => "workflows",
        "id" => Ecto.UUID.generate(),
        "attributes" =>
          Map.merge(
            %{
              "name" => "new workflow",
              "concurrency" => nil,
              "enable_job_logs" => true,
              "positions" => %{},
              "triggers" => [
                %{"id" => trigger_id, "type" => "webhook"}
              ],
              "jobs" => [
                %{
                  "id" => job_id,
                  "name" => "Job 1",
                  "adaptor" => "@openfn/language-common@latest",
                  "body" => "fn(state => state);"
                }
              ],
              "edges" => [
                %{
                  "id" => edge_id,
                  "source_trigger_id" => trigger_id,
                  "target_job_id" => job_id,
                  "condition_type" => "always"
                }
              ]
            },
            attributes
          )
      }
    }
  end

  @doc """
  Turns a workflow on (`true`) or off (`false`) with
  `PUT /api/projects/:project_id/workflows/:id/enabled`. Any other `enabled`,
  or `:none` for a document without it, is sent as it is.
  """
  def put_enabled(conn, project_id, workflow_id, enabled) do
    attributes = if enabled == :none, do: %{}, else: %{"enabled" => enabled}

    conn
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Phoenix.ConnTest.dispatch(
      LightningWeb.Endpoint,
      :put,
      "/api/projects/#{project_id}/workflows/#{workflow_id}/enabled",
      Jason.encode!(%{
        "data" => %{"type" => "workflows", "attributes" => attributes}
      })
    )
  end

  @doc """
  The callers a write route's "who may reach it" tests ask as, for a describe's
  setup. Refused: a `viewer` of `project`, a `stranger`, a `superuser`, and
  `short_of_mfa`, an editor of `mfa_project` who hasn't met its MFA
  requirement. `editor` and `service_account` (a `projects:write` token) may
  write in `project`, and `permitted` names everyone who may: an admin, the
  editor, an owner, support staff with no membership and the service account.
  The workflows are `own` in `project`, `mfa_own` in `mfa_project`, `elsewhere`
  in another project, and `deleted`, a deleted one in `project`.
  """
  def write_callers(%{conn: conn}) do
    [editor, viewer, short_of_mfa, stranger, admin, owner] =
      insert_list(6, :user)

    project =
      insert(:project,
        allow_support_access: true,
        project_users: [
          %{user: editor, role: :editor},
          %{user: viewer, role: :viewer},
          %{user: admin, role: :admin},
          %{user: owner, role: :owner}
        ]
      )

    mfa_project =
      insert(:project,
        requires_mfa: true,
        project_users: [%{user: short_of_mfa, role: :editor}]
      )

    {service_account, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(conn, [
        "projects:write"
      ])

    bearer = &LightningWeb.ConnHelpers.assign_bearer(conn, &1)

    %{
      project: project,
      mfa_project: mfa_project,
      own: insert(:simple_workflow, project: project),
      mfa_own: insert(:simple_workflow, project: mfa_project),
      elsewhere: insert(:simple_workflow),
      deleted:
        insert(:simple_workflow,
          project: project,
          deleted_at: DateTime.utc_now()
        ),
      editor: bearer.(editor),
      viewer: bearer.(viewer),
      short_of_mfa: bearer.(short_of_mfa),
      stranger: bearer.(stranger),
      superuser: bearer.(insert(:user, role: :superuser)),
      service_account: service_account,
      permitted: [
        admin: bearer.(admin),
        editor: bearer.(editor),
        owner: bearer.(owner),
        support: bearer.(insert(:user, support_user: true)),
        service_account: service_account
      ]
    }
  end

  @doc """
  The refusals every write on one workflow gives, as
  `{caller, project_id, workflow_id, {status, code, entries}}` rows over
  `write_callers/1`'s map: a refused caller is 403 for any id, and a permitted
  one is 404 for a workflow the project hasn't got, a deleted one included, and
  400 for a malformed id.
  """
  def write_refusals(context) do
    %{project: project, mfa_project: mfa_project, own: own} = context
    unknown = Ecto.UUID.generate()
    refused = {403, :forbidden, []}
    not_found = {404, :not_found, []}

    not_a_uuid = fn segment ->
      {400, :invalid_parameter,
       [LightningWeb.API.ProblemHelpers.not_a_uuid_entry(%{"path" => segment})]}
    end

    for(
      caller <- [context.viewer, context.superuser],
      id <- [own.id, unknown, "not-a-uuid"],
      do: {caller, project.id, id, refused}
    ) ++
      for(
        id <- [own.id, unknown, "not-a-uuid", context.elsewhere.id],
        do: {context.stranger, project.id, id, refused}
      ) ++
      for(
        id <- [context.mfa_own.id, unknown, "not-a-uuid"],
        do: {context.short_of_mfa, mfa_project.id, id, refused}
      ) ++
      [
        {context.superuser, unknown, unknown, not_found},
        {context.superuser, "not-a-uuid", unknown, not_a_uuid.("project_id")}
      ] ++
      for(
        caller <- [context.editor, context.service_account],
        {id, expected} <- [
          {"not-a-uuid", not_a_uuid.("id")},
          {unknown, not_found},
          {context.elsewhere.id, not_found},
          {context.deleted.id, not_found}
        ],
        do: {caller, project.id, id, expected}
      )
  end

  @doc """
  Asserts none of `write_callers/1`'s workflows changed: each keeps its name,
  its deletion and its one enabled trigger.
  """
  def assert_workflows_unchanged(context) do
    for workflow <- [
          context.own,
          context.mfa_own,
          context.elsewhere,
          context.deleted
        ] do
      stored =
        workflow |> Lightning.Repo.reload!() |> Lightning.Repo.preload(:triggers)

      assert stored.name == workflow.name
      assert stored.deleted_at == workflow.deleted_at
      assert [%{enabled: true}] = stored.triggers
    end
  end
end
