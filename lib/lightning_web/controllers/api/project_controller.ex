defmodule LightningWeb.API.ProjectController do
  @moduledoc """
  The projects resource, for listing, showing, and creating or replacing
  projects.

  `GET /api/projects` is paginated. It takes `page` (default 1) and `page_size`
  (default 10, at most 100), and `include`, a comma-separated list of
  `workflows`, `members` and `stats`, which `GET /api/projects/:id` takes too.
  `2022-03-01` ignores any other value.

  `POST` and `PUT` are new in `2026-12-01`; an earlier version gets 404. They
  take a resource document, `{"data": {"type": "projects", "attributes":
  {...}}}`, with `notify` in the top-level `meta`, and point errors where the
  document sent the key, such as `#/data/attributes/name`. Any key a route
  doesn't accept is a 422 `unknown_key` entry at that key.

  `members` is a list of `{"email", "role"}` objects, where `role` is `viewer`,
  `editor`, `admin` or `owner`. Exactly one member is the `owner`, and each
  email must belong to an existing user.

  `members` and `notify` apply only when the `PUT` creates the project.
  `notify` defaults to `true` and emails each member added.

  The `PUT` answers 201 when it creates the project and 200 when it replaces
  one.

  `PATCH /api/projects/:id`, `PUT /api/projects/:id/data_retention` and
  `PUT /api/projects/:id/support_access` change an existing project's
  settings, as its settings page does, each under the permission the page
  checks for it. New in `2026-12-01`. Each body is checked against its
  request body in the OpenAPI spec, and each answers the project as `show/2`
  does.
  """
  use LightningWeb, :controller

  import Ecto.Changeset
  import LightningWeb.API.Version, only: [sigil_V: 2, require_since: 2]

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
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug :require_since,
       ~V[2026-12-01]
       when action in [
              :create,
              :update,
              :patch,
              :put_data_retention,
              :put_support_access
            ]

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show]

  plug AuthorizeAction,
       {:project_users, :edit_project}
       when action in [:update, :patch, :put_support_access]

  plug AuthorizeAction,
       {:project_users, :edit_data_retention}
       when action == :put_data_retention

  plug AuthorizeAction,
       {:provisioning, :create_own_project}
       when action == :create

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
  - `params` - Map of query parameters for pagination, `include`, `sort` and
    `search`

  `include` is a comma-separated list of `workflows`, `members` and `stats`, read by
  `LightningWeb.API.Filters.projects/1`. Each one asked for puts that
  relationship on every project, as resource identifiers, and the records once
  each in the top-level `included`. A relationship not
  asked for is absent; one asked for and empty is `{"data": []}`. `members`
  are `project-memberships` records, each with its `role` and its `project`
  and `user`; the users come in `included` too, with only their names and
  email. `stats` is a `project-stats` record per project, with the same id,
  holding the figures its card shows (`Lightning.Projects.paginate_projects_for/3`).
  From `2026-12-01` an unknown value is 400 `invalid_parameter` with
  an `invalid_include` entry; `2022-03-01` ignores it.

  From `2026-12-01`, `sort` orders the list by one field, `name` or
  `stats.last_updated_at`, `-` before it for descending, and `search` keeps
  the projects whose name contains it (`Filters.projects/1`). `2022-03-01`
  ignores both.

  ## Returns

  - Renders JSON with paginated list of projects

  ## Examples

      GET /api/projects
      GET /api/projects?page=2&page_size=50
      GET /api/projects?include=workflows,members
      GET /api/projects?include=stats
      GET /api/projects?sort=-stats.last_updated_at&search=clinic
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def index(conn, _params) do
    with {:ok, %{params: list_params, include: include, filters: filters}} <-
           conn
           |> Filters.projects()
           |> Errors.refuse_parameters() do
      {page, computed} =
        Projects.paginate_projects_for(
          conn.assigns.scope,
          list_params,
          include
        )

      render(conn, "index.json",
        page: page,
        include: include,
        computed: computed,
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

  `include` takes the names `index/2` takes, read by
  `LightningWeb.API.Filters.project/1`, and answers the same relationships
  and `included` records, so a project reads the same from either route. It
  is read after the project is found, so a refusal or a 404 beats a 400.

  ## Examples

      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d
      GET /api/projects/a1b2c3d4-5e6f-7a8b-9c0d-1e2f3a4b5c6d?include=members,stats
  """
  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :access_project}
           ),
         {:ok, include} <-
           conn |> Filters.project() |> Errors.refuse_parameters() do
      {[project], computed} =
        Projects.with_includes(conn.assigns.scope, [project], include)

      render(conn, "show.json",
        project: project,
        include: include,
        computed: computed,
        conn: conn
      )
    end
  end

  @doc """
  Creates a project the caller owns, as the dashboard does: any person may.
  New in `2026-12-01`.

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
          |> put_resp_header("location", ~p"/api/projects/#{project}")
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
  Changes a project's `name`, `description` and `concurrency`, the settings
  page's general save, for its owner or an admin. New in `2026-12-01`.

  A key left out keeps its value; `null` clears `description` or
  `concurrency`. An id that names no project is never a create.
  """
  @spec patch(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def patch(conn, _params),
    do:
      change_settings(
        conn,
        :edit_project,
        "updateProject",
        ~w(name description concurrency)
      )

  @doc """
  Replaces a project's data retention: `retention_policy`,
  `history_retention_period` and `dataclip_retention_period`, every one sent,
  under `edit_data_retention`, as the settings page's data storage save.
  New in `2026-12-01`.

  `erase_all` clears the dataclip period, whatever was sent for it. A
  change of period emails the project's owner and admins.
  """
  @spec put_data_retention(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def put_data_retention(conn, _params),
    do:
      change_settings(
        conn,
        :edit_data_retention,
        "putProjectDataRetention",
        ~w(retention_policy history_retention_period dataclip_retention_period)
      )

  @doc """
  Turns support access on or off, `allow_support_access`, under
  `edit_project`, as the settings page's toggle. Kept out of `patch/2`, as
  the page keeps it out of its general save. New in `2026-12-01`.

  Sending the value the project has changes nothing and records nothing.
  """
  @spec put_support_access(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def put_support_access(conn, _params),
    do:
      change_settings(
        conn,
        :edit_project,
        "putProjectSupportAccess",
        ~w(allow_support_access)
      )

  # The spec closes each body to `keys`. Taking them again means a privileged
  # field `update_project/3` would cast, such as `requires_mfa` or
  # `scheduled_deletion`, never gets through a route if its spec is loosened.
  defp change_settings(conn, action, operation_id, keys) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, action}
           ),
         {:ok, body} <-
           Request.document(conn, "projects", id: project.id, spec: operation_id),
         :ok <- Errors.refuse(body.entries),
         {:ok, project} <-
           Projects.update_project(
             project,
             Map.take(body.attributes, keys),
             conn.assigns.current_resource
           ) do
      render_project(conn, project)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: [:data, :attributes])}

      error ->
        error
    end
  end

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

  defp render_project(conn, project),
    do: render(conn, "show.json", project: project, conn: conn)
end
