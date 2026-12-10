defmodule LightningWeb.API.V3.AiSessionJSON do
  @moduledoc """
  The AI assistant's chats as `ai_sessions` resources, and their messages as
  `ai_messages` resources. A chat in a list leaves its `messages` out.

  A message's `code` is code the assistant suggests. Its `application` says
  whether that code was applied to the job, by whom and when, and whether it
  was reverted since; `null` when it was never applied.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias Lightning.AiAssistant.Conversations

  def render("index.json", %{page: page, filter: filter, conn: conn}) do
    %{
      data: Enum.map(page.entries, &session(&1, conn, messages: false)),
      included: [],
      meta: page_meta(page),
      links: pagination_links(conn, page, filter)
    }
  end

  def render("show.json", %{session: session, conn: conn}) do
    data = session(session, conn, messages: true)
    %{data: data, links: %{self: data.links.self}}
  end

  def render("message.json", %{message: message, session: session, conn: conn}) do
    %{
      data: message(message, session, conn),
      links: %{self: url(conn, ~p"/api/v3/ai_sessions/#{session.id}")}
    }
  end

  @doc "One chat as an `ai_sessions` resource object."
  def session(session, conn, messages: messages?) do
    attributes = %{
      title: session.title,
      kind: Conversations.kind(session),
      job_id: session.job_id,
      workflow_id: session.workflow_id,
      message_count: session.message_count,
      inserted_at: session.inserted_at,
      updated_at: session.updated_at
    }

    attributes =
      if messages?,
        do:
          Map.put(
            attributes,
            :messages,
            Enum.map(session.messages, &message_attributes/1)
          ),
        else: attributes

    %{
      type: "ai_sessions",
      id: session.id,
      attributes: attributes,
      relationships: %{},
      links: %{self: url(conn, ~p"/api/v3/ai_sessions/#{session.id}")}
    }
  end

  defp message(message, _session, _conn) do
    %{
      type: "ai_messages",
      id: message.id,
      attributes: Map.delete(message_attributes(message), :id)
    }
  end

  defp message_attributes(message) do
    %{
      id: message.id,
      role: message.role,
      content: message.content,
      code: message.code,
      status: message.status,
      application: application(Conversations.application(message)),
      inserted_at: message.inserted_at
    }
  end

  defp application(nil), do: nil

  defp application(application) do
    %{
      applied_at: application["applied_at"],
      applied_by: application["applied_by"],
      reverted_at: application["reverted_at"]
    }
  end
end
