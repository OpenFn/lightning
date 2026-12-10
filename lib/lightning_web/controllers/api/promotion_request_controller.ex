defmodule LightningWeb.API.PromotionRequestController do
  @moduledoc """
  Promotion requests, under the sandbox they promote from
  (`/api/projects/:project_id/promotion_requests/:id`, where `project_id` is
  the sandbox).

    * `PUT` creates one under the path's id: what the sandbox changes against
      its parent, workflow by workflow. Editors and above on the sandbox.
      Answers 201, or 200 with the request unchanged when it exists.
    * `GET` reads one. Anyone with standing on the sandbox.
    * `POST .../merges` merges the sandbox's changes into its parent as a new
      version, removals included. Editors and above on the parent. Answers
      201 with the request, now `merged`.
  """
  use LightningWeb, :controller

  alias Lightning.Projects.PromotionRequests
  alias LightningWeb.API.Errors
  alias LightningWeb.API.FallbackController
  alias LightningWeb.API.Request
  alias LightningWeb.API.Target
  alias LightningWeb.Plugs.AuthorizeAction

  action_fallback FallbackController

  plug AuthorizeAction, {:project_users, :access_project} when action == :show

  plug AuthorizeAction,
       {:sandboxes, :create_promotion_request}
       when action == :update

  plug AuthorizeAction, {:sandboxes, :merge_sandbox} when action == :merge

  def show(conn, _params) do
    with {:ok, request} <-
           Target.in_project(
             conn.assigns.scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project},
             Request.param(conn, "id"),
             &PromotionRequests.get/2
           ) do
      render(conn, "show.json", request: request, conn: conn)
    end
  end

  def update(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:sandboxes, :create_promotion_request}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, entries} <- Request.check(conn, nil, []),
         :ok <- Errors.refuse(entries ++ not_a_sandbox(sandbox)) do
      case PromotionRequests.get(sandbox.id, id) do
        {:ok, request} ->
          render(conn, "show.json", request: request, conn: conn)

        {:error, :not_found} ->
          if PromotionRequests.exists?(id),
            do: {:error, :id_taken},
            else: create(conn, sandbox, id)
      end
    end
  end

  defp not_a_sandbox(%{parent_id: nil}),
    do: [
      Errors.entry(
        {:path, "project_id"},
        {"is not a sandbox, so has no parent to promote into",
         code: :not_allowed}
      )
    ]

  defp not_a_sandbox(_sandbox), do: []

  defp create(conn, sandbox, id) do
    case PromotionRequests.create(sandbox, conn.assigns.scope.actor, id) do
      {:ok, request} ->
        conn
        |> put_status(:created)
        |> render("show.json", request: request, conn: conn)

      {:error, changeset} ->
        if Request.id_taken?(changeset),
          do: update(conn, %{}),
          else: {:error, changeset}
    end
  end

  def merge(conn, _params) do
    scope = conn.assigns.scope

    with {:ok, sandbox} <-
           Target.project(
             scope,
             Request.param(conn, "project_id"),
             {:project_users, :access_project}
           ),
         {:ok, id} <- Request.id(Request.param(conn, "id")),
         {:ok, _parent} <- parent(scope, sandbox),
         {:ok, request} <- PromotionRequests.get(sandbox.id, id),
         {:ok, entries} <- Request.check(conn, nil, []),
         :ok <- Errors.refuse(entries) do
      case PromotionRequests.merge(request, scope.actor) do
        {:ok, request} ->
          conn
          |> put_status(:created)
          |> render("show.json", request: request, conn: conn)

        {:error, :already_merged} ->
          Errors.refuse([
            Errors.entry(
              {:path, "id"},
              {"has already been merged", code: :not_allowed}
            )
          ])

        {:error, :merge_failed} ->
          {:error, :concurrent_edit}

        error ->
          error
      end
    end
  end

  # Merging writes to the parent, so it needs editor or above there. A
  # project with no parent can't have made a request, so any id is missing.
  defp parent(_scope, %{parent_id: nil}), do: {:error, :not_found}

  defp parent(scope, sandbox),
    do:
      Target.project(
        scope,
        %{project_id: sandbox.parent_id},
        {:sandboxes, :merge_sandbox}
      )
end
