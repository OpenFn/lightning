defmodule LightningWeb.API.RequestSpecTest do
  use ExUnit.Case, async: true

  alias LightningWeb.API.RequestSpec
  alias OpenApiSpex.Schema

  @create "createProjectWorkflow"
  @under [:data, :attributes]
  @uuid "6f1c5b0e-3f43-4f6e-9a57-1d3b8b3c2a10"

  defp entry(pointer, code, detail),
    do: %{pointer: "#/data/attributes" <> pointer, code: code, detail: detail}

  defp validate(attributes),
    do: RequestSpec.validate(@create, attributes, @under)

  defp job(overrides \\ %{}),
    do:
      Map.merge(
        %{"id" => @uuid, "name" => "Job 1", "body" => "fn(s => s)"},
        overrides
      )

  # Which OpenApiSpex reason each keyword can produce. A keyword missing here
  # fails the test below, so a new one is a decision, not a 500.
  @reasons %{
    type: [:invalid_type],
    nullable: [:null_value],
    enum: [:invalid_enum],
    format: [:invalid_format],
    pattern: [:invalid_format],
    maxLength: [:max_length],
    minLength: [:min_length],
    minimum: [:minimum],
    maximum: [:maximum],
    maxItems: [:max_items],
    minItems: [:min_items]
  }

  # Read by the validator itself, never by the cast.
  @structural [:properties, :required, :additionalProperties, :items]
  @prose [:description, :example, :default, :title]

  defp keywords(%Schema{} = schema) do
    own =
      for {key, value} <- Map.from_struct(schema),
          value not in [nil, false, []],
          key not in (@structural ++ @prose ++ [:extensions]),
          do: key

    nested =
      Enum.flat_map(Map.values(schema.properties || %{}), &keywords/1) ++
        keywords(schema.items) ++ keywords(schema.additionalProperties)

    own ++ nested
  end

  defp keywords(_not_a_schema), do: []

  test "answers every reason the validated request bodies can produce with a code" do
    for operation_id <- RequestSpec.operation_ids(),
        keyword <-
          operation_id |> RequestSpec.body_schema() |> keywords() |> Enum.uniq() do
      reasons =
        Map.get(@reasons, keyword) ||
          flunk(
            "#{operation_id} uses #{keyword}, which no OpenApiSpex reason is listed for here"
          )

      assert reasons -- RequestSpec.reasons() == [],
             "#{operation_id} uses #{keyword}, whose #{inspect(reasons)} has no code"
    end
  end

  test "refuses every key the spec doesn't have, at every depth, beside the other errors" do
    attributes = %{
      "name" => "w",
      "state" => "live",
      "concurrency" => "x",
      "triggers" => [
        %{
          "id" => @uuid,
          "weight" => 1,
          "webhook_response_config" => %{"bogus" => 1, "success_code" => "abc"}
        }
      ]
    }

    assert Enum.sort(validate(attributes)) ==
             Enum.sort([
               entry("/state", :unknown_key, "is not accepted"),
               entry("/triggers/0/weight", :unknown_key, "is not accepted"),
               entry(
                 "/triggers/0/webhook_response_config/bogus",
                 :unknown_key,
                 "is not accepted"
               ),
               entry("/concurrency", :type, "is invalid"),
               entry(
                 "/triggers/0/webhook_response_config/success_code",
                 :type,
                 "is invalid"
               )
             ])
  end

  test "names every key the spec requires that is missing or null, beside the other errors" do
    attributes = %{"jobs" => [%{"id" => @uuid, "name" => nil, "adaptor" => 5}]}

    assert Enum.sort(validate(attributes)) ==
             Enum.sort([
               entry("/name", :required, "can't be blank"),
               entry("/jobs/0/body", :required, "can't be blank"),
               entry("/jobs/0/name", :required, "can't be blank"),
               entry("/jobs/0/adaptor", :type, "is invalid")
             ])
  end

  test "holds each value of a map keyed by the client, as positions is by id, to its schema" do
    attributes = %{
      "name" => "w",
      "positions" => %{
        @uuid => %{"x" => 1},
        "other" => %{"x" => 1, "y" => "two", "z" => 3}
      }
    }

    assert Enum.sort(validate(attributes)) ==
             Enum.sort([
               entry("/positions/#{@uuid}/y", :required, "can't be blank"),
               entry("/positions/other/z", :unknown_key, "is not accepted"),
               entry("/positions/other/y", :type, "is invalid")
             ])
  end

  test "a value that isn't the object or list the spec holds is a type entry where it was sent" do
    for {attributes, expected} <- [
          {%{"jobs" => "x"}, entry("/jobs", :type, "is invalid")},
          {%{"jobs" => [1, job()]}, entry("/jobs/0", :type, "is invalid")},
          {%{"triggers" => [%{"id" => @uuid, "webhook_response_config" => [1]}]},
           entry("/triggers/0/webhook_response_config", :type, "is invalid")}
        ] do
      assert validate(Map.put(attributes, "name", "w")) == [expected],
             inspect(attributes)
    end
  end

  test "codes a value outside an enum, a pattern, a length or a bound" do
    for {attributes, expected} <- [
          {%{"triggers" => [%{"id" => @uuid, "type" => "email"}]},
           entry("/triggers/0/type", :not_allowed, "is invalid")},
          {%{"jobs" => [job(%{"id" => String.upcase(@uuid)})]},
           entry("/jobs/0/id", :format, "must be written in lower case")},
          {%{"jobs" => [job(%{"id" => "job-1"})]},
           entry("/jobs/0/id", :format, "is not a valid UUID")},
          {%{"jobs" => [job(%{"name" => String.duplicate("j", 101)})]},
           entry("/jobs/0/name", :too_long, "should be at most 100 character(s)")},
          {%{"concurrency" => 0},
           entry(
             "/concurrency",
             :out_of_range,
             "must be greater than or equal to 1"
           )}
        ] do
      assert validate(Map.put(attributes, "name", "w")) == [expected],
             inspect(attributes)
    end
  end

  test "passes what the spec allows, a boolean or an integer written as a string and null where the spec allows it included" do
    assert validate(%{
             "name" => "w",
             "concurrency" => "5",
             "enable_job_logs" => "false",
             "positions" => nil,
             "jobs" => [job(%{"adaptor" => nil})]
           }) == []
  end
end
