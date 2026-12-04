defmodule LightningWeb.API.V3.MeJSON do
  @moduledoc """
  The signed-in person's own documents. Their user is the `users` resource
  every response shows, with what only they may see of themselves added: their
  instance `role`, whether MFA is set up, and whether they are support staff. Their memberships are the
  `project-membership` resources `include=members` shows, with their
  `abilities` added.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias LightningWeb.API.ProjectJSON
  alias LightningWeb.API.UserJSON

  def render("show.json", %{user: user, conn: conn}) do
    self = url(conn, ~p"/api/v3/me")

    %{
      data:
        user
        |> UserJSON.member()
        |> Map.update!(
          :attributes,
          &Map.merge(&1, Map.take(user, [:mfa_enabled, :role, :support_user]))
        )
        |> Map.merge(%{relationships: %{}, links: %{self: self}}),
      links: %{self: self}
    }
  end

  def render("memberships.json", %{page: page, conn: conn}) do
    %{
      data:
        Enum.map(page.entries, fn {project_user, abilities} ->
          put_in(
            ProjectJSON.membership(project_user),
            [:attributes, :abilities],
            abilities
          )
        end),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, %{})
    }
  end
end
