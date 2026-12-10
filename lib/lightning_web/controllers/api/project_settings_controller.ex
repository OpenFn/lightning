defmodule LightningWeb.API.ProjectSettingsController do
  @moduledoc """
  The routes that change one group of a project's settings, each with its own
  rule, and the routes that delete and copy a project.

    * `PUT /api/projects/:id/data_retention` - `retention_policy`,
      `history_retention_period` and `dataclip_retention_period`. Owners and
      admins (`:edit_data_retention`).
    * `PUT /api/projects/:id/mfa_requirement` - `requires_mfa`. Owners and
      admins (`:edit_project`). Refused on a sandbox, which copies the setting
      from the project it was created from.
    * `PUT /api/projects/:id/support_access` - `allow_support_access`. Owners
      and admins (`:edit_project`). A sandbox keeps its own.
    * `PUT /api/projects/:project_id/members/:user_id/notifications` -
      `failure_alert` and `digest`. Only the member themself.
    * `DELETE /api/projects/:id` - schedules the project's deletion. Owners
      (`:delete_project`); for a sandbox, whoever
      `Lightning.Policies.Sandboxes` lets delete it.
    * `POST /api/projects/:id/copies` - copies the project's workflows into a
      new project the caller owns. Owners (`:delete_project`'s owner rule).

  Every write reads its body with `LightningWeb.API.Request.document/3`, so any
  key a route doesn't accept is a 422 `unknown_key` entry, and every refusal
  is left to `LightningWeb.API.FallbackController`.
  """
  use LightningWeb, :controller

  import Ecto.Changeset

  alias Lightning.Accounts.User
  alias Lightning.Extensions.UsageLimiting.Action
  alias Lightning.Extensions.UsageLimiting.Context
  alias Lightning.Projects
  alias Lightning.Projects.Project
  alias Lightning.Projects.ProjectUser
  alias Lightning.Projects.Sandboxes
  alias Lightning.Services.UsageLimiter
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug :put_view, json: LightningWeb.API.ProjectSettingsJSON

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :edit_data_retention}
       when action == :data_retention

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :edit_project}
       when action in [:mfa_requirement, :support_access]

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :edit_failure_alerts}
       when action == :notifications

  plug LightningWeb.Plugs.AuthorizeAction,
       {:project_users, :delete_project}
       when action in [:delete, :copy]

  @retention_fields [
    :retention_policy,
    :history_retention_period,
    :dataclip_retention_period
  ]

  @doc """
  Replaces the project's three retention settings together. A period left
  out, or `null`, is no period: history is kept, and step inputs and outputs
  follow the policy. `erase_all` keeps no input or output data, so it clears
  `dataclip_retention_period`.
  """
  def data_retention(conn, _params) do
    with {:ok, project} <- target(conn, "id", :edit_data_retention),
         {:ok, body} <-
           Request.document(conn, "projects", attributes: @retention_fields) do
      attrs =
        Map.new(@retention_fields, fn field ->
          {field, Map.get(body.attributes, Atom.to_string(field))}
        end)

      attrs =
        if attrs.retention_policy == "erase_all",
          do: %{attrs | dataclip_retention_period: nil},
          else: attrs

      changeset =
        project
        |> Project.changeset(attrs)
        |> validate_required_key(body.attributes, :retention_policy)

      with :ok <-
             Errors.refuse(
               body.entries ++
                 Errors.from_changeset(changeset, %{},
                   under: body.attributes_under
                 )
             ) do
        update(conn, project, attrs, body)
      end
    end
  end

  @doc """
  Turns the project's MFA requirement on or off. Members without MFA are then
  refused on every route of the project, through `Lightning.Scope`.
  """
  def mfa_requirement(conn, _params) do
    with {:ok, project} <- target(conn, "id", :edit_project),
         {:ok, body} <-
           Request.document(conn, "projects", attributes: [:requires_mfa]),
         {:ok, attrs} <- boolean_flag(body, :requires_mfa),
         :ok <- refuse_in_sandbox(project, body, :requires_mfa),
         :ok <- limit_mfa(project, attrs) do
      update(conn, project, attrs, body)
    end
  end

  @doc """
  Allows or denies the instance's support users access to the project. A
  sandbox holds its own setting.
  """
  def support_access(conn, _params) do
    with {:ok, project} <- target(conn, "id", :edit_project),
         {:ok, body} <-
           Request.document(conn, "projects",
             attributes: [:allow_support_access]
           ),
         {:ok, attrs} <- boolean_flag(body, :allow_support_access) do
      update(conn, project, attrs, body)
    end
  end

  @doc """
  Sets the caller's own failure alert and digest for the project. Anyone
  else's row is refused with 403, whatever the caller's role.
  """
  def notifications(conn, _params) do
    scope = conn.assigns.scope

    with :ok <- person(scope.actor),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_failure_alerts}
           ),
         {:ok, project_user} <- own_membership(scope, project, conn),
         {:ok, body} <-
           Request.document(conn, "project-memberships",
             attributes: [:failure_alert, :digest]
           ) do
      changeset =
        {%{}, %{failure_alert: :boolean, digest: ProjectUser.DigestEnum}}
        |> cast(body.attributes, [:failure_alert, :digest])
        |> validate_required([:failure_alert, :digest])

      with :ok <-
             Errors.refuse(
               body.entries ++
                 Errors.from_changeset(changeset, %{},
                   under: body.attributes_under
                 )
             ),
           {:ok, project_user} <-
             Projects.set_notification_prefs(
               project_user,
               apply_changes(changeset)
             ) do
        render(conn, "member.json",
          project_user: Lightning.Repo.preload(project_user, :user),
          conn: conn
        )
      end
    end
  end

  @doc """
  Schedules the project's deletion: its members lose access and its triggers
  stop at once, and every member is emailed. A sandbox's deletion is
  immediate and takes its own sandboxes with it.
  """
  def delete(conn, _params) do
    scope = conn.assigns.scope
    param = Request.param(conn, "id")

    with {:ok, project} <-
           Target.project(scope, param, {:project_users, :access_project}),
         {:ok, _project} <- schedule_deletion(scope, project) do
      send_resp(conn, :no_content, "")
    end
  end

  @doc """
  Copies the project into a new one the caller owns: its workflows, with every
  trigger disabled, and its collections, empty. Credentials, members other
  than the caller, history and settings other than the description are not
  copied.

  Takes `name` (required) and an optional `id` for the new project. Answers
  201 with the new project.
  """
  def copy(conn, _params) do
    %{actor: actor} = scope = conn.assigns.scope

    with :ok <- person(actor),
         {:ok, project} <-
           Target.project(
             scope,
             Request.param(conn, "id"),
             {:project_users, :delete_project}
           ),
         {:ok, body} <-
           Request.document(conn, "projects", attributes: [:name, :id]) do
      changeset =
        {%{}, %{name: :string, id: Ecto.UUID}}
        |> cast(body.attributes, [:name, :id])
        |> validate_required([:name])

      with :ok <-
             Errors.refuse(
               body.entries ++
                 Errors.from_changeset(changeset, %{},
                   under: body.attributes_under
                 )
             ) do
        case Projects.copy_project(project, actor, apply_changes(changeset)) do
          {:ok, copy} ->
            conn
            |> put_status(:created)
            |> put_resp_header("location", ~p"/api/projects/#{copy}")
            |> render_project(copy)

          {:error, %Ecto.Changeset{} = changeset} ->
            {:error,
             Errors.problem(changeset, %{}, under: body.attributes_under)}

          error ->
            error
        end
      end
    end
  end

  defp person(%User{}), do: :ok
  defp person(_service_account), do: {:error, :forbidden}

  defp target(conn, name, action) do
    Target.project(
      conn.assigns.scope,
      Request.param(conn, name),
      {:project_users, action}
    )
  end

  defp update(conn, project, attrs, body) do
    case Projects.update_project(project, attrs, conn.assigns.current_resource) do
      {:ok, project} ->
        render_project(conn, project)

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, Errors.problem(changeset, %{}, under: body.attributes_under)}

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

  defp validate_required_key(changeset, attributes, field) do
    if Map.has_key?(attributes, Atom.to_string(field)),
      do: validate_required(changeset, [field]),
      else: add_error(changeset, field, "can't be blank", validation: :required)
  end

  defp boolean_flag(body, field) do
    changeset =
      {%{}, %{field => :boolean}}
      |> cast(body.attributes, [field])
      |> validate_required([field])

    with :ok <-
           Errors.refuse(
             body.entries ++
               Errors.from_changeset(changeset, %{},
                 under: body.attributes_under
               )
           ),
         do: {:ok, %{field => get_field(changeset, field)}}
  end

  defp refuse_in_sandbox(%Project{parent_id: nil}, _body, _field), do: :ok

  defp refuse_in_sandbox(_sandbox, body, field) do
    Errors.refuse([
      Errors.entry(
        body.attributes_under ++ [field],
        {"can't be changed in a sandbox", code: :not_allowed}
      )
    ])
  end

  # Only turning the requirement on needs the plan to include it.
  defp limit_mfa(project, %{requires_mfa: true}) do
    case UsageLimiter.limit_action(
           %Action{type: :require_mfa},
           %Context{project_id: project.id}
         ) do
      :ok -> :ok
      {:error, _reason, _message} -> {:error, :exceeds_limit}
    end
  end

  defp limit_mfa(_project, _attrs), do: :ok

  # A malformed user id is 400 to a member, who may act on the project. Any
  # id but the caller's own is refused, whether or not it names a member.
  defp own_membership(scope, project, conn) do
    with {:ok, id} <- Request.id(Request.param(conn, "user_id")) do
      with %User{id: ^id} = user <- scope.actor,
           %ProjectUser{} = project_user <-
             Projects.get_project_user(project, user) do
        {:ok, project_user}
      else
        _ -> {:error, :forbidden}
      end
    end
  end

  # A sandbox's own rule (its admins, and the owners and admins of the project
  # at the top of its tree) decides, and only a person may delete one.
  defp schedule_deletion(scope, %Project{parent_id: parent} = sandbox)
       when not is_nil(parent) do
    with %User{} = actor <- scope.actor,
         {:ok, sandbox} <- Sandboxes.schedule_sandbox_deletion(sandbox, actor) do
      {:ok, sandbox}
    else
      {:error, :unauthorized} -> {:error, :forbidden}
      {:error, _reason} = error -> error
      _service_account -> {:error, :forbidden}
    end
  end

  defp schedule_deletion(scope, project) do
    with {:ok, project} <-
           Target.project(scope, project, {:project_users, :delete_project}) do
      Projects.schedule_project_deletion(project)
    end
  end
end
