defmodule LightningWeb.API.SessionJSON do
  @moduledoc false

  def show(%{session: session, csrf_token: csrf_token} = assigns) do
    %{
      data: %{
        state: session.state,
        user_id: session.user.id,
        stepped_up_until: assigns[:stepped_up_until],
        csrf_token: csrf_token
      }
    }
  end
end
