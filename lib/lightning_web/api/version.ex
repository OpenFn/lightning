defmodule LightningWeb.API.Version do
  @moduledoc """
  Which version of the API a request is for. A version is a release date, and
  a client names one in the `Lightning-API-Version` header, as `YYYY-MM-DD`.

  The released dates are `released/0`. A request without the header is for the
  first, `2022-03-01`, so a client written before versions existed is
  unaffected. A header naming any other date is 400 `invalid_header`, its entry
  listing the released dates: a date between two is never rounded, so a client
  can't drift onto a version it didn't ask for.

  In the API pipelines, `plug LightningWeb.API.Version` reads the header once,
  keeps the date in `conn.private.api_version`, and answers with it in
  `lightning-api-version`, adding `lightning-api-version` to `vary`.

  Write a version in code as `~V[2026-12-01]`, never `~D`: the sigil checks the
  date against the released ones when the code compiles, so a typo breaks the
  build instead of gating nothing. A controller imports what it uses:

      import LightningWeb.API.Version,
        only: [sigil_V: 2, require_since: 2, put_view_since: 2]

      # 404 to a request for an earlier version, as if the route weren't there.
      plug :require_since, ~V[2026-12-01] when action == :create

      # The newest view on or before the request's version; an earlier
      # request keeps the controller's own view.
      plug :put_view_since, %{~V[2026-12-01] => LightningWeb.API.WorkflowsJSONAPI}

  A reader whose request shape changed at a date asks `since?/2`, newest date
  first, as `LightningWeb.API.Filters.workflows/1` does. An action never asks
  the version.
  """
  @behaviour Plug

  alias LightningWeb.API.Errors
  alias LightningWeb.API.Problem

  @released [~D[2022-03-01], ~D[2026-12-01]]
  @header "lightning-api-version"

  @doc "The released versions, oldest first."
  @spec released() :: [Date.t()]
  def released, do: @released

  @doc """
  A released version, written `~V[YYYY-MM-DD]`. Raises at compile time for any
  date that isn't released.
  """
  defmacro sigil_V({:<<>>, _meta, [string]}, []) when is_binary(string) do
    with {:ok, date} <- Date.from_iso8601(string),
         true <- date in @released do
      Macro.escape(date)
    else
      _ ->
        raise CompileError,
          file: __CALLER__.file,
          line: __CALLER__.line,
          description:
            "~V[#{string}] is not a released API version. " <>
              "Released: #{Enum.join(@released, ", ")}"
    end
  end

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

  @doc """
  A function plug: 404 `not_found` to a request for a version before `date`,
  as if the route weren't there.
  """
  @spec require_since(Plug.Conn.t(), Date.t()) :: Plug.Conn.t()
  def require_since(conn, %Date{} = date) do
    if since?(conn, date),
      do: conn,
      else: Problem.halt(conn, Problem.new(:not_found))
  end

  @doc """
  A function plug: answers with the view in `views` whose date is the latest
  on or before the request's version. A request before every date keeps the
  controller's own view.
  """
  @spec put_view_since(Plug.Conn.t(), %{Date.t() => module()}) ::
          Plug.Conn.t()
  def put_view_since(conn, views) when is_map(views) do
    case views
         |> Enum.filter(fn {date, _view} -> since?(conn, date) end)
         |> Enum.max_by(fn {date, _view} -> date end, Date, fn -> nil end) do
      {_date, view} -> Phoenix.Controller.put_view(conn, json: view)
      nil -> conn
    end
  end

  @impl true
  def init([]), do: []

  @impl true
  def call(conn, []) do
    case read(Plug.Conn.get_req_header(conn, @header)) do
      {:ok, date} ->
        conn
        |> Plug.Conn.put_private(:api_version, date)
        |> Plug.Conn.put_resp_header(@header, Date.to_iso8601(date))
        |> add_vary()

      :error ->
        entry =
          Errors.entry(
            {:header, @header},
            {"must be one of #{Enum.join(@released, ", ")}",
             code: :not_supported}
          )

        conn
        |> add_vary()
        |> Problem.halt(Problem.new(:invalid_header, errors: [entry]))
    end
  end

  # CORSPlug, in the endpoint, may already have set `vary: Origin`.
  defp add_vary(conn) do
    vary = Enum.join(Plug.Conn.get_resp_header(conn, "vary") ++ [@header], ", ")
    Plug.Conn.put_resp_header(conn, "vary", vary)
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
