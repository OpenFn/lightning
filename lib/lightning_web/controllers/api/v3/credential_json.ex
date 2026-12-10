defmodule LightningWeb.API.V3.CredentialJSON do
  @moduledoc """
  The v3 credentials view: one `credentials` resource document, without the
  credential's body, as every credential response leaves it out. Its `owner`
  and the projects it is linked to are relationships; the links the caller may
  not see are already pruned by the controller.
  """
  use LightningWeb, :verified_routes

  def render("create.json", %{credential: credential}) do
    %{
      data: %{
        type: "credentials",
        id: credential.id,
        attributes: %{
          name: credential.name,
          schema: credential.schema,
          external_id: credential.external_id,
          scheduled_deletion: credential.scheduled_deletion,
          inserted_at: credential.inserted_at,
          updated_at: credential.updated_at
        },
        relationships: %{
          owner: %{data: %{type: "users", id: credential.user_id}},
          projects: %{
            data:
              Enum.map(
                credential.project_credentials,
                &%{type: "projects", id: &1.project_id}
              )
          }
        }
      },
      links: %{self: url(~p"/api/v3/credentials/#{credential.id}")}
    }
  end
end
