defmodule Lightning.AuthProviders do
  @moduledoc """
  Context module for dealing with external Auth Providers.
  """
  import Ecto.Query

  alias Lightning.AuthProviders.AuthConfig
  alias Lightning.AuthProviders.AuthConfigForm
  alias Lightning.AuthProviders.Handler
  alias Lightning.AuthProviders.Store
  alias Lightning.AuthProviders.WellKnown
  alias Lightning.Repo

  @spec get_existing() :: AuthConfig.t() | nil
  def get_existing do
    from(ap in AuthConfig) |> Repo.one()
  end

  @spec get_existing(name :: String.t()) :: AuthConfig.t() | nil
  def get_existing(name) do
    from(ap in AuthConfig, where: ap.name == ^name) |> Repo.one()
  end

  def new do
    %AuthConfig{}
  end

  def create(attrs) do
    %AuthConfig{}
    |> AuthConfig.changeset(attrs)
    |> Repo.insert()
  end

  def update(model, attrs) do
    with {:ok, model} <- model |> AuthConfig.changeset(attrs) |> Repo.update() do
      # Drop the handler from the cache, forcing it to be reinitialised
      # next time it's requested.
      create_handler(model)

      {:ok, model}
    end
  end

  def delete!(model) do
    model |> Repo.delete!()
  end

  @api_fields ~w(name discovery_url client_id client_secret)

  @doc """
  Checks a sign-in provider's settings as the API takes them: `name`,
  `discovery_url`, `client_id` and `client_secret`, which keeps the stored one
  when left out. `redirect_uri` is built from the instance's own URL and the
  name. When the fields are valid it also fetches the discovery document, and
  a document that can't be fetched is a `:discovery_failed` error at
  `discovery_url`. Saves nothing.
  """
  @spec check_config(AuthConfig.t() | nil, map()) :: Ecto.Changeset.t()
  def check_config(existing, params) do
    base =
      case existing do
        nil -> %AuthConfigForm{}
        config -> AuthConfigForm.from_auth_config(config)
      end

    changeset =
      %{
        base
        | redirect_host: LightningWeb.Endpoint.url(),
          redirect_path_func: &"/authenticate/#{&1}/callback"
      }
      |> AuthConfigForm.change(Map.take(params, @api_fields))

    if changeset.valid?,
      do: AuthConfigForm.validate_provider(changeset),
      else: changeset
  end

  @doc """
  Sets up the instance's sign-in provider, or replaces the one there is, from a
  changeset `check_config/2` passed. Answers `{:ok, config, :created}` or
  `{:ok, config, :replaced}`.
  """
  @spec put_config(AuthConfig.t() | nil, Ecto.Changeset.t()) ::
          {:ok, AuthConfig.t(), :created | :replaced}
          | {:error, Ecto.Changeset.t()}
  def put_config(existing, %Ecto.Changeset{valid?: true} = checked) do
    attrs =
      checked
      |> Ecto.Changeset.apply_changes()
      |> Map.take([
        :name,
        :discovery_url,
        :client_id,
        :client_secret,
        :redirect_uri
      ])

    case existing do
      nil ->
        with {:ok, config} <- create(attrs), do: {:ok, config, :created}

      config ->
        with {:ok, updated} <- __MODULE__.update(config, attrs) do
          if updated.name != config.name, do: remove_handler(config.name)
          {:ok, updated, :replaced}
        end
    end
  end

  @doc "Removes the sign-in provider and its cached handler at once."
  @spec remove_config(AuthConfig.t()) :: AuthConfig.t()
  def remove_config(%AuthConfig{} = config) do
    remove_handler(config.name)
    delete!(config)
  end

  @spec get_handler(name :: String.t()) ::
          {:ok, Handler.t()} | {:error, term()}
  def get_handler(name) do
    store_impl().get_handler(name, &find_and_build/1)
  end

  @spec get_handlers() ::
          {:ok, [Handler.t()]}
  def get_handlers do
    store_impl().get_handlers()
  end

  @spec create_handler(handler_or_config :: Handler.t() | AuthConfig.t()) ::
          {:ok, Handler.t()} | {:error, term()}
  def create_handler(%AuthConfig{name: name} = config) do
    with {:ok, handler} <- Handler.from_model(config) do
      store_impl().put_handler(name, handler)
    end
  end

  def create_handler(%Handler{name: name} = handler) do
    store_impl().put_handler(name, handler)
  end

  @spec remove_handler(name_or_handler :: String.t() | Handler.t()) ::
          {:ok, true}
  def remove_handler(%Handler{name: name}) do
    remove_handler(name)
  end

  def remove_handler(name) when is_binary(name) do
    store_impl().remove_handler(name)
  end

  def build_handler(name, opts) do
    opts =
      Keyword.new(opts, fn
        {:discovery_url, v} -> {:wellknown, WellKnown.fetch!(v)}
        {k, v} -> {k, v}
      end)

    Handler.new(name, opts)
  end

  defp find_and_build(name) do
    get_existing(name)
    |> Handler.from_model()
  end

  @spec store_impl() :: Store
  defp store_impl do
    Application.get_env(
      :lightning,
      :auth_providers_store,
      Store
    )
  end
end
