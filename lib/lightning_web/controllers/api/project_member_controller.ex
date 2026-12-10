defmodule LightningWeb.API.ProjectMemberController do
  @moduledoc """
  A project's members (collaborators): listing them, adding an existing user
  or changing a member's role, inviting someone without an account, and
  removing a member.

    * `GET /api/projects/:project_id/members`, paged, for anyone who may
      access the project.
    * `PUT /api/projects/:project_id/members/:user_id` adds the user (201), for
      the project's owner and admins, or changes the role of a member (200),
      for a superuser. The service account may do both. Takes `role`
      (`admin`, `editor` or `viewer`) and `notify`, which applies only when
      the user is added and defaults to `true`.
    * `POST /api/projects/:project_id/invitations` creates an account for an
      email that has none, adds it to the project and emails a link to set a
      password, for the project's owner and admins. Takes `email`,
      `first_name`, `last_name` and `role`.
    * `DELETE /api/projects/:project_id/members/:user_id` removes a member and
      revokes the project's access to their credentials, for the project's
      owner and admins.

  A member is answered as a `project_members` resource whose id is the user's.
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

  # Adding and changing a role need the same grant, so the plug checks it with
  # one of them. The action decides which applies.
  plug AuthorizeAction,
       {:project_users, :add_project_user}
       when action in [:update, :invite]

  plug AuthorizeAction,
       {:project_users, :remove_project_user}
       when action == :delete

  @assignable ~w(admin editor viewer)

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def index(conn, params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             project_param(conn),
             {:project_users, :access_project}
           ) do
      page = Projects.paginate_project_users(project.id, Filters.page(params))
      render(conn, :index, page: page, project: project, conn: conn)
    end
  end

  @doc """
  Adds the user to the project, or changes a member's role.

  Permission comes first: a caller who may neither add members nor change
  roles gets 403 before the user id is read. Then the user id (400, 404), then
  which of the two applies, then the body (422), then the seat limit (402).
  """
  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project, may} <- adding_or_changing(scope, project_param(conn)),
         {:ok, user_id} <- Request.id(Request.param(conn, "user_id")),
         {:ok, user} <- fetch_user(user_id),
         {:ok, body} <- read_member_body(conn) do
      case Projects.fetch_project_member(project.id, user.id) do
        {:ok, project_user} ->
          change_role(conn, project_user, body, may)

        {:error, :not_found} ->
          add(conn, project, user, body, may)
      end
    end
  end

  @doc """
  Creates an account for someone new and adds them to the project.
  """
  @spec invite(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def invite(conn, _params) do
    with {:ok, project} <-
           Target.project(
             conn.assigns.scope,
             project_param(conn),
             {:project_users, :add_project_user}
           ),
         {:ok, entries} <-
           Request.check(conn, nil, [:email, :first_name, :last_name, :role]),
         changeset = invitation_changeset(conn.body_params),
         :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
         :ok <- ProjectLimiter.request_new_user(project.id, 1) do
      invitee = apply_changes(changeset)

      case Projects.invite_collaborators(
             project,
             [%{invitee | role: String.to_existing_atom(invitee.role)}],
             conn.assigns.current_resource
           ) do
        {:ok, _changes} ->
          {:ok, user} = fetch_user_by_email(invitee.email)
          {:ok, member} = Projects.fetch_project_member(project.id, user.id)

          conn
          |> put_status(:created)
          |> render_member(member)

        # Someone took the email since it was checked.
        {:error, :user_registration_failed} ->
          Errors.refuse([email_taken()])
      end
    end
  end

  @doc """
  Removes a member from the project.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    actor = conn.assigns.current_resource

    with {:ok, project_user} <-
           Target.in_project(
             conn.assigns.scope,
             project_param(conn),
             {:project_users, :remove_project_user},
             Request.param(conn, "user_id"),
             &Projects.fetch_project_member/2
           ),
         :ok <- removable(project_user, actor),
         :ok <- Projects.remove_project_user(project_user, actor) do
      send_resp(conn, :no_content, "")
    end
  end

  defp project_param(conn), do: Request.param(conn, "project_id")

  # Which of adding and changing roles the caller may do here, refusing a
  # caller who may do neither as the first refusal answers.
  defp adding_or_changing(scope, project_param) do
    add = permitted(scope, project_param, :add_project_user)
    change = permitted(scope, project_param, :change_project_user_role)

    case {add, change} do
      {{:ok, project}, _} ->
        {:ok, project, %{add: true, change: match?({:ok, _}, change)}}

      {_, {:ok, project}} ->
        {:ok, project, %{add: false, change: true}}

      # Neither: the refusal that says more wins, so a caller whom the
      # change rule admits still hears 404 or 409 for the project.
      {{:error, add_reason} = refused, {:error, change_reason} = other} ->
        if add_reason in [:no_standing, :forbidden] and
             change_reason not in [:no_standing, :forbidden],
           do: other,
           else: refused
    end
  end

  defp permitted(scope, project_param, action),
    do: Target.project(scope, project_param, {:project_users, action})

  defp fetch_user(user_id) do
    case Accounts.get_user(user_id) do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  defp fetch_user_by_email(email) do
    case Accounts.get_user_by_email(email) do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  defp read_member_body(conn) do
    with {:ok, entries} <- Request.check(conn, nil, [:role, :notify]) do
      changeset =
        {%{notify: true}, %{role: :string, notify: :boolean}}
        |> cast(conn.body_params, [:role, :notify])
        |> validate_required([:role, :notify])
        |> validate_role()

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)) do
        {:ok, apply_changes(changeset)}
      end
    end
  end

  defp change_role(_conn, _project_user, _body, %{change: false}),
    do: {:error, :forbidden}

  defp change_role(conn, project_user, body, _may) do
    case Projects.change_project_user_role(
           project_user,
           body.role,
           conn.assigns.current_resource
         ) do
      {:ok, member} ->
        render_member(conn, member)

      {:error, :one_owner} ->
        Errors.refuse([one_owner_role()])

      {:error, reason} when reason in [:concurrent_edit, :not_found] ->
        {:error, :concurrent_edit}

      {:error, _changeset} = error ->
        error
    end
  end

  defp add(_conn, _project, _user, _body, %{add: false}),
    do: {:error, :forbidden}

  defp add(conn, project, user, body, _may) do
    with :ok <- ProjectLimiter.request_new_user(project.id, 1),
         {:ok, _project_users} <-
           Projects.add_project_users(
             project,
             [%{user_id: user.id, role: String.to_existing_atom(body.role)}],
             conn.assigns.current_resource,
             body.notify
           ),
         {:ok, member} <- Projects.fetch_project_member(project.id, user.id) do
      conn |> put_status(:created) |> render_member(member)
    end
  end

  defp removable(project_user, actor) do
    case Projects.check_removable(project_user, actor) do
      :ok ->
        :ok

      {:error, :one_owner} ->
        Errors.refuse([
          Errors.entry(
            {:path, "user_id"},
            {"is the project's owner, who can't be removed", code: :one_owner}
          )
        ])

      {:error, :not_allowed} ->
        Errors.refuse([
          Errors.entry(
            {:path, "user_id"},
            {"can't be removed by you from this project", code: :not_allowed}
          )
        ])
    end
  end

  defp invitation_changeset(params) do
    types = %{
      email: :string,
      first_name: :string,
      last_name: :string,
      role: :string
    }

    {%{}, types}
    |> cast(params, Map.keys(types))
    |> validate_required(Map.keys(types))
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_role()
    |> validate_email_free()
  end

  defp validate_email_free(changeset) do
    validate_change(changeset, :email, fn :email, email ->
      case Accounts.get_user_by_email(email) do
        nil -> []
        _user -> [email: {"has already been taken", code: :taken}]
      end
    end)
  end

  defp email_taken,
    do: Errors.entry([:email], {"has already been taken", code: :taken})

  defp validate_role(changeset) do
    changeset
    |> validate_change(:role, fn :role, role ->
      cond do
        role == "owner" ->
          [role: {"can't be owner: a project has exactly one", code: :one_owner}]

        role in @assignable ->
          []

        true ->
          [
            role:
              {"must be one of admin, editor or viewer", validation: :inclusion}
          ]
      end
    end)
  end

  defp one_owner_role,
    do:
      Errors.entry(
        [:role],
        {"can't change the owner's role: a project has exactly one owner",
         code: :one_owner}
      )

  defp render_member(conn, member),
    do: render(conn, :show, member: member, conn: conn)
end
