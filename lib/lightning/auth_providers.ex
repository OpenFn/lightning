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

  @doc """
  A changeset over the sign-in provider's settings from `attrs`, the `name`,
  `discovery_url`, `client_id` and `client_secret`, on top of `existing` (or
  `nil` when none is set up). A `client_secret` left out keeps the stored
  one. `redirect_uri` is worked out from the instance's own URL and the name.
  """
  @spec change_provider(AuthConfig.t() | nil, map()) :: Ecto.Changeset.t()
  def change_provider(existing, attrs) do
    base =
      case existing do
        nil -> %AuthConfigForm{}
        config -> AuthConfigForm.from_auth_config(config)
      end

    base
    |> Map.merge(%{
      redirect_host: LightningWeb.Endpoint.url(),
      redirect_path_func: &"/authenticate/#{&1}/callback"
    })
    |> AuthConfigForm.change(attrs)
  end

  @doc """
  Checks a valid provider changeset against the provider itself, without
  saving: its discovery document must be fetched over HTTPS and name an
  authorization and a token endpoint. A failure is a `discovery_failed`
  error on `discovery_url`.
  """
  @spec test_provider(Ecto.Changeset.t()) :: Ecto.Changeset.t()
  def test_provider(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  def test_provider(changeset) do
    url = Ecto.Changeset.get_field(changeset, :discovery_url)

    case WellKnown.fetch(url) do
      {:ok, %WellKnown{authorization_endpoint: a, token_endpoint: t}}
      when is_binary(a) and is_binary(t) ->
        AuthConfigForm.validate_provider(changeset)

      {:ok, _incomplete} ->
        Ecto.Changeset.add_error(
          changeset,
          :discovery_url,
          "names no authorization or token endpoint",
          code: :discovery_failed
        )

      {:error, _reason} ->
        AuthConfigForm.validate_provider(changeset)
    end
  end

  @doc """
  Saves a tested provider changeset over `existing`, or as the instance's
  provider when `existing` is `nil`. The new settings apply to the next
  sign-in, under the new name; a renamed provider's old handler is dropped.
  """
  @spec put_provider(AuthConfig.t() | nil, Ecto.Changeset.t()) ::
          {:ok, AuthConfig.t()} | {:error, Ecto.Changeset.t()}
  def put_provider(existing, changeset) do
    attrs =
      changeset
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
        create(attrs)

      config ->
        with {:ok, saved} <- __MODULE__.update(config, attrs) do
          if config.name != saved.name, do: remove_handler(config.name)
          {:ok, saved}
        end
    end
  end

  @doc """
  Turns off single sign-on: drops the cached handler and deletes the provider.
  """
  @spec remove_provider(AuthConfig.t()) :: {:ok, AuthConfig.t()}
  def remove_provider(%AuthConfig{} = config) do
    remove_handler(config.name)
    {:ok, delete!(config)}
  end

  def delete!(model) do
    model |> Repo.delete!()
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
