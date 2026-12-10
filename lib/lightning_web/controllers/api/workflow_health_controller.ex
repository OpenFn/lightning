defmodule LightningWeb.API.WorkflowHealthController do
  @moduledoc """
  Aggregate stats for the workflow health page.

  Cookie-authenticated, because the only caller is the React component the
  health LiveView mounts. This is its own trust boundary — the LiveView's
  `on_mount` guards do not protect it, since a client can request any path.
  Access to the project is re-checked here, via the same policy the rest of the
  app uses, so support users get in and a project scheduled for deletion is
  refused.

  One action per chart, so a cheap chart isn't held up by an expensive one.

  The same actions answer under `/api/v3` to a personal access token or a
  service account token with `projects:write`, as the project's other reads do.
  There the caller is `:current_resource`; on the cookie routes it is
  `:current_user`.

  `project_*` actions answer for every workflow of the project at once (the
  project's runs and errors over time); `steps` answers per job of one workflow,
  for the canvas.
  """
  use LightningWeb, :controller

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.HealthJSON

  # A token's grant is checked before anything is looked up, so a token
  # without `projects:write` hears 403 `insufficient_scope` even for a project
  # that doesn't exist. The cookie routes carry a person, who holds every
  # grant.
  plug :authorize_token

  defp authorize_token(%{assigns: %{current_resource: _}} = conn, _opts),
    do:
      LightningWeb.Plugs.AuthorizeAction.call(
        conn,
        {:project_users, :access_project}
      )

  defp authorize_token(conn, _opts), do: conn

  def outcomes(conn, params) do
    with {:ok, workflow} <- authorize(conn, params),
         {:ok, days_back} <- fetch_days(params) do
      json(conn, Workflows.Stats.outcomes(workflow, days_back))
    end
  end

  def error_signatures(conn, params) do
    with {:ok, workflow} <- authorize(conn, params),
         {:ok, days_back} <- fetch_days(params) do
      json(conn, Workflows.Stats.error_signatures(workflow, days_back))
    end
  end

  # `vary` because this is the one action whose body depends on a request
  # header, and nothing between the browser and here would guess that.
  def runs(conn, params) do
    with {:ok, workflow} <- authorize(conn, params),
         {:ok, days_back} <- fetch_days(params),
         {:ok, timezone} <- fetch_timezone(conn) do
      conn
      |> put_resp_header("vary", "x-timezone")
      |> json(Workflows.Stats.runs(workflow, days_back, timezone))
    end
  end

  def steps(conn, params) do
    with {:ok, workflow} <- authorize(conn, params),
         {:ok, days_back} <- fetch_days(params) do
      json(conn, Workflows.Stats.steps(workflow, days_back))
    end
  end

  # The workflow list's stats, the project's summary beside them. Takes no
  # `days`: the list's window is fixed at 30 days.
  def project_workflows(conn, _params) do
    with {:ok, project} <- authorize_project(conn) do
      json(conn, Workflows.Stats.workflow_list(project))
    end
  end

  def project_outcomes(conn, params) do
    with {:ok, project} <- authorize_project(conn),
         {:ok, days_back} <- fetch_days(params) do
      json(conn, Workflows.Stats.project_outcomes(project, days_back))
    end
  end

  def project_error_signatures(conn, params) do
    with {:ok, project} <- authorize_project(conn),
         {:ok, days_back} <- fetch_days(params) do
      json(conn, Workflows.Stats.project_error_signatures(project, days_back))
    end
  end

  def project_runs(conn, params) do
    with {:ok, project} <- authorize_project(conn),
         {:ok, days_back} <- fetch_days(params),
         {:ok, timezone} <- fetch_timezone(conn) do
      conn
      |> put_resp_header("vary", "x-timezone")
      |> json(Workflows.Stats.project_runs(project, days_back, timezone))
    end
  end

  # A closed set matched as strings, so there is no integer to parse.
  @days %{"1" => 1, "7" => 7, "30" => 30}
  @default_timezone "Etc/UTC"

  # CLDR's sentinel for a host clock it could not map to an IANA zone. A
  # browser sending it is telling us it does not know, which is the same thing
  # as not telling us.
  @unknown_timezone "Etc/Unknown"

  @not_allowed {"is invalid", validation: :inclusion}

  defp fetch_days(params) do
    with {:ok, %{days: days}} <-
           {%{days: "7"}, %{days: :string}}
           |> Changeset.cast(params, [:days], empty_values: [])
           |> Changeset.validate_inclusion(:days, Map.keys(@days))
           |> Changeset.apply_action(:validate)
           |> Errors.refuse_parameters(),
         do: {:ok, Map.fetch!(@days, days)}
  end

  # The reader's timezone, because nothing in Lightning records one. The only
  # place a default is chosen: a browser that sends no header, or says it does
  # not know, gets UTC; anything else that is not a zone is a 400, because the
  # browser picked it and drawing someone else's clock would hide that.
  #
  # Validated before it reaches the cache key, so `:workflow_stats` is keyed on
  # the tz database rather than on anything a header can carry.
  defp fetch_timezone(conn) do
    case get_req_header(conn, "x-timezone") do
      [] ->
        {:ok, @default_timezone}

      [@unknown_timezone] ->
        {:ok, @default_timezone}

      [timezone] ->
        if Tzdata.zone_exists?(timezone),
          do: {:ok, timezone},
          else: refuse_timezone()

      _ ->
        refuse_timezone()
    end
  end

  defp refuse_timezone do
    {:error,
     Problem.new(:invalid_header,
       errors: [Errors.entry({:header, "x-timezone"}, @not_allowed)]
     )}
  end

  defp authorize_project(conn) do
    Target.project(
      actor(conn),
      Request.param(conn, "project_id"),
      {:project_users, :access_project}
    )
  end

  defp actor(conn),
    do: conn.assigns[:scope] || conn.assigns.current_user

  defp authorize(conn, _params) do
    Target.in_project(
      actor(conn),
      Request.param(conn, "project_id"),
      {:project_users, :access_project},
      Request.param(conn, "workflow_id"),
      &Workflows.get_workflow_for_project/2
    )
  end
end
