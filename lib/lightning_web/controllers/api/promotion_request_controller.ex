defmodule LightningWeb.API.PromotionRequestController do
  @moduledoc """
  Promotion requests from a sandbox into its parent, the
  `promotion-requests` resource. v3 only.

      POST /api/v3/projects/:project_id/promotion_requests
      POST /api/v3/projects/:project_id/promotion_requests/:id/merge

  `:project_id` is the sandbox. Creating needs editor on the sandbox and takes
  no body; a main project is 409 `not_a_sandbox`. It answers 201 with the
  request and `changes`, what the sandbox changes against its parent, each
  `{"workflow_id", "name", "change"}` with `change` one of `added`, `changed`
  and `removed` (`Lightning.Projects.PromotionRequests.changes/2`).

  Merging needs access to the sandbox and editor on the parent, and is for
  people only: the service account is refused 403, since a merge is audited
  against a user. It carries every change, removals included, into the parent
  as a new version, and answers 200 with the request `merged`. A request
  already merged is 409 `already_merged`.
  """
  use LightningWeb, :controller

  alias Lightning.Accounts.User
  alias Lightning.Projects.Project
  alias Lightning.Projects.PromotionRequests
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug LightningWeb.API.Version, v3: LightningWeb.API.V3.PromotionRequestJSON

  plug AuthorizeAction, {:project_users, :edit_workflow} when action == :create
  plug AuthorizeAction, {:project_users, :access_project} when action == :merge

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(conn, _params) do
    with {:ok, sandbox} <-
           Target.project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :edit_workflow}
           ),
         :ok <- Request.check_object(conn.body_params),
         :ok <- sandbox_only(sandbox),
         {:ok, request} <-
           PromotionRequests.create(sandbox, conn.assigns.current_resource) do
      conn
      |> put_status(:created)
      |> render_request(request)
    end
  end

  @spec merge(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def merge(conn, _params) do
    with {:ok, actor} <- person(conn.assigns.current_resource),
         {:ok, request} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &PromotionRequests.fetch/2
           ),
         {:ok, _parent} <-
           Target.project(
             conn.assigns.scope,
             request.parent,
             {:project_users, :edit_workflow}
           ),
         {:ok, request} <- PromotionRequests.merge(request, actor) do
      render_request(conn, request)
    else
      {:error, :merge_failed} ->
        {:error, LightningWeb.API.Problem.new(:internal)}

      other ->
        other
    end
  end

  defp person(%User{} = user), do: {:ok, user}
  defp person(_service_account), do: {:error, :forbidden}

  defp sandbox_only(%Project{parent_id: nil}), do: {:error, :not_a_sandbox}
  defp sandbox_only(_sandbox), do: :ok

  defp render_request(conn, request) do
    render(conn, "show.json",
      request: request,
      changes:
        if(request.state == :open,
          do: PromotionRequests.changes(request.sandbox, request.parent),
          else: []
        )
    )
  end
end
