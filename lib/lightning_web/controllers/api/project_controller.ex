defmodule LightningWeb.API.ProjectController do
  @moduledoc """
  The projects resource, for listing, showing, and creating or replacing
  projects.

  `GET /api/projects` is paginated. It takes `page` (default 1) and `page_size`
  (default 10, at most 100). On `/api/v3` it also takes `include`, a
  comma-separated list of `workflows` and `members`; v2 ignores it.

  Each route is in two versions (`LightningWeb.API.Version`), which share
  these actions and differ only in the body they read and the view that
  answers:

    * `/api` (v2): `PUT /api/projects/:id` takes a flat object of `name`,
      which is required, `description`, `members` and `notify`, plus an
      optional `id` that must match the path, and points errors at those keys,
      such as `#/name`.
    * `/api/v3`: `POST` and `PUT` take a resource document,
      `{"data": {"type": "projects", "attributes": {...}}}`, with `notify` in
      the top-level `meta`, and point errors where the document sent the key,
      such as `#/data/attributes/name`. Links name `/api/v3` URLs. `POST` is
      v3's alone.

  Either way, any key a route doesn't accept is a 422 `unknown_key` entry at
  that key.

  `members` is a list of `{"email", "role"}` objects, where `role` is `viewer`,
  `editor`, `admin` or `owner`. Exactly one member is the `owner`, and each
  email must belong to an existing user.

  `members` and `notify` apply only when the `PUT` creates the project.
  `notify` defaults to `true` and emails each member added.

  The `PUT` answers 201 when it creates the project and 200 when it replaces
  one.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts
  alias Lightning.Policies.Permissions
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectUser
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  # First, so every answer from this controller, refusals too, has the
  # version's view.
  plug Version, v3: LightningWeb.API.V3.ProjectJSON

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show]

  plug AuthorizeAction,
       {:project_users, :edit_project}
       when action == :update

  plug AuthorizeAction,
       {:provisioning, :create_own_project}
       when action == :create

  plug AuthorizeAction,
       {:project_users, :delete_project}
       when action == :delete

  plug AuthorizeAction,
       {:project_users, :edit_project}
       when action == :merge

  plug AuthorizeAction,
       {:project_users, :copy_project}
       when action == :copy

  plug AuthorizeAction,
       {:project_users, :create_workflow}
       when action in [:show_promotion, :promote]

  @accepted [:name, :description, :members]
  @member_types %{email: :string, role: ProjectUser.RolesEnum}

  # The project changeset reports member errors under `owner` and
  # `project_users`. This API calls them `members`.
  @renames %{owner: :members, project_users: :members}

  @doc """
  Lists all projects accessible to the authenticated user.

  Returns a paginated list of projects that the current user or API token
  has access to.

  ## Parameters

  - `conn` - The Plug connection struct with the current resource assigned
  - `params` - Map of query parameters for pagination, and on v3 `include`

  `LightningWeb.API.Filters.projects/1` reads the request as its version does.
  v2 takes no `include`. On v3, `include` is a comma-separated list of
  `workflows` and `members`. Each one
  asked for puts that relationship on every project, as resource identifiers,
  and the records once each in the top-level `included`. A relationship not
  asked for is absent; one asked for and empty is `{"data": []}`. `members`
  are `project-memberships` records, each with its `role` and its `project`
  and `user`; the users come in `included` too, with only their names and
  email. An unknown value is 400 `invalid_parameter` with an `invalid_include`
  entry.

  ## Returns

  - Renders JSON with paginated list of projects

  ## Examples

      GET /api/projects
      GET /api/projects?page=2&page_size=50
      GET /api/v3/projects?include=workflows,members
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def index(conn, params) do
    with {:ok, filters} <-
           conn
           |> Filters.projects()
           |> Errors.refuse_parameters() do
      include = Map.get(filters, :include, [])

      page =
        Projects.paginate_projects_for(
          conn.assigns.scope,
          Filters.page(params),
          include
        )

      render(conn, "index.json",
        page: page,
        include: include,
        filters: filters,
        conn: conn
      )
    end
  end

  @doc """
  Shows a project to a caller who may access it.

  A caller who isn't a member, a member who hasn't met its MFA requirement, and
  a token without `projects:write` get 403. So does an id that names no
  project, unless the caller is a superuser or the service account, who get
  404 `not_found`. A project scheduled for deletion answers 409
  `scheduled_for_deletion` to a caller who may see it.

  ## Examples

      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :access_project}
           ) do
      render_project(conn, project)
    end
  end

  @doc """
  Creates a project the caller owns, as the dashboard does: any person may.
  Only `/api/v3` routes to it.

  The body's attributes are `name`, as the person typed it, and
  `description`. `Lightning.Projects.create_own_project/2` holds what the
  project gets from them. Any other key is refused, so a caller can't set a
  parent, members or other settings.

  The plug checks only the token grant, so the rule, which refuses the
  service account, is asked here, still before the body is read: a caller who
  may not create gets 403 whatever they sent.

  Answers 201 with the project, and its URL in `location`.
  """
  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    %{actor: user} = scope = conn.assigns.scope

    with :ok <-
           Permissions.permit(:provisioning, :create_own_project, scope, nil),
         {:ok, body} <-
           Request.document(conn, "projects", attributes: [:name, :description]),
         # Checked here too, so the body's own errors and the project's fields
         # answer together in one 422.
         changeset = Projects.change_own_project(user, body.attributes),
         :ok <-
           Errors.refuse(
             body.entries ++ from_changeset(changeset, body.attributes_under)
           ) do
      case Projects.create_own_project(user, body.attributes) do
        {:ok, project} ->
          conn
          |> put_status(:created)
          |> put_resp_header("location", ~p"/api/v3/projects/#{project}")
          |> render_project(project)

        {:error, changeset} ->
          {:error, problem(changeset, body.attributes_under)}
      end
    end
  end

  @doc """
  Creates the project under the path's id, or replaces the name and description
  of the one that has it.

  A refused body answers one 422 with every error in it, the body's keys, its
  members and the project's own fields together.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    {_location, id} = param = Request.param(conn, "id")

    with {:ok, target} <-
           Target.project_or_new(
             conn.assigns.scope,
             param,
             {:project_users, :edit_project},
             {:provisioning, :create_project}
           ),
         {:ok, body} <-
           Request.document(conn, "projects",
             id: id,
             attributes: @accepted,
             meta: [:notify]
           ) do
      %{attributes: attributes, attributes_under: under} = body

      members = cast({%{}, %{members: {:array, :map}}}, attributes, [:members])

      notify =
        {%{notify: true}, %{notify: :boolean}}
        |> cast(body.meta, [:notify])
        |> validate_required(:notify)

      fields = %{
        name: attributes["name"],
        description: attributes["description"]
      }

      entries =
        body.entries ++
          from_changeset(members, under) ++
          Errors.from_changeset(notify, %{}, under: body.meta_under)

      case target do
        %Project{__meta__: %{state: :built}} ->
          fields = Map.put(fields, :id, id)
          notify = get_field(notify, :notify)
          create_at(conn, fields, members, notify, entries, under)

        project ->
          replace(conn, project, fields, entries, under)
      end
    end
  end

  @doc """
  Deletes a project the caller owns. Only `/api/v3` routes to it.

  A main project is scheduled for deletion: its triggers are disabled and every
  collaborator is emailed at once, it answers 409 `scheduled_for_deletion` to
  everyone from then on, and the purge job later removes it with its sandboxes,
  workflows and history. Answers 202 with no body.

  A sandbox is deleted at once with its own sandboxes, and answers 204.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :delete_project}
           ) do
      if Project.sandbox?(project) do
        with {:ok, _project} <- Projects.delete_project(project),
             do: send_resp(conn, :no_content, "")
      else
        with {:ok, _project} <- Projects.schedule_project_deletion(project),
             do: send_resp(conn, :accepted, "")
      end
    end
  end

  @doc """
  Copies a project the caller owns into a new main project they own. Only
  `/api/v3` routes to it. The service account is refused.

  The body is optional: `{"data": {"type": "projects", "attributes":
  {"name": "..."}}}`; without a name the copy is called "<name>-copy".
  `Lightning.Projects.copy_project/3` holds what the copy takes. Answers 201
  with the copy and its URL in `location`.
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    # The copy is owned by a person, so the service account is refused before
    # any lookup.
    with {:ok, user} <- person(conn.assigns.current_resource),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :copy_project}
           ),
         {:ok, body} <- copy_body(conn) do
      case Projects.copy_project(
             project,
             user,
             body.attributes["name"]
           ) do
        {:ok, copy} ->
          conn
          |> put_status(:created)
          |> put_resp_header("location", ~p"/api/v3/projects/#{copy}")
          |> render_project(copy)

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, problem(changeset, body.attributes_under)}

        error ->
          error
      end
    end
  end

  # The body is optional, so an empty one takes the default name.
  defp copy_body(%{body_params: body}) when body == %{},
    do: {:ok, %{attributes: %{}, attributes_under: [:data, :attributes]}}

  defp copy_body(conn) do
    with {:ok, body} <- Request.document(conn, "projects", attributes: [:name]),
         :ok <- Errors.refuse(body.entries),
         do: {:ok, body}
  end

  @doc """
  Lists what promoting the path's sandbox would change in its parent: the
  workflows it adds, changes and removes, by id and name. Only `/api/v3`
  routes to it. Needs the editor role on the sandbox and on its parent. A
  main project has no promotion, so it answers 404.

      GET /api/v3/projects/:id/promotion
  """
  @spec show_promotion(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def show_promotion(conn, _params) do
    with {:ok, sandbox} <- promotion_sandbox(conn) do
      render(conn, "promotion.json",
        sandbox: sandbox,
        changes: Projects.Sandboxes.promotion_changes(sandbox)
      )
    end
  end

  @doc """
  Promotes the path's sandbox: merges every workflow it has into its parent as
  a new version, and deletes the parent's workflows it removed. Only `/api/v3`
  routes to it. Needs the editor role on the sandbox and on its parent; the
  service account is refused. Takes no body. Answers 201 with the changes it
  made, in the shape `GET .../promotion` lists them. The sandbox is kept.

      POST /api/v3/projects/:id/promotion
  """
  @spec promote(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def promote(conn, _params) do
    with {:ok, user} <- person(conn.assigns.current_resource),
         {:ok, sandbox} <- promotion_sandbox(conn),
         changes = Projects.Sandboxes.promotion_changes(sandbox),
         {:ok, _parent} <-
           sandbox |> Projects.Sandboxes.promote(user) |> merge_result() do
      conn
      |> put_status(:created)
      |> render("promotion.json", sandbox: sandbox, changes: changes)
    end
  end

  defp promotion_sandbox(conn) do
    scope = conn.assigns.scope
    permission = {:project_users, :create_workflow}

    with {:ok, sandbox} <-
           Target.project(scope, Request.param(conn, "id"), permission),
         :ok <- sandbox_only(sandbox),
         {:ok, _parent} <-
           Target.project(scope, {[:parent_id], sandbox.parent_id}, permission),
         do: {:ok, sandbox}
  end

  defp sandbox_only(%Project{parent_id: nil}), do: {:error, :not_found}
  defp sandbox_only(%Project{}), do: :ok

  @merge_types %{
    target_id: :binary_id,
    workflow_ids: {:array, :binary_id},
    project_credential_ids: {:array, :binary_id},
    collections: {:array, :string}
  }

  @doc """
  Merges the path's sandbox into another project in its workspace. Only
  `/api/v3` routes to it.

  The caller must be an admin or owner of the sandbox and at least an editor
  on the target. The body is `{"data": {"type": "merges", "attributes":
  {...}}, "meta": {"force": false}}`, where the attributes are:

    * `target_id` (required) - the project to merge into, in the sandbox's
      workspace (its parent, a sibling, or the root). One the caller can't
      edit workflows in is a 422 `not_found` entry; one outside the workspace
      a `not_allowed` entry.
    * `workflow_ids` - the sandbox's workflows to bring; all when absent.
    * `project_credential_ids` - the sandbox's project credentials to attach
      to the target first; none when absent.
    * `collections` - names of the sandbox's collections to create in the
      target; all it lacks when absent.

  When the target's workflows changed since the sandbox was made, the merge
  answers 409 `target_changed` unless `meta.force` is `true`. A
  GitHub-connected target is synced before and after. Afterwards the sandbox
  is scheduled for deletion. Answers 200 with the target project.
  """
  @spec merge(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def merge(conn, _params) do
    scope = conn.assigns.scope

    # The service account is refused before any lookup: a merge is recorded
    # against a person.
    with {:ok, actor} <- person(conn.assigns.current_resource),
         {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "id"),
             {:project_users, :edit_project}
           ),
         {:ok, body} <-
           Request.document(conn, "merges",
             attributes: Map.keys(@merge_types),
             meta: [:force]
           ),
         under = body.attributes_under,
         changeset =
           {%{}, @merge_types}
           |> cast(body.attributes, Map.keys(@merge_types))
           |> validate_required([:target_id]),
         force =
           {%{force: false}, %{force: :boolean}}
           |> cast(body.meta, [:force]),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{}, under: under) ++
               Errors.from_changeset(force, %{}, under: body.meta_under)
           ),
         {:ok, target} <-
           merge_target(scope, sandbox, get_field(changeset, :target_id), under),
         {:ok, _merged} <-
           sandbox
           |> Projects.Sandboxes.merge_and_retire(
             target,
             actor,
             merge_opts(changeset),
             get_field(force, :force)
           )
           |> merge_result() do
      render_project(conn, target)
    end
  end

  defp person(%Lightning.Accounts.User{} = user), do: {:ok, user}
  defp person(_service_account), do: {:error, :forbidden}

  defp merge_target(scope, sandbox, target_id, under) do
    at = under ++ [:target_id]

    with {:ok, target} <-
           scope
           |> Target.project(
             {[:target_id], target_id},
             {:project_users, :create_workflow}
           )
           |> refuse_target(at) do
      root = Projects.root_of(sandbox)

      if sandbox.parent_id != nil and target.id != sandbox.id and
           Projects.root_of(target).id == root.id do
        {:ok, target}
      else
        Errors.refuse([
          Errors.entry(
            at,
            {"is not another project in the sandbox's workspace",
             code: :not_allowed}
          )
        ])
      end
    end
  end

  defp refuse_target({:ok, target}, _at), do: {:ok, target}

  defp refuse_target({:error, _refused}, at),
    do: Errors.refuse([Errors.entry(at, Errors.not_visible())])

  defp merge_opts(changeset) do
    %{
      selected_workflow_ids: get_field(changeset, :workflow_ids),
      selected_credential_ids:
        get_field(changeset, :project_credential_ids) || [],
      collection_names: get_field(changeset, :collections)
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp merge_result({:ok, merged}), do: {:ok, merged}

  defp merge_result({:error, {:target_changed, _names}}),
    do: {:error, :target_changed}

  defp merge_result({:error, %Lightning.Extensions.Message{}}),
    do: {:error, :exceeds_limit}

  defp merge_result({:error, :merge_failed}),
    do: {:error, LightningWeb.API.Problem.new(:internal)}

  defp replace(conn, project, fields, entries, under) do
    changeset = Project.changeset(project, fields)

    with :ok <- Errors.refuse(entries ++ from_changeset(changeset, under)),
         {:ok, project} <-
           Projects.update_project(
             project,
             fields,
             conn.assigns.current_resource
           ) do
      render_project(conn, project)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, problem(changeset, under)}

      error ->
        error
    end
  end

  defp create_at(conn, fields, members, notify, entries, under) do
    {member_entries, fields, changeset} =
      case resolve_members(members, under) do
        {:ok, project_users} ->
          fields = Map.put(fields, :project_users, project_users)
          {[], fields, Project.project_with_users_changeset(%Project{}, fields)}

        # Without its members a new project can't be checked for an owner, so
        # only its own fields are.
        {:error, member_entries} ->
          {member_entries, fields, Project.changeset(%Project{}, fields)}
      end

    with :ok <-
           Errors.refuse(
             entries ++ member_entries ++ from_changeset(changeset, under)
           ) do
      insert(conn, fields, notify, under)
    end
  end

  defp insert(conn, attrs, notify, under) do
    case Projects.create_project(
           attrs,
           conn.assigns.current_resource,
           notify: notify
         ) do
      {:ok, project} ->
        conn |> put_status(:created) |> render_project(project)

      # Someone else created it since the lookup. Rerun the request so the
      # caller is checked against that project.
      {:error, changeset} ->
        if Request.id_taken?(changeset),
          do: update(conn, %{"id" => attrs.id}),
          else: {:error, problem(changeset, under)}
    end
  end

  defp from_changeset(changeset, under),
    do: Errors.from_changeset(changeset, @renames, under: under)

  defp problem(changeset, under),
    do: Errors.problem(changeset, @renames, under: under)

  # A members list of the wrong type is already among the request's entries.
  # The match holds because that changeset casts `members` alone.
  defp resolve_members(%{errors: [members: _error]}, _at), do: {:error, []}

  # Resolves each member's email to its user. Errors point at the member's
  # position in the request, which the project changeset doesn't keep.
  defp resolve_members(request, under) do
    changesets =
      (get_field(request, :members) || [])
      |> Enum.map(fn member ->
        {%{}, @member_types}
        |> cast(member, Map.keys(@member_types))
        |> validate_required(Map.keys(@member_types))
      end)

    user_ids =
      for(
        %{valid?: true} = changeset <- changesets,
        do: get_field(changeset, :email)
      )
      |> Accounts.list_users_by_emails()
      |> Map.new(&{String.downcase(&1.email), &1.id})

    {project_users, entries, _firsts} =
      changesets
      |> Enum.with_index()
      |> Enum.reduce({[], [], %{}}, fn {changeset, index}, acc ->
        resolve_member(changeset, under ++ [:members, index], user_ids, acc)
      end)

    if entries == [],
      do: {:ok, Enum.reverse(project_users)},
      else: {:error, Enum.reverse(entries)}
  end

  defp resolve_member(%{valid?: false} = changeset, path, _user_ids, acc) do
    {project_users, entries, firsts} = acc

    member_entries =
      for {field, error} <- changeset.errors,
          do: Errors.entry(path ++ [field], error)

    {project_users, member_entries ++ entries, firsts}
  end

  defp resolve_member(changeset, path, user_ids, acc) do
    {project_users, entries, firsts} = acc

    refuse_email =
      &{project_users, [Errors.entry(path ++ [:email], &1) | entries], firsts}

    case Map.fetch(user_ids, String.downcase(get_field(changeset, :email))) do
      :error ->
        refuse_email.(Errors.not_visible())

      {:ok, user_id} when is_map_key(firsts, user_id) ->
        refuse_email.(
          {"names the same user as " <> Errors.pointer(firsts[user_id]),
           code: :duplicate}
        )

      {:ok, user_id} ->
        project_user = %{user_id: user_id, role: get_field(changeset, :role)}
        {[project_user | project_users], entries, Map.put(firsts, user_id, path)}
    end
  end

  defp render_project(conn, project) do
    render(conn, "show.json",
      project: Projects.get_project_with_users!(project.id),
      conn: conn
    )
  end
end
