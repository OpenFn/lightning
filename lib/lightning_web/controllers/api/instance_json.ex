defmodule LightningWeb.API.InstanceJSON do
  @moduledoc false

  def show(%{instance: instance}) do
    %{
      data: %{
        needs_setup: instance.needs_setup,
        allow_signup: instance.allow_signup,
        url: instance.url,
        release: %{
          label: instance.release[:label],
          commit: instance.release[:commit],
          image_tag: instance.release[:image_tag],
          branch: instance.release[:branch]
        },
        admin_email: instance.admin_email,
        purge_deleted_after_days: instance.purge_deleted_after_days,
        sign_in_providers: instance.sign_in_providers,
        ai_assistant: instance.ai_assistant,
        github_sync: instance.github_sync
      }
    }
  end
end
