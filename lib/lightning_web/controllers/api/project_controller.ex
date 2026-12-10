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
       {:project_users, :copy_project}
       when action == :copy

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
  Deletes a project; only its owner may. Only `/api/v3` routes to it.

  A main project is scheduled for deletion: collaborators lose access and its
  triggers stop at once, every collaborator is emailed, and it answers 202
  with the project. A sandbox is deleted at once, with its own sandboxes, and
  answers 204. A project already scheduled answers 409
  `scheduled_for_deletion`.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "id"),
             {:project_users, :delete_project}
           ),
         {:ok, result} <- Projects.delete_from_settings(project) do
      case result do
        :deleted ->
          send_resp(conn, :no_content, "")

        %Project{} = scheduled ->
          conn
          |> put_status(:accepted)
          |> render("scheduled.json",
            project: Projects.get_project_with_users!(scheduled.id),
            conn: conn
          )
      end
    end
  end

  @doc """
  Copies a project into a new one the caller owns; only the owner of the
  original may, and only a person. Only `/api/v3` routes to it.

  The body is an optional `projects` resource document whose attributes name
  the copy (`name`, by default the original's with "-copy") and describe it
  (`description`, by default the original's). Workflows come across with every
  trigger disabled; credentials, collections and channels don't. Answers 201
  with the new project, and its URL in `location`.
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    with :ok <- refuse_service_account(conn),
         {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :copy_project}
           ),
         {:ok, body} <- copy_body(conn),
         attrs =
           Map.merge(
             %{
               "name" => project.name <> "-copy",
               "description" => project.description
             },
             body.attributes
           ),
         changeset = Project.changeset(%Project{}, attrs),
         :ok <-
           Errors.refuse(
             body.entries ++ from_changeset(changeset, body.attributes_under)
           ),
         document =
           project
           |> Lightning.Projects.Provisioner.preload_dependencies()
           |> LightningWeb.API.ProvisioningJSON.as_json(),
         {:ok, copy} <-
           Projects.copy_project(document, conn.assigns.current_resource, attrs) do
      conn
      |> put_status(:created)
      |> put_resp_header("location", ~p"/api/v3/projects/#{copy}")
      |> render_project(copy)
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, problem(changeset, [:data, :attributes])}

      error ->
        error
    end
  end

  defp refuse_service_account(%{assigns: %{current_resource: %Accounts.User{}}}),
    do: :ok

  defp refuse_service_account(_conn), do: {:error, :forbidden}

  # The body is optional: with none, the copy takes the original's names.
  defp copy_body(%{body_params: params}) when params == %{} do
    {:ok,
     %Request.Body{
       attributes: %{},
       meta: %{},
       attributes_under: [:data, :attributes],
       meta_under: [:meta],
       entries: []
     }}
  end

  defp copy_body(conn),
    do: Request.document(conn, "projects", attributes: [:name, :description])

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
