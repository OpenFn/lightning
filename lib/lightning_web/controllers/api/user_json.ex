defmodule LightningWeb.API.UserJSON do
  @moduledoc false

  import LightningWeb.API.Helpers

  alias LightningWeb.Router.Helpers, as: Routes

  @fields ~w(email first_name last_name role support_user disabled scheduled_deletion)a

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &resource(conn, &1)),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{user: user, conn: conn}) do
    %{data: resource(conn, user)}
  end

  @doc """
  A user as anyone who shares a project with them sees them: names and email
  only. A user's `role` is the instance role, and would tell members who the
  superusers are.
  """
  def member(user),
    do: %{
      type: "users",
      id: user.id,
      attributes: Map.take(user, [:first_name, :last_name, :email])
    }

  defp resource(conn, user) do
    %{
      type: "users",
      id: user.id,
      attributes: Map.take(user, @fields),
      links: %{self: Routes.api_user_url(conn, :show, user)}
    }
  end
end
