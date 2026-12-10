defmodule LightningWeb.API.AiSessionJSON do
  @moduledoc """
  The AI assistant's sessions, messages and applied changes as resource
  documents.
  """
  use LightningWeb, :verified_routes

  import LightningWeb.API.Helpers

  alias Lightning.AiAssistant.Conversations

  def index(%{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &session(&1, conn, false)),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def show(%{session: session, conn: conn}),
    do: %{data: session(session, conn, true)}

  def message(%{message: message, session: session, conn: conn}) do
    %{
      data: message_resource(message),
      links: %{self: url(conn, ~p"/api/ai_sessions/#{session.id}")}
    }
  end

  def applied_change(%{change: change, session: session, conn: conn}) do
    %{
      data: %{
        type: "ai_applied_changes",
        id: change.id,
        attributes: %{
          message_id: change.chat_message_id,
          job_id: change.job_id,
          workflow_id: change.workflow_id,
          created_workflow: change.created_workflow,
          previous_body: change.previous_body,
          applied_body: change.applied_body,
          reverted_at: change.reverted_at,
          inserted_at: change.inserted_at
        },
        links: %{
          self:
            url(
              conn,
              ~p"/api/ai_sessions/#{session.id}/applied_changes/#{change.id}"
            )
        }
      }
    }
  end

  defp session(session, conn, with_messages?) do
    attributes = %{
      title: session.title,
      kind: Conversations.kind(session.session_type),
      job_id: session.job_id,
      workflow_id: session.workflow_id,
      message_count: session.message_count || 0,
      inserted_at: session.inserted_at,
      updated_at: session.updated_at
    }

    attributes =
      if with_messages?,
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
      links: %{self: url(conn, ~p"/api/ai_sessions/#{session.id}")}
    }
  end

  defp message_resource(message) do
    %{
      type: "ai_messages",
      id: message.id,
      attributes: message_attributes(message)
    }
    |> Map.update!(:attributes, &Map.delete(&1, :id))
  end

  defp message_attributes(message) do
    %{
      id: message.id,
      role: message.role,
      content: message.content,
      code: message.code,
      status: message.status,
      inserted_at: message.inserted_at
    }
  end
end
