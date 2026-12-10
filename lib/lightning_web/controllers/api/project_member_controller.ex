defmodule LightningWeb.API.ProjectMemberController do
  @moduledoc """
  A project's members: listing them, adding an existing user or changing a
  member's role, inviting someone without an account, and removing a member.

    * `GET /api/projects/:project_id/members` lists the members, paged and
      sorted by first name, to anyone who may access the project.
    * `PUT /api/projects/:project_id/members/:user_id` takes `role` (`admin`,
      `editor` or `viewer`) and `notify` (default `true`, only applied when the
      user is added). It adds the user (201) when they aren't a member, which a
      project's owner and admins may do, or changes a member's role (200),
      which only a superuser or the service account may do. The same role
      again is 200 and writes nothing.
    * `POST /api/projects/:project_id/invitations` takes `email`, `first_name`,
      `last_name` and `role`, creates the account, adds it, and emails a link
      to set a password (201).
    * `DELETE /api/projects/:project_id/members/:user_id` removes a member and
      revokes the project's access to credentials they own (204).

  A project always has exactly one owner, so making someone the owner, or
  changing or removing the owner, is a 422 with a `one_owner` entry.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts
  alias Lightning.Projects
  alias Lightning.Projects.ProjectLimiter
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

  @add {:project_users, :add_project_user}
  @change_role {:project_users, :change_project_user_role}
  @roles ~w(admin editor viewer)

  @one_owner {"a project has exactly one owner, and this route doesn't transfer ownership",
              code: :one_owner}

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ) do
      page = Projects.paginate_project_members(project.id, Filters.page(params))
      render(conn, :index, page: page, project: project, conn: conn)
    end
  end

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           any_permission(
             scope,
             Request.param(conn, "project_id"),
             [@add, @change_role]
           ),
         {:ok, user_id} <- Request.id(Request.param(conn, "user_id")),
         {:ok, user} <- fetch_user(user_id),
         {:ok, entries} <- Request.check(conn, nil, [:role, :notify]) do
      changeset = member_changeset(conn.body_params)

      case Projects.get_project_member(project.id, user.id) do
        {:ok, member} ->
          change_role(conn, scope, project, member, changeset, entries)

        {:error, :not_found} ->
          add(conn, scope, project, user, changeset, entries)
      end
    end
  end

  defp change_role(conn, scope, project, member, changeset, entries) do
    role = get_change(changeset, :role)

    with :ok <- permit_role_change(scope, project, member, role),
         :ok <-
           Errors.refuse(
             Enum.uniq(
               entries ++
                 from_changeset(changeset) ++ owner_entries(member, role)
             )
           ),
         {:ok, member} <-
           Projects.change_project_member_role(
             member,
             role,
             conn.assigns.current_resource
           ) do
      render(conn, :show, member: member, project: project, conn: conn)
    end
  end

  # Sending a member's own role again changes nothing, so anyone who may add
  # members hears 200. Any other role needs permission to change roles.
  defp permit_role_change(scope, project, member, role) do
    if to_string(member.role) == role do
      :ok
    else
      with {:ok, _project} <- Target.project(scope, project, @change_role),
           do: :ok
    end
  end

  defp owner_entries(%{role: :owner}, _role),
    do: [Errors.entry([:role], @one_owner)]

  defp owner_entries(_member, _role), do: []

  defp add(conn, scope, project, user, changeset, entries) do
    with {:ok, _project} <- Target.project(scope, project, @add),
         :ok <- Errors.refuse(entries ++ from_changeset(changeset)),
         :ok <- ProjectLimiter.request_new_user(project.id, 1),
         {:ok, member} <-
           Projects.add_project_member(
             project,
             user,
             get_field(changeset, :role),
             conn.assigns.current_resource,
             get_field(changeset, :notify)
           ) do
      conn
      |> put_status(:created)
      |> render(:show, member: member, project: project, conn: conn)
    end
  end

  @spec invite(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def invite(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             @add
           ),
         {:ok, entries} <-
           Request.check(conn, nil, [:email, :first_name, :last_name, :role]),
         changeset = invitation_changeset(conn.body_params),
         :ok <- Errors.refuse(entries ++ from_changeset(changeset)),
         :ok <- ProjectLimiter.request_new_user(project.id, 1),
         {:ok, member} <-
           Projects.invite_project_member(
             project,
             apply_changes(changeset),
             conn.assigns.current_resource
           ) do
      conn
      |> put_status(:created)
      |> render(:show, member: member, project: project, conn: conn)
    else
      # Another request registered the email since it was checked.
      {:error, :user_registration_failed} ->
        Errors.refuse([Errors.entry([:email], taken())])

      error ->
        error
    end
  end

  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :remove_project_user}
           ),
         {:ok, user_id} <- Request.id(Request.param(conn, "user_id")),
         {:ok, member} <- Projects.get_project_member(project.id, user_id),
         {:ok, _member} <- remove(member, conn.assigns.current_resource) do
      send_resp(conn, :no_content, "")
    end
  end

  defp remove(member, actor) do
    case Projects.remove_project_member(member, actor) do
      {:error, :owner} ->
        Errors.refuse([Errors.entry({:path, "user_id"}, @one_owner)])

      {:error, :self} ->
        Errors.refuse([
          Errors.entry(
            {:path, "user_id"},
            {"an admin can't remove themself", code: :not_allowed}
          )
        ])

      {:error, :parent_admin} ->
        Errors.refuse([
          Errors.entry(
            {:path, "user_id"},
            {"an admin or owner of the parent project can't be removed from a sandbox",
             code: :not_allowed}
          )
        ])

      result ->
        result
    end
  end

  # Tries each permission in turn, so a caller holding any of them may go on.
  # A caller holding none gets the first refusal.
  defp any_permission(scope, param, [first | rest]) do
    case Target.project(scope, param, first) do
      {:error, reason} = refused when reason in [:forbidden, :no_standing] ->
        Enum.find_value(rest, refused, fn permission ->
          case Target.project(scope, param, permission) do
            {:ok, _project} = ok -> ok
            _refused -> nil
          end
        end)

      result ->
        result
    end
  end

  defp fetch_user(user_id) do
    case Accounts.get_user(user_id) do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  defp member_changeset(body) do
    {%{notify: true}, %{role: :string, notify: :boolean}}
    |> cast(body, [:role, :notify])
    |> validate_required([:role, :notify])
    |> validate_role()
  end

  defp invitation_changeset(body) do
    types = %{
      email: :string,
      first_name: :string,
      last_name: :string,
      role: :string
    }

    {%{}, types}
    |> cast(body, Map.keys(types))
    |> validate_required(Map.keys(types))
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_length(:email, max: 160)
    |> validate_role()
    |> validate_email_free()
  end

  defp validate_role(changeset) do
    case get_change(changeset, :role) do
      "owner" ->
        add_error(changeset, :role, elem(@one_owner, 0), elem(@one_owner, 1))

      _other ->
        validate_inclusion(changeset, :role, @roles)
    end
  end

  # The entry says only that the email is taken, nothing about the account.
  defp validate_email_free(changeset) do
    with email when is_binary(email) <- get_change(changeset, :email),
         %{} <- Accounts.get_user_by_email(email) do
      {message, opts} = taken()
      add_error(changeset, :email, message, opts)
    else
      _free -> changeset
    end
  end

  defp taken, do: {"has already been taken", code: :taken}

  defp from_changeset(changeset), do: Errors.from_changeset(changeset)
end
