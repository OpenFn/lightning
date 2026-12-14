defmodule LightningWeb.API.Version do
  @moduledoc """
  Which version of the API a request is for. A version is a release date, and
  a client names one in the `Lightning-API-Version` header, as `YYYY-MM-DD`.

  The released dates are `released/0`. A request without the header is for the
  first, `2022-03-01`, so a client written before versions existed is
  unaffected. A header naming any other date is 400 `invalid_header`, its entry
  listing the released dates: a date between two is never rounded, so a client
  can't drift onto a version it didn't ask for.

  The plug does three jobs, by its options:

    * In the API pipelines, `plug LightningWeb.API.Version` reads the header
      once, keeps the date in `conn.private.api_version`, and answers with it
      in `lightning-api-version`, with `vary: lightning-api-version`.
    * `since:` alone refuses an action with 404 `not_found` to a request for
      an earlier date, as if the route weren't there:

          plug LightningWeb.API.Version, [since: ~D[2027-03-31]]
            when action == :create

    * `since:` with `view:` answers with that view from that date on. An
      earlier date keeps the controller's own view:

          plug LightningWeb.API.Version,
            since: ~D[2027-03-31],
            view: LightningWeb.API.WorkflowsJSONAPI

  A reader whose request shape changed at a date asks `since?/2`, as
  `Request.document/3` does for a body and `LightningWeb.API.Filters` for a
  list's query. An action never asks the version.
  """
  @behaviour Plug

  alias LightningWeb.API.Errors
  alias LightningWeb.API.Problem

  @released [~D[2022-03-01], ~D[2027-03-31]]
  @header "lightning-api-version"

  @doc "The released versions, oldest first."
  @spec released() :: [Date.t()]
  def released, do: @released

  @doc """
  The request's version, or the first released for a conn the API pipelines
  didn't read.
  """
  @spec of(Plug.Conn.t()) :: Date.t()
  def of(%Plug.Conn{private: private}),
    do: Map.get(private, :api_version, hd(@released))

  @doc "Whether the request is for `date` or a later version."
  @spec since?(Plug.Conn.t(), Date.t()) :: boolean()
  def since?(conn, %Date{} = date), do: Date.compare(of(conn), date) != :lt

  @impl true
  def init([]), do: :read
  def init(since: %Date{} = date), do: {:since, date}

  def init(since: %Date{} = date, view: view) when is_atom(view),
    do: {:view, date, view}

  @impl true
  def call(conn, :read) do
    case read(Plug.Conn.get_req_header(conn, @header)) do
      {:ok, date} ->
        conn
        |> Plug.Conn.put_private(:api_version, date)
        |> Plug.Conn.put_resp_header(@header, Date.to_iso8601(date))
        |> Plug.Conn.put_resp_header("vary", @header)

      :error ->
        entry =
          Errors.entry(
            {:header, @header},
            {"must be one of #{Enum.join(@released, ", ")}",
             code: :not_supported}
          )

        conn
        |> Plug.Conn.put_resp_header("vary", @header)
        |> Problem.halt(Problem.new(:invalid_header, errors: [entry]))
    end
  end

  def call(conn, {:since, date}) do
    if since?(conn, date),
      do: conn,
      else: Problem.halt(conn, Problem.new(:not_found))
  end

  def call(conn, {:view, date, view}) do
    if since?(conn, date),
      do: Phoenix.Controller.put_view(conn, json: view),
      else: conn
  end

  defp read([]), do: {:ok, hd(@released)}

  defp read([value]) do
    with {:ok, date} <- Date.from_iso8601(String.trim(value)),
         true <- date in @released do
      {:ok, date}
    else
      _ -> :error
    end
  end

  defp read(_values), do: :error
end
