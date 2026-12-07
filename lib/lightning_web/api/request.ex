defmodule LightningWeb.API.Request do
  @moduledoc """
  The checks on a request's ids and JSON body before the body reaches a
  changeset, and telling when a create-or-replace `PUT /:id` lost the race for
  its id.
  """
  alias Ecto.Changeset
  alias LightningWeb.API.Errors
  alias LightningWeb.API.Problem
  alias LightningWeb.API.Version

  @mismatch {"does not match the id in the path", code: :mismatch}

  @doc """
  Checks a v2 request's flat body against the keys the route accepts and the
  id in its path.

  `id` is the id the URL names, already known to be a UUID.

  Raises `ArgumentError` on a v3 request (`LightningWeb.API.Version`), whose
  body is a resource document: a v3 route reads it with `document/3` or
  `resource/3`.

  Returns `{:error, problem}` with a 400 `malformed` problem when the body is
  not a JSON object. Otherwise returns `{:ok, entries}`, empty when the body
  passes: one `unknown_key` entry for each key outside `accepted`, and a
  `mismatch` entry when the body's `id` names another.
  """
  @spec check(Plug.Conn.t(), Ecto.UUID.t() | nil, [atom()]) ::
          {:ok, [Errors.entry()]} | {:error, Problem.t()}
  def check(conn, id, accepted) do
    if Version.of(conn) != :v2 do
      raise ArgumentError,
            "Request.check/3 reads a v2 body, and this is a " <>
              "#{Version.of(conn)} request. Read it with Request.document/3."
    end

    body = conn.body_params

    with :ok <- check_object(body) do
      {:ok, unknown_keys(body, [], accepted) ++ id_mismatch(body, [], id)}
    end
  end

  defmodule Body do
    @moduledoc """
    A write route's body as `LightningWeb.API.Request.document/3` read it.

    `attributes` and `meta` are what the route accepts of each.
    `attributes_under` and `meta_under` are where in the body they sit, for
    the `under:` option of `LightningWeb.API.Errors.from_changeset/3`, so an
    error on one points where the request sent it. `entries` are the body's
    own errors, empty when it passes.
    """
    @enforce_keys [:attributes, :meta, :attributes_under, :meta_under, :entries]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            attributes: map(),
            meta: map(),
            attributes_under: [atom()],
            meta_under: [atom()],
            entries: [LightningWeb.API.Errors.entry()]
          }
  end

  @doc """
  Reads the body of a route that writes one record of `type`, in the shape the
  request's API version (`LightningWeb.API.Version`) gives it:

    * v2: one flat object, the attributes, the `meta` keys and the optional
      `id` side by side, checked by `check/3`.
    * v3: a resource document, read by `resource/3`.

  Takes `resource/3`'s options. Returns `{:error, problem}` when `resource/3`
  or `check/3` does, otherwise `{:ok, %Body{}}`.
  """
  @spec document(Plug.Conn.t(), String.t(), keyword()) ::
          {:ok, Body.t()} | {:error, Problem.t()}
  def document(conn, type, opts) do
    case Version.of(conn) do
      :v2 -> v2_body(conn, opts)
      :v3 -> v3_body(conn.body_params, type, opts)
    end
  end

  defp v2_body(conn, opts) do
    body = conn.body_params
    attributes = Keyword.fetch!(opts, :attributes)
    meta = Keyword.get(opts, :meta, [])
    id = Keyword.get(opts, :id)
    accepted = attributes ++ meta ++ if(id, do: [:id], else: [])

    with {:ok, entries} <- check(conn, id, accepted) do
      {:ok,
       %Body{
         attributes: take(body, attributes),
         meta: take(body, meta),
         attributes_under: [],
         meta_under: [],
         entries: entries
       }}
    end
  end

  defp v3_body(body, type, opts) do
    with {:ok, %{attributes: attributes, meta: meta}, entries} <-
           resource(body, type, opts) do
      {:ok,
       %Body{
         attributes: attributes,
         meta: meta,
         attributes_under: [:data, :attributes],
         meta_under: [:meta],
         entries: entries
       }}
    end
  end

  defp take(body, keys), do: Map.take(body, Enum.map(keys, &Atom.to_string/1))

  @doc """
  Reads a JSON:API resource document, `{"data": {"type", "attributes"}}`, the
  body of a route that writes one record of `type`.

  Options:

    * `:attributes` - the attribute keys the route accepts.
    * `:id` - the id the URL names, already known to be a UUID. Without it,
      `data` takes no `id`.
    * `:meta` - the keys the route accepts in the top-level `meta`, for what
      the request asks of the write rather than of the record. Without it, the
      document takes no `meta`.

  Returns `{:error, problem}` for a body that is not a JSON object (400
  `malformed`), or that has no `data` object to read (422 `invalid`, its one
  entry at `#/data`). Otherwise `{:ok, %{attributes: map, meta: map}, entries}`,
  with an entry for each key the route doesn't accept, a missing or wrong
  `type`, an `id` other than the URL's, and an `attributes` or `meta` that
  isn't an object, read as empty.
  """
  @spec resource(map(), String.t(), keyword()) ::
          {:ok, %{attributes: map(), meta: map()}, [Errors.entry()]}
          | {:error, Problem.t()}
  def resource(body, type, opts) do
    id = opts[:id]
    meta_keys = opts[:meta]

    with :ok <- check_object(body),
         {:ok, data} <- data(body) do
      {attributes, attributes_entries} = object(data, [:data, :attributes])
      {meta, meta_entries} = meta(body, meta_keys)

      entries =
        unknown_keys(body, [], if(meta_keys, do: [:data, :meta], else: [:data])) ++
          unknown_keys(
            data,
            [:data],
            if(id, do: [:type, :id, :attributes], else: [:type, :attributes])
          ) ++
          type_entries(data, type) ++
          id_mismatch(data, [:data], id) ++
          attributes_entries ++
          unknown_keys(
            attributes,
            [:data, :attributes],
            Keyword.fetch!(opts, :attributes)
          ) ++
          meta_entries

      {:ok, %{attributes: attributes, meta: meta}, entries}
    end
  end

  # A route that takes no `meta` refuses it as an unknown key, not key by key.
  defp meta(_body, nil), do: {%{}, []}

  defp meta(body, accepted) do
    {meta, entries} = object(body, [:meta])
    {meta, entries ++ unknown_keys(meta, [:meta], accepted)}
  end

  # Without its `data` object a document has nothing to check the rest
  # against, so that alone is the answer.
  defp data(%{"data" => data}) when is_map(data), do: {:ok, data}

  defp data(body) do
    error =
      if Map.has_key?(body, "data"),
        do: {"is invalid", code: :type},
        else: {"can't be blank", code: :required}

    Errors.refuse([Errors.entry([:data], error)])
  end

  # The object at the end of `path`, or an empty one when it's absent or not
  # an object, which is also an entry.
  defp object(parent, path) do
    case Map.fetch(parent, Atom.to_string(List.last(path))) do
      {:ok, object} when is_map(object) -> {object, []}
      {:ok, _other} -> {%{}, [Errors.entry(path, {"is invalid", code: :type})]}
      :error -> {%{}, []}
    end
  end

  defp type_entries(%{"type" => type}, type), do: []

  defp type_entries(%{"type" => _other}, type),
    do: [
      Errors.entry(
        [:data, :type],
        {~s(must be "%{type}"), code: :not_allowed, type: type}
      )
    ]

  defp type_entries(_data, _type),
    do: [Errors.entry([:data, :type], {"can't be blank", code: :required})]

  @doc """
  One `unknown_key` entry for each key of `object` outside `accepted`, in key
  order, each under `path`.
  """
  @spec unknown_keys(map(), [Errors.segment()], [atom()]) :: [Errors.entry()]
  def unknown_keys(object, path, accepted) do
    (Map.keys(object) -- Enum.map(accepted, &Atom.to_string/1))
    |> Enum.sort()
    |> Enum.map(
      &Errors.entry(path ++ [&1], {"is not accepted", code: :unknown_key})
    )
  end

  @doc """
  `:ok` when `body`, a request's body params, was a JSON object. Otherwise a
  400 `malformed` problem, for any route that takes an object.
  Plug.Parsers puts any other JSON value under `"_json"`, alone. An object
  that sends a `"_json"` key among others is still an object.
  """
  @spec check_object(map()) :: :ok | {:error, Problem.t()}
  def check_object(%{"_json" => _not_an_object} = body)
      when map_size(body) == 1,
      do: {:error, Problem.new(:malformed)}

  def check_object(_body), do: :ok

  @typedoc """
  A value the request sent, with where it sent it, such as
  `{{:path, "id"}, "a1b2..."}`. `param/2` reads one from a conn.
  """
  @type param :: {Errors.location(), term()}

  @doc """
  The value of the request's parameter `name`, with where it came from: the
  path, the query, or else the body.
  """
  @spec param(Plug.Conn.t(), String.t()) :: param()
  def param(conn, name) do
    cond do
      Map.has_key?(conn.path_params, name) ->
        {{:path, name}, conn.path_params[name]}

      Map.has_key?(conn.query_params, name) ->
        {{:parameter, name}, conn.query_params[name]}

      true ->
        {[name], conn.body_params[name]}
    end
  end

  @doc """
  The id in `param`, written out as a UUID.

  Returns `{:error, {:invalid_id, location}}` for anything else, naming where
  the request sent it. `Ecto.UUID.cast/1` would also take any 16-byte string as
  a raw UUID, landing the request under an id it doesn't name.
  """
  @spec id(param()) ::
          {:ok, Ecto.UUID.t()} | {:error, {:invalid_id, Errors.location()}}
  def id({location, value}) do
    case uuid(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, {:invalid_id, location}}
    end
  end

  defp uuid(value) do
    with {:ok, raw} <- Ecto.UUID.dump(value), do: Ecto.UUID.load(raw)
  end

  @doc """
  Whether an insert at the path's id failed because the id's row now exists,
  that is, another request created it after the route looked the id up.
  """
  @spec id_taken?(Changeset.t()) :: boolean()
  def id_taken?(changeset) do
    changeset.errors
    |> Keyword.get_values(:id)
    |> Enum.any?(fn {_message, opts} -> opts[:constraint] == :unique end)
  end

  @doc """
  `changeset` with a `mismatch` error on `field` when `body` names an id there
  other than `id`.
  """
  @spec validate_matches_path(Changeset.t(), map(), atom(), Ecto.UUID.t()) ::
          Changeset.t()
  def validate_matches_path(changeset, body, field, id) do
    if matches_path?(body, field, id) do
      changeset
    else
      {message, opts} = @mismatch
      Changeset.add_error(changeset, field, message, opts)
    end
  end

  defp id_mismatch(_object, _path, nil), do: []

  defp id_mismatch(object, path, id) do
    if matches_path?(object, :id, id),
      do: [],
      else: [Errors.entry(path ++ [:id], @mismatch)]
  end

  defp matches_path?(body, field, id) do
    case Map.fetch(body, Atom.to_string(field)) do
      {:ok, value} -> uuid(value) == uuid(id)
      :error -> true
    end
  end
end
