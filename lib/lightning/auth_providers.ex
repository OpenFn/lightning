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
  A changeset for the instance's sign-in provider as the API sets it: the
  name, discovery URL, client id and secret, with `redirect_uri` worked out
  from the name on this instance's own URL. A secret left out keeps the one
  `existing` holds, so a replace needn't resend it.
  """
  @spec api_changeset(AuthConfig.t() | nil, map()) :: Ecto.Changeset.t()
  def api_changeset(existing, attrs) do
    form_model = %{
      AuthConfigForm.from_auth_config(existing || %AuthConfig{})
      | redirect_host: LightningWeb.Endpoint.url(),
        redirect_path_func: &"/authenticate/#{&1}/callback"
    }

    attrs =
      case existing do
        %AuthConfig{client_secret: secret} when is_binary(secret) ->
          Map.put_new(attrs, "client_secret", secret)

        _none ->
          attrs
      end

    AuthConfigForm.change(form_model, attrs)
  end

  @doc """
  Fetches the discovery document a valid changeset names and checks it has
  an authorization and a token endpoint, without saving anything. An error
  is added at `discovery_url`, coded `discovery_failed`, or `format` for a
  plain HTTP URL.
  """
  @spec check_discovery(Ecto.Changeset.t()) :: Ecto.Changeset.t()
  def check_discovery(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  def check_discovery(changeset) do
    url = Ecto.Changeset.get_field(changeset, :discovery_url)

    case WellKnown.fetch(url) do
      {:ok, %WellKnown{authorization_endpoint: a, token_endpoint: t}}
      when is_binary(a) and is_binary(t) ->
        AuthConfigForm.validate_provider(changeset)

      {:ok, _incomplete} ->
        Ecto.Changeset.add_error(
          changeset,
          :discovery_url,
          "has no authorization or token endpoint",
          code: :discovery_failed
        )

      {:error, _reason} ->
        AuthConfigForm.validate_provider(changeset)
    end
  end

  @doc """
  Saves the sign-in provider from a checked changeset, creating it or
  replacing `existing`, and refreshes the cached handler. A rename drops the
  handler cached under the old name.
  """
  @spec put_config(AuthConfig.t() | nil, Ecto.Changeset.t()) ::
          {:ok, AuthConfig.t()} | {:error, Ecto.Changeset.t()}
  def put_config(existing, changeset) do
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

      %AuthConfig{name: old_name} = model ->
        with {:ok, updated} <- __MODULE__.update(model, attrs) do
          if old_name != updated.name, do: remove_handler(old_name)
          {:ok, updated}
        end
    end
  end

  @doc "Turns single sign-on off at once."
  @spec remove_config(AuthConfig.t()) :: :ok
  def remove_config(%AuthConfig{name: name} = model) do
    remove_handler(name)
    delete!(model)
    :ok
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
