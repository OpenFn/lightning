defmodule LightningWeb.API.AiSessionJSON do
  @moduledoc """
  AI assistant sessions and their messages as resource objects: a session is
  `ai_sessions`, a message `ai_messages`. A list leaves each session's
  `messages` out.
  """
  import LightningWeb.API.Helpers

  alias Lightning.AiAssistant.ChatMessage
  alias Lightning.AiAssistant.ChatSession
  alias Lightning.AiAssistant.Sessions
  alias LightningWeb.Router.Helpers, as: Routes

  def render("index.json", %{page: page, filters: filters, conn: conn}) do
    %{
      data: Enum.map(page.entries, &session(conn, &1, false)),
      meta: page_meta(page),
      links: pagination_links(conn, page, filters)
    }
  end

  def render("show.json", %{session: session, conn: conn}) do
    resource = session(conn, session, true)
    %{data: resource, links: resource.links}
  end

  def render("message.json", %{message: message}),
    do: %{data: message_resource(message)}

  @doc "A session's resource object, with its messages when `messages?`."
  @spec session(Plug.Conn.t(), ChatSession.t(), boolean()) :: map()
  def session(conn, %ChatSession{} = session, messages?) do
    attributes = %{
      title: session.title,
      kind: Sessions.kind(session),
      job_id: session.job_id,
      workflow_id: session.workflow_id,
      message_count: message_count(session),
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
      links: %{self: Routes.url(conn) <> "/api/ai_sessions/" <> session.id}
    }
  end

  defp message_count(%ChatSession{message_count: count}) when is_integer(count),
    do: count

  defp message_count(%ChatSession{messages: messages}) when is_list(messages),
    do: length(messages)

  defp message_count(_session), do: 0

  @doc "A message's resource object."
  @spec message_resource(ChatMessage.t()) :: map()
  def message_resource(%ChatMessage{} = message) do
    {id, attributes} = Map.pop(message_attributes(message), :id)
    %{type: "ai_messages", id: id, attributes: attributes}
  end

  defp message_attributes(%ChatMessage{} = message) do
    %{
      id: message.id,
      role: message.role,
      content: message.content,
      code: message.code,
      status: message.status,
      applied: application(message),
      inserted_at: message.inserted_at
    }
  end

  # Where a reply's code was applied, or nil.
  defp application(%ChatMessage{meta: %{"application" => application}})
       when is_map(application),
       do: Map.take(application, ["job_id", "applied_at"])

  defp application(_message), do: nil
end
