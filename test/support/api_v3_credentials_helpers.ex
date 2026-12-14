defmodule LightningWeb.ApiV3CredentialsHelpers do
  @moduledoc false
  import Lightning.Factories

  @secrets %{
    password: "raw-password-never-rendered",
    access_token: "oauth-access-token-never-rendered",
    refresh_token: "oauth-refresh-token-never-rendered",
    client_secret: "oauth-client-secret-never-rendered",
    staging: "staging-password-never-rendered"
  }

  @doc "Every secret `credentials_with_secrets/2` stores."
  def secrets, do: Map.values(@secrets)

  @doc """
  Two credentials owned by `owner`, linked to `project`, holding every value in
  `secrets/0`: a raw one with a main and a staging body, and an OAuth one whose
  body holds tokens and whose client holds a secret.
  """
  def credentials_with_secrets(owner, project) do
    raw =
      insert(:credential,
        name: "Acme DHIS2",
        schema: "raw",
        user: owner,
        project_credentials: [%{project_id: project.id}]
      )
      |> with_body(%{name: "main", body: %{"password" => @secrets.password}})
      |> with_body(%{name: "staging", body: %{"password" => @secrets.staging}})

    oauth =
      insert(:credential,
        name: "Acme Google",
        schema: "oauth",
        user: owner,
        oauth_client:
          build(:oauth_client,
            name: "Acme client",
            client_secret: @secrets.client_secret
          ),
        project_credentials: [%{project_id: project.id}]
      )
      |> with_body(%{
        name: "main",
        body: %{
          "access_token" => @secrets.access_token,
          "refresh_token" => @secrets.refresh_token,
          "expires_in" => 3600
        }
      })

    {raw, oauth}
  end

  @doc """
  The `credentials` resource object a credentials route answers with, with
  the relationships given and `environments`, or none for `:hidden`, as a
  caller who isn't its owner or the service account gets it.
  """
  def credential_record(credential, environments, relationships \\ %{}) do
    attributes = %{
      "name" => credential.name,
      "schema" => credential.schema,
      "external_id" => credential.external_id,
      "oauth_client_name" => oauth_client_name(credential),
      "inserted_at" => DateTime.to_iso8601(credential.inserted_at),
      "updated_at" => DateTime.to_iso8601(credential.updated_at)
    }

    %{
      "type" => "credentials",
      "id" => credential.id,
      "attributes" =>
        if(environments == :hidden,
          do: attributes,
          else: Map.put(attributes, "environments", environments)
        ),
      "relationships" => relationships
    }
  end

  defp oauth_client_name(%{oauth_client_id: nil}), do: nil

  defp oauth_client_name(credential),
    do: Lightning.Repo.preload(credential, :oauth_client).oauth_client.name

  @doc "The `project-credentials` resource object for a link."
  def link_record(link) do
    %{
      "type" => "project-credentials",
      "id" => link.id,
      "attributes" => %{
        "inserted_at" => DateTime.to_iso8601(link.inserted_at),
        "updated_at" => DateTime.to_iso8601(link.updated_at)
      },
      "relationships" => %{
        "project" => %{
          "data" => %{"type" => "projects", "id" => link.project_id}
        },
        "credential" => %{
          "data" => %{"type" => "credentials", "id" => link.credential_id}
        }
      }
    }
  end

  @doc """
  The `projects` resource object v3 gives a project: a root project without
  an `env` runs in main, a sandbox without one has none.
  """
  def project_record(project) do
    %{
      "type" => "projects",
      "id" => project.id,
      "attributes" => %{
        "name" => project.name,
        "description" => project.description,
        "env" => project_env(project),
        "requires_mfa" => project.requires_mfa,
        "retention_policy" => to_string(project.retention_policy),
        "inserted_at" => DateTime.to_iso8601(project.inserted_at),
        "updated_at" => DateTime.to_iso8601(project.updated_at)
      },
      "relationships" => %{},
      "links" => %{
        "self" => "#{LightningWeb.Endpoint.url()}/api/v3/projects/#{project.id}"
      }
    }
  end

  defp project_env(%{env: nil, parent_id: nil}), do: "main"
  defp project_env(%{env: env}), do: env

  @doc """
  A credential with a main and a sandbox-x body, owned by someone in none of
  its projects, linked to a project that allows support access, and everyone
  who may read it, each with whether they see its environments: its owner, a
  member of each role, a support user and the service account.
  """
  def credential_readers(conn) do
    owner = insert(:user)

    members =
      for role <- [:viewer, :editor, :admin, :owner], do: {role, insert(:user)}

    project =
      insert(:project,
        allow_support_access: true,
        project_users:
          for({role, user} <- members, do: %{user: user, role: role})
      )

    credential =
      insert(:credential,
        user: owner,
        project_credentials: [%{project_id: project.id}]
      )
      |> with_body(%{name: "main"})
      |> with_body(%{name: "sandbox-x"})

    {service_account, _account} =
      Lightning.ServiceAccountHelpers.with_service_account(conn, [
        "credentials:write"
      ])

    pat = &LightningWeb.ApiCredentialsHelpers.with_pat(conn, &1)

    %{
      project: project,
      credential: credential,
      owner: {pat.(owner), true},
      project_readers:
        for({role, user} <- members, do: {role, pat.(user), false}) ++
          [
            {:support, pat.(insert(:user, support_user: true)), false},
            {:service_account, service_account, true}
          ]
    }
  end

  @doc """
  A whole first page of up to ten records at `path`, its page links carrying
  `include` when given.
  """
  def single_page(path, data, included, include \\ nil) do
    query = if include, do: "include=#{include}&", else: ""
    url = "#{LightningWeb.Endpoint.url()}#{path}?#{query}page=1&page_size=10"

    %{
      "data" => data,
      "included" => included,
      "meta" => %{
        "total_entries" => length(data),
        "total_pages" => 1,
        "page_number" => 1,
        "page_size" => 10
      },
      "links" => %{
        "self" => url,
        "first" => url,
        "last" => url,
        "next" => nil,
        "prev" => nil
      }
    }
  end

  @doc "The link between `credential` and `project`, as stored."
  def link_between(credential, project),
    do:
      Lightning.Repo.get_by!(Lightning.Projects.ProjectCredential,
        credential_id: credential.id,
        project_id: project.id
      )

  @doc "A to-many relationship naming each of `links`."
  def links_relationship(links) do
    %{
      "project_credentials" => %{
        "data" =>
          Enum.map(links, &%{"type" => "project-credentials", "id" => &1.id})
      }
    }
  end
end
