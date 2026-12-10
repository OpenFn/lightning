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
  """
  use LightningWeb, :controller

  # First, so a v3 refusal has v3's view too. The bodies are the same for both
  # versions; see `LightningWeb.API.V3.WorkflowHealthJSON`.
  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.WorkflowHealthJSON

  alias Ecto.Changeset
  alias Lightning.Workflows
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.API.Version
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  @access_project {:project_users, :access_project}

  # v3 takes a bearer token, so its grant is checked before anything else is
  # read; v2 takes only the web app's session, which holds every grant.
  plug :authorize_token

  defp authorize_token(conn, _opts) do
    if Version.of(conn) == :v3,
      do: AuthorizeAction.call(conn, @access_project),
      else: conn
  end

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

  @doc """
  Step counts per job of one workflow over the period, for the workflow
  canvas (v3 only). See `Lightning.Workflows.Stats.steps/2`.
  """
  def steps(conn, params) do
    with {:ok, workflow} <- authorize(conn, params),
         {:ok, days_back} <- fetch_days(params) do
      json(conn, Workflows.Stats.steps(workflow, days_back))
    end
  end

  @doc """
  Finished runs by state over the period, across every workflow in the
  project (v3 only). The same buckets and `x-timezone` header as `runs/2`.
  """
  def project_runs(conn, _params) do
    with {:ok, project} <-
           Target.project(
             caller(conn),
             Request.param(conn, "project_id"),
             @access_project
           ),
         {:ok, days_back} <- fetch_days(conn.params),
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

  # The Scope `authorize_token/2` built for a bearer token; the signed-in
  # user for the web app's session.
  defp caller(conn), do: conn.assigns[:scope] || conn.assigns.current_user

  defp authorize(conn, _params) do
    Target.in_project(
      caller(conn),
      Request.param(conn, "project_id"),
      {:project_users, :access_project},
      Request.param(conn, "workflow_id"),
      &Workflows.get_workflow_for_project/2
    )
  end
end
