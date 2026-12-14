defmodule LightningWeb.API.V3.CredentialJSON do
  @moduledoc """
  The v3 credentials view. `LightningWeb.API.CredentialJSON` is v2's.

  A credential carries what the job panel in the workflow editor shows (name,
  schema, OAuth client name), never its bodies, tokens or owner, in every
  response that has one: `credential/1` builds it. On the credentials routes it
  also carries its `relationships`, and to its owner and the service account
  `environments`, the names of the environments it holds a body for, never
  their values. Anyone else gets no `environments` at all, since a name can
  name a sandbox they can't see. Credentials the workflow list includes carry
  neither, as only a single project's document carries its `members`.

  `include=project_credentials` brings the credential's `project-credentials`
  join rows and the `projects` they point at, as `include=members` on a project
  brings memberships and their users. Only links to projects whose credentials
  the caller may list come, and only projects the caller may open.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias LightningWeb.API.V3.ProjectJSON

  def render("index.json", %{
        page: page,
        include: include,
        environments: environments,
        filters: filters,
        conn: conn
      }) do
    %{
      data: Enum.map(page.entries, &resource(&1, include, environments)),
      included: included_for(conn, page.entries, include),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{
        credential: credential,
        include: include,
        environments: environments,
        conn: conn
      }) do
    %{
      data: resource(credential, include, environments),
      included: included_for(conn, [credential], include),
      links: %{self: url(conn, ~p"/api/v3/credentials/#{credential}")}
    }
  end

  @doc """
  A `credentials` resource object, the one shape every response gives a
  credential, the workflow list's `include=jobs.project_credential` too. It
  needs the credential's `oauth_client` loaded.
  """
  def credential(credential),
    do: %{
      type: "credentials",
      id: credential.id,
      attributes: %{
        name: credential.name,
        schema: credential.schema,
        external_id: credential.external_id,
        oauth_client_name:
          credential.oauth_client && credential.oauth_client.name,
        inserted_at: credential.inserted_at,
        updated_at: credential.updated_at
      }
    }

  @doc """
  A `project-credentials` resource object: a credential's link to a project,
  and the project and credential it joins.
  """
  def project_credential(project_credential),
    do: %{
      type: "project-credentials",
      id: project_credential.id,
      attributes: Map.take(project_credential, [:inserted_at, :updated_at]),
      relationships: %{
        project:
          relationship(%{type: "projects", id: project_credential.project_id}),
        credential:
          relationship(%{
            type: "credentials",
            id: project_credential.credential_id
          })
      }
    }

  # `environments` holds only the credentials the caller may see them for.
  defp resource(credential, include, environments) do
    credential
    |> credential()
    |> put_environments(Map.fetch(environments, credential.id))
    |> Map.put(:relationships, relationships(include, &related(credential, &1)))
  end

  defp put_environments(resource, {:ok, names}),
    do: put_in(resource, [:attributes, :environments], names)

  defp put_environments(resource, :error), do: resource

  defp related(%{project_credentials: links}, :project_credentials)
       when is_list(links),
       do: Enum.map(links, &project_credential/1)

  defp related(_credential, _name), do: :not_loaded

  defp included_for(conn, credentials, include) do
    included(
      for credential <- credentials,
          name <- include,
          records <- [related(credential, name)],
          records != :not_loaded,
          do: [records | projects(conn, credential, name)]
    )
  end

  defp projects(conn, credential, :project_credentials),
    do: Enum.map(credential.projects, &ProjectJSON.project(conn, &1))
end
