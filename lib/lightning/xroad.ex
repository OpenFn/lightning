defmodule Lightning.XRoad do
  @moduledoc """
  Lightning's link to an X-Road Security Server: the instance's one setting,
  the directory of who is on the X-Road instance and what they offer, and a
  test of one service.

  The directory is cached for five minutes under the setting's id and
  `updated_at`, so a changed setting is never answered from an old cache.
  """
  import Ecto.Query, only: [from: 2]

  alias Lightning.Repo
  alias Lightning.XRoad.Client
  alias Lightning.XRoad.Id
  alias Lightning.XRoad.Messages
  alias Lightning.XRoad.Settings

  @cache :xroad_directory
  @ttl :timer.minutes(5)
  @concurrency 8
  @subsystem_timeout 35_000

  @type directory :: %{
          id: Ecto.UUID.t(),
          instance: String.t(),
          synced_at: DateTime.t(),
          members: [map()]
        }

  @type test_result :: %{
          ok: boolean(),
          message: String.t(),
          xroad_error_type: String.t() | nil,
          status: pos_integer() | nil,
          tested_at: DateTime.t()
        }

  @doc "The cache the directory is kept in; started by `Lightning.Application`."
  @spec cache() :: atom()
  def cache, do: @cache

  @doc "The instance's X-Road setting, or nil."
  @spec get_settings() :: Settings.t() | nil
  def get_settings, do: Repo.one(from(s in Settings, limit: 1))

  @doc """
  Makes or replaces the instance's X-Road setting. Answers whether it was
  `:created` or `:updated`; a replace that changes nothing writes nothing.

  A create that loses a race with another request making the setting is
  retried as a replace. A replace whose setting was deleted after it was read
  is `{:error, :concurrent_edit}`.
  """
  @spec save_settings(map()) ::
          {:ok, Settings.t(), :created | :updated}
          | {:error, Ecto.Changeset.t() | :concurrent_edit}
  def save_settings(attrs), do: save(attrs, true)

  defp save(attrs, retry?) do
    case get_settings() do
      nil -> create_settings(attrs, retry?)
      existing -> update_settings(existing, attrs)
    end
  end

  defp create_settings(attrs, retry?) do
    %Settings{}
    |> Settings.changeset(attrs)
    |> Ecto.Changeset.unique_constraint(:singleton)
    |> Repo.insert()
    |> case do
      {:ok, settings} ->
        {:ok, settings, :created}

      {:error, %{errors: [singleton: _taken]}} when retry? ->
        save(attrs, false)

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp update_settings(existing, attrs) do
    existing
    |> Settings.changeset(attrs)
    |> Repo.update(stale_error_field: :id)
    |> case do
      {:ok, settings} ->
        {:ok, settings, :updated}

      {:error, %{errors: [id: {_message, [stale: true]}]}} ->
        {:error, :concurrent_edit}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Everyone on the X-Road instance, with each subsystem's services, as the
  Security Server lists them. `refresh: true` skips the cache.

  A subsystem whose calls fail is kept, with no services and an `error`. When
  `listClients` itself fails there is no directory:
  `{:error, :security_server_unreachable}`.
  """
  @spec directory(keyword()) ::
          {:ok, directory()}
          | {:error, :not_found | :security_server_unreachable}
  def directory(opts \\ []) do
    with {:ok, settings} <- fetch_settings() do
      key = {settings.id, settings.updated_at}

      case not Keyword.get(opts, :refresh, false) && cached(key) do
        {:ok, directory} ->
          {:ok, directory}

        _miss ->
          with {:ok, directory} <- build_directory(settings) do
            Cachex.put(@cache, key, directory, expire: @ttl)
            {:ok, directory}
          end
      end
    end
  end

  @doc """
  Tests one service: checks OpenFn's subsystem is granted it, then sends one
  `GET` to its first `GET` endpoint with a plain path, if it has one. Never
  sends any other method. Whatever the far side answers is a result, not an
  error.
  """
  @spec test_connection(Id.t()) :: {:ok, test_result()} | {:error, :not_found}
  def test_connection(%Id{service_code: code} = service) when is_binary(code) do
    with {:ok, settings} <- fetch_settings() do
      {:ok, run_test(settings, service)}
    end
  end

  defp fetch_settings do
    case get_settings() do
      nil -> {:error, :not_found}
      settings -> {:ok, settings}
    end
  end

  defp cached(key) do
    case Cachex.get(@cache, key) do
      {:ok, nil} -> :miss
      {:ok, directory} -> {:ok, directory}
      _error -> :miss
    end
  end

  defp seen(settings) do
    settings |> Settings.seen_changeset(DateTime.utc_now()) |> Repo.update()
  end

  ## The directory

  defp build_directory(settings) do
    case Client.list_clients(settings) do
      {:ok, entries} ->
        seen(settings)
        synced_at = DateTime.utc_now() |> DateTime.truncate(:second)

        {:ok,
         %{
           id: settings.id,
           instance: settings.instance,
           synced_at: synced_at,
           members: members(settings, entries)
         }}

      {:error, _reason} ->
        {:error, :security_server_unreachable}
    end
  end

  defp members(settings, entries) do
    own = Settings.client_id(settings)

    subsystems =
      entries
      |> Enum.filter(&(&1.object_type == "SUBSYSTEM"))
      |> Enum.reject(&(subsystem_path(&1) == own))
      |> Enum.uniq_by(&subsystem_path/1)

    services = services_by_subsystem(settings, subsystems)

    names =
      for %{object_type: "MEMBER"} = m <- entries,
          into: %{},
          do: {{m.member_class, m.member_code}, m.name}

    subsystems
    |> Enum.group_by(&{&1.member_class, &1.member_code})
    |> Enum.map(fn {{class, code} = key, subs} ->
      name = Map.get(names, key) || hd(subs).name || code

      %{
        id: "#{class}/#{code}",
        name: name,
        member_class: class,
        member_code: code,
        subsystems:
          subs
          |> Enum.sort_by(& &1.subsystem_code)
          |> Enum.map(
            &subsystem(&1, name, Map.fetch!(services, subsystem_path(&1)))
          )
      }
    end)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
  end

  defp subsystem(entry, member_name, result) do
    description = if entry.name not in [nil, member_name], do: entry.name

    case result do
      {:ok, services} ->
        %{
          code: entry.subsystem_code,
          description: description,
          services: services
        }

      {:error, message} ->
        %{
          code: entry.subsystem_code,
          description: description,
          services: [],
          error: message
        }
    end
  end

  defp services_by_subsystem(settings, subsystems) do
    subsystems
    |> Task.async_stream(&services(settings, &1),
      max_concurrency: @concurrency,
      timeout: @subsystem_timeout,
      on_timeout: :kill_task,
      ordered: true
    )
    |> Enum.zip(subsystems)
    |> Map.new(fn
      {{:ok, result}, sub} ->
        {subsystem_path(sub), result}

      {{:exit, _reason}, sub} ->
        {subsystem_path(sub), {:error, Messages.describe(:timeout)}}
    end)
  end

  defp services(settings, entry) do
    {:ok, id} =
      Id.parse_subsystem(subsystem_path(entry))

    listed = Task.async(fn -> Client.list_methods(settings, id) end)
    allowed = Task.async(fn -> Client.allowed_methods(settings, id) end)

    with {:ok, listed} <- Task.await(listed, :infinity),
         {:ok, allowed} <- Task.await(allowed, :infinity) do
      granted = MapSet.new(allowed, & &1["service_code"])

      {:ok,
       listed
       |> Enum.filter(&Id.part?(&1["service_code"]))
       |> Enum.uniq_by(& &1["service_code"])
       |> Task.async_stream(&service(settings, id, &1, granted),
         max_concurrency: 4,
         timeout: :infinity
       )
       |> Enum.map(fn {:ok, service} -> service end)
       |> Enum.sort_by(& &1.code)}
    else
      {:error, reason} -> {:error, Messages.describe(reason)}
    end
  end

  defp service(settings, subsystem, listed, granted) do
    code = listed["service_code"]
    info = open_api_info(settings, %{subsystem | service_code: code}, listed)

    %{
      code: code,
      name: info[:title] || code,
      description: info[:description],
      methods: methods(listed["endpoint_list"]),
      built_with_openfn: false,
      allowed: MapSet.member?(granted, code)
    }
  end

  defp open_api_info(settings, id, %{"service_type" => type})
       when is_binary(type) do
    if String.upcase(type) in ["OPENAPI", "OPENAPI3"] do
      case Client.open_api_info(settings, id) do
        {:ok, info} -> info
        {:error, _reason} -> %{}
      end
    else
      %{}
    end
  end

  defp open_api_info(_settings, _id, _listed), do: %{}

  defp methods(endpoints) when is_list(endpoints) do
    for %{"method" => method, "path" => path} <- endpoints,
        is_binary(method) and is_binary(path) do
      if(method == "*", do: "ANY", else: method) <> " " <> path
    end
  end

  defp methods(_endpoints), do: []

  defp subsystem_path(entry),
    do:
      Enum.join(
        [
          entry.instance,
          entry.member_class,
          entry.member_code,
          entry.subsystem_code
        ],
        "/"
      )

  ## The connection test

  defp run_test(settings, service) do
    subsystem = %{service | service_code: nil}

    case Client.allowed_methods(settings, subsystem) do
      {:ok, granted} ->
        seen(settings)

        case Enum.find(granted, &(&1["service_code"] == service.service_code)) do
          nil ->
            result(false, Messages.not_granted(), nil, 200)

          found ->
            call_service(settings, service, first_get(found))
        end

      {:error, reason} ->
        refused(reason)
    end
  end

  defp call_service(_settings, _service, nil),
    do: result(true, Messages.granted_without_get(), nil, 200)

  defp call_service(settings, service, path) do
    case Client.get(settings, service, path) do
      {:ok, status} when status < 500 ->
        result(true, Messages.answered(status), nil, status)

      {:ok, status} ->
        result(false, Messages.failed(status), nil, status)

      {:error, reason} ->
        refused(reason)
    end
  end

  defp first_get(%{"endpoint_list" => endpoints}) when is_list(endpoints) do
    Enum.find_value(endpoints, fn
      %{"method" => "GET", "path" => path} ->
        if Client.plain_path?(path), do: path

      _other ->
        nil
    end)
  end

  defp first_get(_service), do: nil

  defp refused({:xroad, type, _message, status} = reason),
    do: result(false, Messages.describe(reason), type, status)

  defp refused({:http, status} = reason),
    do: result(false, Messages.describe(reason), nil, status)

  defp refused(reason), do: result(false, Messages.describe(reason), nil, nil)

  defp result(ok, message, type, status) do
    %{
      ok: ok,
      message: message,
      xroad_error_type: type,
      status: status,
      tested_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }
  end
end
