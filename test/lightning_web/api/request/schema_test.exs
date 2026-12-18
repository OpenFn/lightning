defmodule LightningWeb.API.Request.SchemaTest do
  use ExUnit.Case, async: true

  alias LightningWeb.API.Request.Schema

  # Three levels: a document, its items, and each item's one config.
  defmodule Config do
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field :code, LightningWeb.API.Types.Integer
    end

    def changeset(config, params),
      do: Ecto.Changeset.cast(config, params, [:code])
  end

  defmodule Item do
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field :id, LightningWeb.API.Types.UUID
      field :on, LightningWeb.API.Types.Boolean
      embeds_one :config, Config
    end

    def changeset(item, params) do
      item
      |> Ecto.Changeset.cast(params, [:id, :on])
      |> Ecto.Changeset.cast_embed(:config)
    end
  end

  defmodule Document do
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field :id, :binary_id, virtual: true
      field :name, :string
      embeds_many :items, Item
    end

    def changeset(document, params) do
      document
      |> Ecto.Changeset.cast(params, [:name])
      |> Ecto.Changeset.cast_embed(:items)
      |> Ecto.Changeset.validate_required(:name)
    end
  end

  @under [:data, :attributes]
  @uuid "6f1c5b0e-3f43-4f6e-9a57-1d3b8b3c2a10"

  defp entry(pointer, code, detail),
    do: %{pointer: "#/data/attributes" <> pointer, code: code, detail: detail}

  defp entries(params),
    do: params |> then(&Schema.read(Document, &1, @under)) |> elem(1)

  test "refuses a key the schema doesn't have, at every depth" do
    params = %{
      "name" => "w",
      "extra" => 1,
      "items" => [%{"id" => @uuid, "extra" => 2, "config" => %{"extra" => 3}}]
    }

    assert entries(params) == [
             entry("/extra", :unknown_key, "is not accepted"),
             entry("/items/0/extra", :unknown_key, "is not accepted"),
             entry("/items/0/config/extra", :unknown_key, "is not accepted")
           ]
  end

  test "a value that isn't the object or list the schema holds is a type entry where it was sent" do
    for {items, expected} <- [
          {"x", [entry("/items", :type, "is invalid")]},
          {[1, %{}], [entry("/items/0", :type, "is invalid")]},
          {[%{"config" => [1]}], [entry("/items/0/config", :type, "is invalid")]}
        ] do
      assert entries(%{"name" => "w", "items" => items}) == expected,
             inspect(items)
    end
  end

  test "takes only JSON types, and ids in lower case" do
    for {item, expected} <- [
          {%{"on" => "true"}, entry("/items/0/on", :type, "is invalid")},
          {%{"on" => 1}, entry("/items/0/on", :type, "is invalid")},
          {%{"config" => %{"code" => "5"}},
           entry("/items/0/config/code", :type, "is invalid")},
          {%{"config" => %{"code" => 5.0}},
           entry("/items/0/config/code", :type, "is invalid")},
          {%{"id" => String.upcase(@uuid)},
           entry("/items/0/id", :format, "must be written in lower case")},
          {%{"id" => "item-1"},
           entry("/items/0/id", :format, "is not a valid UUID")},
          {%{"id" => 1}, entry("/items/0/id", :type, "is invalid")}
        ] do
      assert entries(%{"name" => "w", "items" => [item]}) == [expected],
             inspect(item)
    end
  end

  test "answers the values the request sent that cast, string keys at every depth, a null left out" do
    params = %{
      "name" => "w",
      "items" => [
        %{"id" => @uuid, "on" => false, "config" => %{"code" => 201}},
        %{"on" => nil, "config" => nil}
      ]
    }

    assert Schema.read(Document, params, @under) ==
             {%{
                "name" => "w",
                "items" => [
                  %{"id" => @uuid, "on" => false, "config" => %{"code" => 201}},
                  %{}
                ]
              }, []}
  end

  test "fills the schema's virtual fields from data, which the client can't send" do
    assert {%{"name" => "w"}, []} =
             Schema.read(Document, %{"name" => "w"}, @under, %{id: @uuid})

    assert entries(%{"name" => "w", "id" => @uuid}) == [
             entry("/id", :unknown_key, "is not accepted")
           ]
  end
end
