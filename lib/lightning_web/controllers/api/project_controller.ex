defmodule LightningWeb.API.ProjectController do
  @moduledoc """
  The projects resource, for listing, showing, and creating or replacing
  projects.

  `GET /api/projects` is paginated. It takes `page` (default 1) and `page_size`
  (default 10, at most 100), and `include`, a comma-separated list of
  `workflows` and `members`.

  `PUT /api/projects/:id` takes `name`, which is required, `description`,
  `members` and `notify`, plus an optional `id` that must match the path. It
  refuses any other key with a 422 `unknown_key` entry at that key.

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

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action in [:index, :show]

  plug AuthorizeAction,
       {:project_users, :edit_project}
       when action == :update

  @accepted [:id, :name, :description, :members, :notify]
  @request_types %{members: {:array, :map}, notify: :boolean}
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
  - `params` - Map of query parameters for pagination and `include`

  `include` is a comma-separated list of `workflows` and `members`. Each one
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
      GET /api/projects?include=workflows,members
  """
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def index(conn, params) do
    with {:ok, filters} <-
           params
           |> Filters.project_includes()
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
  Creates the project under the path's id, or replaces the name and description
  of the one that has it.

  A refused body answers one 422 with every error in it, the body's keys, its
  members and the project's own fields together.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    body = conn.body_params
    {_location, id} = param = Request.param(conn, "id")

    with {:ok, target} <-
           Target.project_or_new(
             conn.assigns.scope,
             param,
             {:project_users, :edit_project},
             {:provisioning, :create_project}
           ),
         {:ok, body_entries} <- Request.check(body, id, @accepted) do
      request =
        {%{notify: true}, @request_types}
        |> cast(body, Map.keys(@request_types))
        |> validate_required(:notify)

      fields = %{name: body["name"], description: body["description"]}
      entries = body_entries ++ Errors.from_changeset(request)

      case target do
        %Project{__meta__: %{state: :built}} ->
          create(conn, Map.put(fields, :id, id), request, entries)

        project ->
          replace(conn, project, fields, entries)
      end
    end
  end

  defp replace(conn, project, fields, entries) do
    changeset = Project.changeset(project, fields)

    with :ok <-
           Errors.refuse(entries ++ Errors.from_changeset(changeset, @renames)),
         {:ok, project} <-
           Projects.update_project(
             project,
             fields,
             conn.assigns.current_resource
           ) do
      render_project(conn, project)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, @renames)}

      error ->
        error
    end
  end

  defp create(conn, fields, request, entries) do
    {member_entries, fields, changeset} =
      case members(request) do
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
             entries ++
               member_entries ++ Errors.from_changeset(changeset, @renames)
           ) do
      insert(conn, fields, notify: get_field(request, :notify))
    end
  end

  # A members list of the wrong type is already among the request's entries.
  defp members(request) do
    if Keyword.has_key?(request.errors, :members),
      do: {:error, []},
      else: resolve_members(get_field(request, :members) || [])
  end

  defp insert(conn, attrs, opts) do
    case Projects.create_project(attrs, conn.assigns.current_resource, opts) do
      {:ok, project} ->
        conn |> put_status(:created) |> render_project(project)

      # Someone else created it since the lookup. Rerun the request so the
      # caller is checked against that project.
      {:error, changeset} ->
        if Request.id_taken?(changeset),
          do: update(conn, %{"id" => attrs.id}),
          else: {:error, Errors.problem(changeset, @renames)}
    end
  end

  # Resolves each member's email to its user. Errors point at the member's
  # position in the request, which the project changeset doesn't keep.
  defp resolve_members(members) do
    changesets =
      Enum.map(members, fn member ->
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
        resolve_member(changeset, [:members, index], user_ids, acc)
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
