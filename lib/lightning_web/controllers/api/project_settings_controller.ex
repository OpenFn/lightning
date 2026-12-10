defmodule LightningWeb.API.ProjectSettingsController do
  @moduledoc """
  A project's settings, each set through its own route, and the routes that
  delete or copy a whole project.

    * `PUT /api/projects/:id/data_retention` takes `retention_policy`
      (`retain_all`, `retain_with_errors` or `erase_all`),
      `history_retention_period` and `dataclip_retention_period`, in days or
      `null`. Owners and admins (`:edit_data_retention`).
    * `PUT /api/projects/:id/mfa_requirement` takes `requires_mfa`. Owners and
      admins (`:edit_project`). A sandbox copies the setting from its parent
      and can't change it.
    * `PUT /api/projects/:id/support_access` takes `allow_support_access`.
      Owners and admins (`:edit_project`).
    * `PUT /api/projects/:id/concurrency` takes `concurrency`, a positive
      integer or `null` for no limit. Owners and admins
      (`:edit_run_settings`).
    * `DELETE /api/projects/:id` schedules the project for deletion. Owners
      (`:delete_project`).
    * `POST /api/projects/:id/copies` copies the project into a new one the
      caller owns, with its workflows and every trigger off. Owners
      (`:copy_project`); the service account is refused, since a copy needs a
      person to own it.

  Each settings route answers 200 with the project, its settings among its
  attributes. Any key a route doesn't take is a 422 `unknown_key` entry.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Extensions.UsageLimiting.Action
  alias Lightning.Extensions.UsageLimiting.Context
  alias Lightning.Projects
  alias Lightning.Projects.Copy
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectLimiter
  alias Lightning.Projects.Sandboxes
  alias Lightning.Services.UsageLimiter
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  @rules %{
    data_retention: {:project_users, :edit_data_retention},
    mfa_requirement: {:project_users, :edit_project},
    support_access: {:project_users, :edit_project},
    concurrency: {:project_users, :edit_run_settings},
    delete: {:project_users, :delete_project},
    copy: {:project_users, :copy_project}
  }

  plug AuthorizeAction,
       {:project_users, :edit_data_retention}
       when action == :data_retention

  plug AuthorizeAction,
       {:project_users, :edit_project}
       when action in [:mfa_requirement, :support_access]

  plug AuthorizeAction,
       {:project_users, :edit_run_settings}
       when action == :concurrency

  plug AuthorizeAction, {:project_users, :delete_project} when action == :delete
  plug AuthorizeAction, {:project_users, :copy_project} when action == :copy

  plug AuthorizeAction,
       {:project_users, :edit_failure_alerts}
       when action == :notifications

  @retention_types %{
    retention_policy:
      Ecto.ParameterizedType.init(Ecto.Enum,
        values: [:retain_all, :retain_with_errors, :erase_all]
      ),
    history_retention_period: :integer,
    dataclip_retention_period: :integer
  }

  @doc "Sets how long a project keeps its history and its step data."
  def data_retention(conn, _params) do
    keys = Map.keys(@retention_types)

    with {:ok, project} <- target(conn, :data_retention),
         {:ok, entries} <- Request.check(conn, nil, keys) do
      body =
        {%{}, @retention_types}
        |> cast(conn.body_params, keys)
        |> validate_required([:retention_policy])

      allowed = ProjectLimiter.get_data_retention_periods(project.id)

      checked =
        if body.valid?,
          do:
            project
            |> Project.changeset(retention_changes(body.changes))
            |> allowed_periods(allowed),
          else: body

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(checked)) do
        update(conn, project, retention_changes(body.changes))
      end
    end
  end

  # Every field is set, so a period left out of the body is cleared, as a PUT
  # replaces the whole setting.
  defp retention_changes(changes) do
    Map.merge(
      %{history_retention_period: nil, dataclip_retention_period: nil},
      changes
    )
  end

  defp allowed_periods(changeset, allowed) do
    Enum.reduce(
      [:history_retention_period, :dataclip_retention_period],
      changeset,
      fn field, changeset ->
        case get_change(changeset, field) do
          nil ->
            changeset

          period ->
            if period in allowed,
              do: changeset,
              else:
                add_error(changeset, field, "is not allowed by the plan",
                  code: :not_allowed
                )
        end
      end
    )
  end

  @doc "Turns a project's MFA requirement on or off."
  def mfa_requirement(conn, _params) do
    with {:ok, project} <- target(conn, :mfa_requirement),
         {:ok, changes} <-
           boolean_body(conn, :requires_mfa, &refuse_in_sandbox(&1, project)),
         :ok <- limit_mfa(project, changes.requires_mfa) do
      update(conn, project, changes)
    end
  end

  defp refuse_in_sandbox(changeset, project) do
    if Project.sandbox?(project),
      do:
        add_error(
          changeset,
          :requires_mfa,
          "is copied from the parent project and can't be changed in a sandbox",
          code: :not_allowed
        ),
      else: changeset
  end

  defp limit_mfa(_project, false), do: :ok

  defp limit_mfa(project, true),
    do:
      UsageLimiter.limit_action(
        %Action{type: :require_mfa},
        %Context{project_id: project.id}
      )

  @doc "Allows or denies the instance's support users access to a project."
  def support_access(conn, _params) do
    with {:ok, project} <- target(conn, :support_access),
         {:ok, changes} <- boolean_body(conn, :allow_support_access) do
      update(conn, project, changes)
    end
  end

  @doc "Sets how many runs a project may run at once."
  def concurrency(conn, _params) do
    with {:ok, project} <- target(conn, :concurrency),
         {:ok, entries} <- Request.check(conn, nil, [:concurrency]) do
      body =
        {%{}, %{concurrency: :integer}}
        |> cast(conn.body_params, [:concurrency])
        |> validate_key_sent(conn.body_params, "concurrency")
        |> validate_number(:concurrency, greater_than: 0)

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(body)) do
        update(conn, project, %{
          concurrency: Map.get(body.changes, :concurrency)
        })
      end
    end
  end

  @doc """
  Schedules a project for deletion. A sandbox is scheduled with its own
  sandboxes.
  """
  def delete(conn, _params) do
    with {:ok, project} <- target(conn, :delete),
         {:ok, _project} <- schedule_deletion(project, conn.assigns.scope.actor) do
      send_resp(conn, :no_content, "")
    end
  end

  defp schedule_deletion(%Project{parent_id: nil} = project, _actor),
    do: Projects.schedule_project_deletion(project)

  defp schedule_deletion(sandbox, %User{} = actor),
    do: Sandboxes.schedule_sandbox_deletion(sandbox, actor)

  defp schedule_deletion(sandbox, _service_account),
    do: Projects.schedule_project_deletion(sandbox)

  @doc """
  Copies a project into a new one the caller owns. Takes an optional `name`,
  defaulting to the source's name with `-copy` after it. Answers 201 with the
  copy and its URL in `location`.
  """
  def copy(conn, _params) do
    with :ok <- person(conn.assigns.scope),
         {:ok, project} <- target(conn, :copy),
         {:ok, entries} <- Request.check(conn, nil, [:name]) do
      name = Map.get(conn.body_params, "name", Copy.default_name(project))

      checked =
        Project.changeset(%Project{}, %{name: name})

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(checked)),
           {:ok, copy} <-
             Copy.copy_project(project, conn.assigns.scope.actor, name) do
        conn
        |> put_status(:created)
        |> put_resp_header("location", ~p"/api/projects/#{copy.id}")
        |> render_project(copy)
      end
    end
  end

  @doc """
  Sets the caller's own notifications for a project: `failure_alert`, a
  boolean, and `digest`, one of `never`, `daily`, `weekly` or `monthly`. Only
  the member themself may: a path `user_id` that isn't the caller's own,
  whether or not it names a member or is a UUID, is 403 `forbidden`, as for
  the service account, who has no membership.
  """
  def notifications(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- person(scope),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, project_user} <- own_membership(scope.actor, project, conn),
         {:ok, project_scope} <- Lightning.Scope.fetch(scope, project),
         :ok <- permit_alerts(project_scope, project_user),
         {:ok, entries} <- Request.check(conn, nil, [:failure_alert, :digest]) do
      body =
        {%{},
         %{
           failure_alert: :boolean,
           digest: Lightning.Projects.ProjectUser.DigestEnum
         }}
        |> cast(conn.body_params, [:failure_alert, :digest])
        |> validate_required([:failure_alert, :digest])

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(body)),
           {:ok, project_user} <-
             Projects.set_notification_prefs(project_user, body.changes) do
        conn
        |> put_view(LightningWeb.API.ProjectMemberJSON)
        |> render("show.json",
          project_user: %{project_user | user: scope.actor},
          project: project,
          conn: conn
        )
      end
    end
  end

  defp own_membership(%User{id: user_id} = user, project, conn) do
    with %{"user_id" => ^user_id} <- conn.path_params,
         %{} = project_user <- Projects.get_project_user(project, user) do
      {:ok, project_user}
    else
      _other -> {:error, :forbidden}
    end
  end

  defp own_membership(_not_a_person, _project, _conn), do: {:error, :forbidden}

  defp permit_alerts(project_scope, project_user) do
    with :ok <-
           Lightning.Policies.Permissions.permit(
             :project_users,
             :edit_failure_alerts,
             project_scope,
             project_user
           ) do
      Lightning.Policies.Permissions.permit(
        :project_users,
        :edit_digest_alerts,
        project_scope,
        project_user
      )
    end
  end

  # A copy needs a person to own it, and notifications belong to a person's
  # membership, so the service account is refused before any id is read.
  defp person(%{actor: %User{}}), do: :ok
  defp person(_scope), do: {:error, :forbidden}

  defp target(conn, action),
    do:
      Target.project(
        conn.assigns.scope,
        Request.param(conn, "id"),
        Map.fetch!(@rules, action)
      )

  # A body of one required boolean `field`, checked by `check` too.
  defp boolean_body(conn, field, check \\ & &1) do
    with {:ok, entries} <- Request.check(conn, nil, [field]) do
      body =
        {%{}, %{field => :boolean}}
        |> cast(conn.body_params, [field])
        |> validate_required([field])

      body = if body.valid?, do: check.(body), else: body

      with :ok <- Errors.refuse(entries ++ Errors.from_changeset(body)),
           do: {:ok, %{field => get_field(body, field)}}
    end
  end

  defp validate_key_sent(changeset, body, key) do
    if Map.has_key?(body, key),
      do: changeset,
      else:
        add_error(changeset, String.to_existing_atom(key), "can't be blank",
          validation: :required
        )
  end

  defp update(conn, project, changes) do
    case Projects.update_project(project, changes, conn.assigns.current_resource) do
      {:ok, project} ->
        render_project(conn, project)

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset)}

      error ->
        error
    end
  end

  defp render_project(conn, project) do
    render(conn, "show.json",
      project: Projects.get_project_with_users!(project.id),
      conn: conn
    )
  end
end
