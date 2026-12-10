defmodule LightningWeb.API.ProjectSettingsController do
  @moduledoc """
  A project's settings, its deletion, copying it, and each member's own
  notification preferences.

  Each setting has its own `PUT` route taking a flat JSON object, as
  `PUT /api/projects/:id` does, and answers 200 with the project in the shape
  `GET /api/projects/:id` gives:

    * `PUT /api/projects/:id/data_retention`: `retention_policy`,
      `history_retention_period` and `dataclip_retention_period`. Owners and
      admins.
    * `PUT /api/projects/:id/mfa_requirement`: `requires_mfa`. Owners and
      admins, never on a sandbox, which follows the project it was made from.
    * `PUT /api/projects/:id/support_access`: `allow_support_access`. Owners
      and admins. A sandbox holds its own.

  `DELETE /api/projects/:id` schedules a root project for deletion (owners),
  and deletes a sandbox and its own sandboxes at once (the sandbox's owners and
  admins, and the owners and admins of its root project).

  `POST /api/projects/:id/copies` copies the project into a new one the caller
  owns (owners only).

  `PUT /api/projects/:project_id/members/:user_id/notifications` sets a
  member's own `failure_alert` and `digest`. Only the member themself may.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Extensions.UsageLimiting.Action
  alias Lightning.Extensions.UsageLimiting.Context
  alias Lightning.Policies.Permissions
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectLimiter
  alias Lightning.Projects.Sandboxes
  alias Lightning.Scope
  alias Lightning.Services.UsageLimiter
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug :put_view, json: LightningWeb.API.ProjectSettingsJSON

  plug AuthorizeAction,
       {:project_users, :edit_data_retention}
       when action == :data_retention

  plug AuthorizeAction,
       {:project_users, :edit_project}
       when action in [:mfa_requirement, :support_access]

  plug AuthorizeAction,
       {:project_users, :delete_project} when action == :delete

  plug AuthorizeAction,
       {:project_users, :copy_project} when action == :copy

  plug AuthorizeAction,
       {:project_users, :edit_failure_alerts} when action == :notifications

  @retention_fields [
    :retention_policy,
    :history_retention_period,
    :dataclip_retention_period
  ]

  @doc """
  Sets which step inputs and outputs are saved and for how long history and
  data are kept. A field left out is set to `null`, so the body replaces all
  three.
  """
  @spec data_retention(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def data_retention(conn, _params) do
    with {:ok, project} <-
           target(conn, "id", {:project_users, :edit_data_retention}),
         {:ok, entries} <- Request.check(conn, nil, @retention_fields) do
      attrs =
        Map.new(@retention_fields, &{&1, conn.body_params[Atom.to_string(&1)]})

      allowed = ProjectLimiter.get_data_retention_periods(project.id)

      changeset =
        project
        |> Project.changeset(attrs)
        |> validate_required([:retention_policy])
        |> validate_inclusion(:history_retention_period, allowed)
        |> validate_inclusion(:dataclip_retention_period, allowed)

      # The plan's periods and the fixed list can refuse the same value, and
      # the client hears it once.
      entries = Enum.uniq(entries ++ Errors.from_changeset(changeset))

      with :ok <- Errors.refuse(entries) do
        update(conn, project, attrs)
      end
    end
  end

  @doc """
  Turns the project's MFA requirement on or off. Turning it on asks the plan
  first.
  """
  @spec mfa_requirement(Plug.Conn.t(), map()) ::
          Plug.Conn.t() | {:error, term()}
  def mfa_requirement(conn, _params) do
    with {:ok, project} <- target(conn, "id", {:project_users, :edit_project}),
         {:ok, attrs} <- read_flag(conn, :requires_mfa, sandbox?: project),
         :ok <- limit_mfa(project, attrs.requires_mfa) do
      update(conn, project, attrs)
    end
  end

  @doc """
  Allows or denies the instance's support users access to the project.
  """
  @spec support_access(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def support_access(conn, _params) do
    with {:ok, project} <- target(conn, "id", {:project_users, :edit_project}),
         {:ok, attrs} <- read_flag(conn, :allow_support_access, []) do
      update(conn, project, attrs)
    end
  end

  @doc """
  Schedules a root project for deletion, or deletes a sandbox and its own
  sandboxes at once. Answers 204.
  """
  @spec delete(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def delete(conn, _params) do
    scope = conn.assigns.scope
    param = Request.param(conn, "id")

    case Target.project(scope, param, {:project_users, :delete_project}) do
      {:ok, %Project{parent_id: nil} = project} ->
        schedule_deletion(conn, project)

      # Deleting a sandbox needs a person: `Sandboxes.delete_sandbox/2` takes
      # no service account yet.
      {:ok, _sandbox} when not is_struct(scope.actor, User) ->
        {:error, :forbidden}

      {:ok, sandbox} ->
        delete_sandbox(conn, sandbox)

      {:error, reason} when reason in [:forbidden, :no_standing] ->
        # A sandbox's admins and its root's owners and admins may delete it
        # too, which the sandboxes policy decides for a person.
        with {:ok, sandbox} <- sandbox_for_admin(scope, param),
             do: delete_sandbox(conn, sandbox)

      refused ->
        refused
    end
  end

  @doc """
  Copies the project into a new root project the caller owns. Takes `name`,
  required, and optional `id` and `description`. Answers 201 with the new
  project and its URL in `location`.
  """
  @spec copy(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def copy(conn, _params) do
    with {:ok, project} <- target(conn, "id", {:project_users, :copy_project}),
         {:ok, entries} <- Request.check(conn, nil, [:id, :name, :description]) do
      body = conn.body_params

      changeset =
        {%{}, %{id: Ecto.UUID, name: :string, description: :string}}
        |> cast(body, [:id, :name, :description])
        |> validate_required([:name])
        |> validate_length(:description, max: 240)
        |> validate_format(:name, ~r/^[a-z\-\d]+$/)

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
           {:ok, copy} <-
             Projects.copy_project(
               project,
               conn.assigns.current_resource,
               Map.take(body, ["id", "name", "description"])
             ) do
        conn
        |> put_status(:created)
        |> put_resp_header("location", ~p"/api/projects/#{copy}")
        |> render_project(copy)
      else
        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, Errors.problem(changeset)}

        error ->
          error
      end
    end
  end

  @doc """
  Sets a member's own `failure_alert` and `digest` for the project. Anyone
  else, whatever their role, is refused.
  """
  @spec notifications(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def notifications(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, project} <-
           target(conn, "project_id", {:project_users, :access_project}),
         {:ok, user_id} <- Request.id(Request.param(conn, "user_id")),
         {:ok, member} <- member_of(project, user_id),
         {:ok, project_scope} <- Scope.fetch(scope, project),
         :ok <- permit_self(project_scope, member),
         {:ok, entries} <-
           Request.check(conn, nil, [:failure_alert, :digest]) do
      changeset = Projects.change_notification_prefs(member, conn.body_params)

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
           {:ok, member} <-
             Projects.set_notification_prefs(member, conn.body_params) do
        render(conn, "member.json",
          project: project,
          member: member,
          conn: conn
        )
      end
    end
  end

  defp member_of(project, user_id) do
    Projects.get_member(project.id, user_id)
  end

  defp permit_self(scope, member) do
    with :ok <-
           Permissions.permit(
             :project_users,
             :edit_failure_alerts,
             scope,
             member
           ) do
      Permissions.permit(:project_users, :edit_digest_alerts, scope, member)
    end
  end

  defp target(conn, name, permission),
    do: Target.project(conn.assigns.scope, Request.param(conn, name), permission)

  # Reads a body of one required boolean. `sandbox?: project` refuses it on a
  # sandbox, whose value follows the project it was made from.
  defp read_flag(conn, field, opts) do
    with {:ok, entries} <- Request.check(conn, nil, [field]) do
      changeset =
        {%{}, %{field => :boolean}}
        |> cast(conn.body_params, [field])
        |> validate_required([field])
        |> refuse_on_sandbox(field, Keyword.get(opts, :sandbox?))

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(changeset)),
           do: {:ok, %{field => get_field(changeset, field)}}
    end
  end

  defp refuse_on_sandbox(changeset, field, %Project{parent_id: parent_id})
       when not is_nil(parent_id),
       do:
         add_error(
           changeset,
           field,
           "can't be set on a sandbox, which follows the project it was made from",
           code: :not_allowed
         )

  defp refuse_on_sandbox(changeset, _field, _project), do: changeset

  defp limit_mfa(project, true) do
    UsageLimiter.limit_action(
      %Action{type: :require_mfa},
      %Context{project_id: project.id}
    )
  end

  defp limit_mfa(_project, _off), do: :ok

  defp update(conn, project, attrs) do
    case Projects.update_project(project, attrs, conn.assigns.current_resource) do
      {:ok, project} ->
        render_project(conn, project)

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset)}

      error ->
        error
    end
  end

  defp schedule_deletion(conn, project) do
    case Projects.schedule_project_deletion(
           project,
           conn.assigns.current_resource
         ) do
      {:ok, _project} ->
        send_resp(conn, :no_content, "")

      {:error, :concurrent_edit} = lost ->
        lost

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset)}
    end
  end

  defp delete_sandbox(conn, sandbox) do
    case Sandboxes.delete_sandbox(sandbox, conn.assigns.current_resource) do
      {:ok, _sandbox} ->
        send_resp(conn, :no_content, "")

      {:error, :unauthorized} ->
        {:error, :forbidden}

      {:error, :not_found} ->
        {:error, :concurrent_edit}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset)}
    end
  end

  # The sandbox the id names, when the caller is a person the sandboxes policy
  # lets delete it. Anyone else is refused as the project rule refused them.
  defp sandbox_for_admin(%Scope{actor: %User{} = user} = scope, {_location, id}) do
    with {:ok, %Scope{project: %Project{parent_id: parent_id} = sandbox}}
         when not is_nil(parent_id) <- Scope.fetch(scope, id),
         true <- Permissions.can?(:sandboxes, :delete_sandbox, user, sandbox) do
      {:ok, sandbox}
    else
      _refused -> {:error, :forbidden}
    end
  end

  defp sandbox_for_admin(_scope, _param), do: {:error, :forbidden}

  defp render_project(conn, project) do
    render(conn, "show.json",
      project: Projects.get_project_with_users!(project.id),
      conn: conn
    )
  end
end
