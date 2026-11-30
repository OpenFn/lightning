defmodule Lightning.XRoad.Settings do
  @moduledoc """
  The instance's one X-Road setting: the Security Server Lightning calls, and
  OpenFn's client id there (`instance`, `member_class`, `member_code`,
  `subsystem_code`), which every call sends as `X-Road-Client`.

  `tls_cert` and `tls_key` are an optional client certificate presented to the
  Security Server. The key is encrypted at rest and redacted, and a changeset
  that leaves it out keeps the stored one.
  """
  use Lightning.Schema

  alias Lightning.XRoad.Id

  @type t :: %__MODULE__{
          __meta__: Ecto.Schema.Metadata.t(),
          id: Ecto.UUID.t() | nil,
          security_server_url: String.t() | nil,
          instance: String.t() | nil,
          member_class: String.t() | nil,
          member_code: String.t() | nil,
          subsystem_code: String.t() | nil,
          member_name: String.t() | nil,
          tls_cert: String.t() | nil,
          tls_key: String.t() | nil,
          last_seen_at: DateTime.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "xroad_settings" do
    field :security_server_url, :string
    field :instance, :string
    field :member_class, :string
    field :member_code, :string
    field :subsystem_code, :string
    field :member_name, :string
    field :tls_cert, :string
    field :tls_key, Lightning.Encrypted.Binary, redact: true
    field :last_seen_at, :utc_datetime

    field :client_id, :string, virtual: true

    timestamps()
  end

  @doc """
  Checks a setting as a client sends it: `security_server_url`, `client_id`
  as `INSTANCE/CLASS/MEMBER/SUBSYSTEM`, `member_name`, and an optional
  `tls_cert` with its `tls_key`. A certificate needs a key, sent now or stored
  before, and a key needs a certificate.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(%__MODULE__{} = settings, attrs) do
    settings
    |> Map.put(:client_id, client_id(settings))
    |> cast(attrs, [
      :security_server_url,
      :client_id,
      :member_name,
      :tls_cert,
      :tls_key
    ])
    |> validate_required([:security_server_url, :client_id, :member_name])
    |> validate_length(:member_name, max: 255)
    |> validate_length(:security_server_url, max: 255)
    |> validate_change(:security_server_url, fn field, url ->
      if url?(url),
        do: [],
        else: [{field, {"is not an http or https URL", code: :format}}]
    end)
    |> put_client_id()
    |> validate_change(:tls_cert, fn field, pem ->
      if pem_of?(pem, :Certificate),
        do: [],
        else: [{field, {"is not a PEM certificate", code: :format}}]
    end)
    |> validate_change(:tls_key, fn field, pem ->
      if pem_of?(pem, :key),
        do: [],
        else: [{field, {"is not a PEM private key", code: :format}}]
    end)
    |> validate_pair()
  end

  @doc "OpenFn's client id, `INSTANCE/CLASS/MEMBER/SUBSYSTEM`, or nil."
  @spec client_id(t()) :: String.t() | nil
  def client_id(%__MODULE__{instance: nil}), do: nil

  def client_id(%__MODULE__{} = s),
    do:
      Enum.join(
        [s.instance, s.member_class, s.member_code, s.subsystem_code],
        "/"
      )

  @doc "Stamps when the Security Server last answered."
  @spec seen_changeset(t(), DateTime.t()) :: Ecto.Changeset.t()
  def seen_changeset(%__MODULE__{} = settings, at),
    do: change(settings, last_seen_at: DateTime.truncate(at, :second))

  defp url?(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, query: nil, fragment: nil}}
      when scheme in ["https", "http"] and is_binary(host) and host != "" ->
        true

      _invalid ->
        false
    end
  end

  defp put_client_id(changeset) do
    case fetch_change(changeset, :client_id) do
      {:ok, value} ->
        case Id.parse_subsystem(value) do
          {:ok, id} ->
            change(changeset,
              instance: id.instance,
              member_class: id.member_class,
              member_code: id.member_code,
              subsystem_code: id.subsystem_code
            )

          :error ->
            add_error(
              changeset,
              :client_id,
              "is not INSTANCE/CLASS/MEMBER/SUBSYSTEM",
              code: :format
            )
        end

      :error ->
        changeset
    end
  end

  defp pem_of?(pem, kind) do
    case :public_key.pem_decode(pem) do
      [{type, _der, :not_encrypted} | _rest] ->
        if kind == :key, do: key_type?(type), else: type == kind

      _none_or_encrypted ->
        false
    end
  rescue
    _malformed -> false
  end

  defp key_type?(type),
    do: type in [:RSAPrivateKey, :ECPrivateKey, :PrivateKeyInfo]

  defp validate_pair(changeset) do
    cert = get_field(changeset, :tls_cert)
    key = get_field(changeset, :tls_key)

    cond do
      changeset.errors[:tls_cert] || changeset.errors[:tls_key] ->
        changeset

      cert && is_nil(key) ->
        add_error(changeset, :tls_key, "is needed with tls_cert",
          code: :required
        )

      key && is_nil(cert) ->
        add_error(changeset, :tls_cert, "is needed with tls_key",
          code: :required
        )

      true ->
        changeset
    end
  end
end
