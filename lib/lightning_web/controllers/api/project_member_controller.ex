defmodule LightningWeb.API.ProjectMemberController do
  @moduledoc """
  A project's members (collaborators) and invitations.

    * `GET /api/projects/:project_id/members` lists the members, paged, sorted
      by first name. Any member may.
    * `PUT /api/projects/:project_id/members/:user_id` adds an existing user
      (owners and admins) or changes a member's role (superusers and the
      service account). Takes `role` (`admin`, `editor` or `viewer`) and
      `notify` (default `true`, applied only when adding). Answers 201 when it
      adds and 200 when it changes or nothing changes.
    * `DELETE /api/projects/:project_id/members/:user_id` removes a member
      (owners and admins) and unlinks their credentials from the project.
      Answers 204.
    * `POST /api/projects/:project_id/invitations` creates an account for
      someone new, adds them, and emails them a link to set a password
      (owners and admins). Takes `email`, `first_name`, `last_name` and
      `role`. Answers 201 with the member.

  A member's `id` is their user id. Every route takes a personal access token,
  or a service account token with `projects:write`.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectLimiter
  alias Lightning.Projects.ProjectUser
  alias Lightning.Projects.Sandboxes
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Filters
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction,
       {:project_users, :access_project}
       when action == :index

  plug AuthorizeAction,
       {:project_users, :add_project_user}
       when action in [:update, :invite]

  plug AuthorizeAction,
       {:project_users, :remove_project_user}
       when action == :delete

  @roles ~w(admin editor viewer)
  @one_owner {"a project has exactly one owner, and this doesn't transfer it",
              code: :one_owner}

  @doc "Lists the project's members, paged."
  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page = Projects.paginate_project_users(project.id, Filters.page(params))
      render(conn, :index, page: page, project: project, conn: conn)
    end
  end

  @doc """
  Adds the user to the project, or changes a member's role.

  Before anything is looked up, the caller must be allowed to add members or
  to change roles in the project. Which one counts is decided once the
  membership is found: adding needs `:add_project_user`, changing needs
  `:change_project_user_role`.
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project, may} <- project_for_put(scope, conn),
         {:ok, user_id} <- Request.id(Request.param(conn, "user_id")),
         {:ok, user} <- fetch_user(user_id),
         membership = Projects.get_project_user_by_user_id(project.id, user.id),
         :ok <- may_put(may, membership),
         {:ok, body} <-
           Request.document(conn, "project_members",
             attributes: [:role],
             meta: [:notify]
           ),
         {:ok, %{role: role, notify: notify}} <-
           read_put_body(body, membership) do
      put_member(conn, project, user, membership, role, notify)
    end
  end

  defp project_for_put(scope, conn) do
    param = Request.param(conn, "project_id")

    add = Target.project(scope, param, {:project_users, :add_project_user})

    change =
      Target.project(scope, param, {:project_users, :change_project_user_role})

    case {add, change} do
      {{:ok, project}, {:ok, _}} -> {:ok, project, [:add, :change]}
      {{:ok, project}, _} -> {:ok, project, [:add]}
      {_, {:ok, project}} -> {:ok, project, [:change]}
      # A 409 or 400 that one permission reached beats a plain refusal.
      {{:error, :forbidden}, refused} -> refused
      {{:error, :no_standing}, refused} -> refused
      {refused, _} -> refused
    end
  end

  defp fetch_user(user_id) do
    case Accounts.get_user(user_id) do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  defp may_put(may, nil),
    do: if(:add in may, do: :ok, else: {:error, :forbidden})

  defp may_put(may, %ProjectUser{}),
    do: if(:change in may, do: :ok, else: {:error, :forbidden})

  defp read_put_body(body, membership) do
    under = body.attributes_under

    attributes =
      {%{}, %{role: :string}}
      |> cast(body.attributes, [:role])
      |> validate_required(:role)
      |> validate_role(membership)

    meta =
      {%{notify: true}, %{notify: :boolean}}
      |> cast(body.meta, [:notify])
      |> validate_required(:notify)

    entries =
      body.entries ++
        Errors.from_changeset(attributes, %{}, under: under) ++
        Errors.from_changeset(meta, %{}, under: body.meta_under)

    with :ok <- Errors.refuse(entries) do
      {:ok,
       %{
         role: String.to_existing_atom(get_field(attributes, :role)),
         notify: get_field(meta, :notify)
       }}
    end
  end

  defp validate_role(changeset, membership) do
    validate_change(changeset, :role, fn :role, role ->
      cond do
        role == "owner" -> [role: @one_owner]
        match?(%ProjectUser{role: :owner}, membership) -> [role: @one_owner]
        role in @roles -> []
        true -> [role: {"is invalid", validation: :inclusion}]
      end
    end)
  end

  defp put_member(conn, project, user, nil, role, notify) do
    with :ok <- ProjectLimiter.request_new_user(project.id, 1),
         {:ok, _members} <-
           Projects.add_project_users(
             project,
             [%{user_id: user.id, role: role}],
             conn.assigns.current_resource,
             notify
           ) do
      conn
      |> put_status(:created)
      |> render_member(project, user.id)
    end
  end

  defp put_member(conn, project, _user, membership, role, _notify) do
    with {:ok, member} <-
           Projects.change_project_user_role(
             membership,
             role,
             conn.assigns.current_resource
           ) do
      render(conn, :show, member: member, project: project, conn: conn)
    end
  end

  @doc """
  Creates an account for someone new, adds them to the project and emails
  them a link to set their password.
  """
  @spec invite(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def invite(conn, _params) do
    fields = [:email, :first_name, :last_name, :role]

    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :add_project_user}
           ),
         {:ok, body} <-
           Request.document(conn, "invitations", attributes: fields),
         changeset = invitation_changeset(body.attributes),
         :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ),
         :ok <- ProjectLimiter.request_new_user(project.id, 1) do
      invitation = apply_changes(changeset)

      collaborator = %{
        invitation
        | role: String.to_existing_atom(invitation.role)
      }

      case Projects.invite_collaborators(
             project,
             [collaborator],
             conn.assigns.current_resource
           ) do
        {:ok, _changes} ->
          user = Accounts.get_user_by_email(invitation.email)

          conn
          |> put_status(:created)
          |> render_member(project, user.id)

        # Someone registered the email since it was checked.
        {:error, :user_registration_failed} ->
          Errors.refuse([
            Errors.entry(body.attributes_under ++ [:email], taken())
          ])
      end
    end
  end

  defp invitation_changeset(attributes) do
    types = %{
      email: :string,
      first_name: :string,
      last_name: :string,
      role: :string
    }

    {%{}, types}
    |> cast(attributes, Map.keys(types))
    |> validate_required(Map.keys(types))
    |> update_change(:email, &String.downcase(String.trim(&1)))
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_length(:email, max: 160)
    |> validate_change(:role, fn :role, role ->
      cond do
        role == "owner" -> [role: @one_owner]
        role in @roles -> []
        true -> [role: {"is invalid", validation: :inclusion}]
      end
    end)
    |> validate_change(:email, fn :email, email ->
      if Accounts.get_user_by_email(email), do: [email: taken()], else: []
    end)
  end

  defp taken, do: {"has already been taken", validation: :unsafe_unique}

  @doc """
  Removes a member from the project and unlinks the credentials they own
  from it.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, membership} <-
           Target.in_project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :remove_project_user},
             Request.param(conn, "user_id"),
             &fetch_membership/2
           ),
         :ok <- removable(membership, scope.actor),
         {:ok, _removed} <-
           Projects.remove_project_user(
             membership,
             conn.assigns.current_resource
           ) do
      send_resp(conn, :no_content, "")
    end
  end

  defp fetch_membership(project_id, user_id) do
    case Projects.get_project_user_by_user_id(project_id, user_id) do
      nil -> {:error, :not_found}
      membership -> {:ok, membership}
    end
  end

  defp removable(%ProjectUser{role: :owner}, _actor),
    do: refuse_user_id(@one_owner)

  defp removable(%ProjectUser{role: :admin, user_id: id}, %{id: id}),
    do: refuse_user_id({"an admin can't remove themself", code: :not_allowed})

  defp removable(%ProjectUser{project: project, user: user}, _actor) do
    if Project.sandbox?(project) and Sandboxes.parent_admin?(project, user),
      do:
        refuse_user_id(
          {"an admin or owner of a parent project can't be removed from its sandbox",
           code: :not_allowed}
        ),
      else: :ok
  end

  defp refuse_user_id(error),
    do: Errors.refuse([Errors.entry({:path, "user_id"}, error)])

  defp render_member(conn, project, user_id) do
    member = Projects.get_project_user_by_user_id(project.id, user_id)
    render(conn, :show, member: member, project: project, conn: conn)
  end
end
