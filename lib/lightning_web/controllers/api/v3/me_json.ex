defmodule LightningWeb.API.V3.MeJSON do
  @moduledoc """
  The signed-in person's own documents. Their user is the `users` resource
  every response shows, with what only they may see of themselves added: their
  instance `role`, whether MFA is set up, whether they are support staff, and
  what their settings page shows. `github_connected` says only whether a token
  is stored, never anything from it.
  Their memberships are the `project-memberships` resources `include=members`
  shows, with their `abilities` added. Their tokens are
  `personal-access-tokens` resources, masked.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias Lightning.Accounts.UserToken
  alias Lightning.Policies.ProjectUsers
  alias Lightning.Tokens
  alias LightningWeb.API.UserJSON
  alias LightningWeb.API.V3.ProjectJSON

  # Each membership's `abilities`: the name the API sends, and the
  # `Lightning.Policies.ProjectUsers` action that answers it. The names are API
  # keys, so renaming or removing one breaks clients; adding one doesn't. The
  # actions can be renamed freely, as long as this list follows.
  @abilities [
    can_edit_project: :edit_project,
    can_edit_workflows: :edit_workflow,
    can_run: :run_workflow,
    can_manage_members: :add_project_user
  ]

  @doc """
  Each ability a membership carries, with the `Lightning.Policies.ProjectUsers`
  action that answers it.
  """
  @spec abilities() :: keyword(ProjectUsers.actions())
  def abilities, do: @abilities

  def render("show.json", %{user: user, conn: conn}) do
    self = url(conn, ~p"/api/v3/me")

    own =
      user
      |> Map.take([
        :mfa_enabled,
        :role,
        :support_user,
        :inserted_at,
        :contact_preference,
        :scheduled_deletion
      ])
      |> Map.put(:github_connected, not is_nil(user.github_oauth_token))
      # An older account may have no stored preference. The settings page
      # shows it as critical, the first and default choice, so it reads so.
      |> Map.update!(:contact_preference, &(&1 || :critical))

    %{
      data:
        user
        |> UserJSON.member()
        |> Map.update!(:attributes, &Map.merge(&1, own))
        |> Map.merge(%{relationships: %{}, links: %{self: self}}),
      links: %{self: self}
    }
  end

  def render("memberships.json", %{page: page, conn: conn}) do
    %{
      data:
        Enum.map(page.entries, fn {project_user, project_scope} ->
          put_in(
            ProjectJSON.membership(project_user),
            [:attributes, :abilities],
            abilities_in(project_scope)
          )
        end),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, %{})
    }
  end

  def render("tokens.json", %{page: page, conn: conn}) do
    %{
      data: Enum.map(page.entries, &personal_access_token/1),
      meta: page_meta(page),
      links: pagination_links(conn, page, %{})
    }
  end

  # False for each in a project whose MFA the caller hasn't met.
  defp abilities_in(project_scope),
    do:
      Map.new(@abilities, fn {name, action} ->
        {name, ProjectUsers.permitted?(action, project_scope)}
      end)

  # Never the token itself: "..." and, for a token that qualifies under
  # `Tokens.personal_access_token_suffix/1`, its last four characters. Only an
  # `api` token matches, so a token of another kind can't be rendered by
  # mistake.
  defp personal_access_token(%UserToken{context: "api"} = token) do
    %{
      type: "personal-access-tokens",
      id: token.id,
      attributes: %{
        token: "..." <> (Tokens.personal_access_token_suffix(token.token) || ""),
        inserted_at: token.inserted_at,
        last_used_at: token.last_used_at
      }
    }
  end
end
