defmodule LightningWeb.WorkerSocketTest do
  # Not async: decoding a large message briefly needs hundreds of MB.
  use LightningWeb.ChannelCase, async: false

  import Lightning.Factories
  import Lightning.TokenHelpers

  alias Lightning.Accounts
  alias LightningWeb.UserSocket
  alias LightningWeb.WorkerSocket

  describe "connect" do
    test "without a valid token" do
      assert LightningWeb.WorkerSocket |> connect(%{}) == {:error, :unauthorized}

      assert LightningWeb.WorkerSocket |> connect(%{token: "foo"}) ==
               {:error, :unauthorized}
    end

    test "with a valid token" do
      bearer = ws_worker_token()

      assert {:ok, socket} =
               LightningWeb.WorkerSocket
               |> connect(%{
                 token: bearer,
                 worker_version: "1.5.0",
                 api_version: "1.1"
               })

      assert %{token: ^bearer, worker_version: "1.5.0", api_version: "1.1"} =
               socket.assigns
    end

    # THE ws-worker compatibility guard, at the surface a worker actually meets, and
    # with its twin in test/lightning/workers/worker_token_test.exs the most
    # important test in this suite. A real worker token carries worker_id, iat
    # and iss and NO nbf — so nbf must never join @worker_token_claims, because
    # doing that goes green in CI and disconnects every deployed worker.
    test "with a token shaped exactly like @openfn/ws-worker 1.27.4's" do
      socket =
        LightningWeb.WorkerSocket
        |> connect(%{
          token: ws_worker_token(),
          worker_version: "1.27.4",
          api_version: "1.2"
        })
        |> assert_accepted(
          "WorkerSocket.connect/2 refused the exact claim set every worker in the " <>
            "field sends. Shipping this disconnects every deployed worker."
        )

      assert %{
               "worker_id" => "curly-parrot-jumps",
               "iss" => "urn:openfn:worker"
             } = socket.assigns.claims

      # The other half of the guard: what just connected carries no nbf.
      refute Map.has_key?(socket.assigns.claims, "nbf")
    end
  end

  # Each message goes to a topic the socket hasn't joined, through the socket's
  # own transport callbacks and the endpoint's websocket options: a reply of
  # "unmatched topic" shows it was decoded.
  describe "decoding large messages" do
    test "decodes a 3.65 MB message that the user and LiveView sockets refuse" do
      message = step_complete(%{"rows" => records(20_000)}, :string)
      assert byte_size(message) > 3_600_000

      assert decoded?(WorkerSocket, worker_params(), message)

      # Both keep Phoenix's default limit. (Their 1 MB max_frame_size would
      # refuse this message first.)
      token =
        Phoenix.Token.encrypt(
          @endpoint,
          "user socket",
          Accounts.generate_user_session_token(insert(:user))
        )

      refute decoded?(UserSocket, %{"token" => token, "vsn" => "2.0.0"}, message)
      refute decoded?(Phoenix.LiveView.Socket, %{"vsn" => "2.0.0"}, message)
    end

    # Rows of short strings, as an escaped string, needed the most memory of
    # the realistic shapes measured: about 56,000,000 words.
    test "decodes the costliest realistic message under max_frame_size" do
      message = step_complete(%{"rows" => csv_rows(173_453)}, :string)

      assert byte_size(message) in 10_900_000..max_frame_size()
      assert decoded?(WorkerSocket, worker_params(), message)
    end

    # 10.8 MB of empty objects needs about 81,000,000 words. If decoding them
    # gets cheaper, this needs a denser message, not a lower limit.
    test "closes with 1009 when a message needs more than the limit" do
      message = step_complete(%{"rows" => List.duplicate(%{}, 3_600_000)}, :json)

      assert byte_size(message) < max_frame_size()
      refute decoded?(WorkerSocket, worker_params(), message)
    end
  end

  defp worker_params, do: %{"token" => ws_worker_token(), "vsn" => "2.0.0"}

  # Connects as the endpoint's websocket transport would and says whether
  # `message` was decoded (true) or refused for needing more than
  # max_parse_heap_size (false).
  defp decoded?(handler, params, message) do
    {:ok, state} =
      handler.connect(%{
        endpoint: @endpoint,
        transport: :websocket,
        options: websocket_options(handler),
        params: params,
        connect_info: %{}
      })

    {:ok, state} = handler.init(state)

    case handler.handle_in({message, opcode: :text}, state) do
      {:reply, :error, {:text, reply}, _state} ->
        assert IO.iodata_to_binary(reply) =~ "unmatched topic"
        true

      {:stop, {:shutdown, :max_parse_heap_size}, {1009, _reason}, _state}
      when handler == WorkerSocket ->
        false

      {:stop, {:shutdown, :max_parse_heap_size}, _state}
      when handler != WorkerSocket ->
        false
    end
  end

  defp websocket_options(handler) do
    {_path, ^handler, opts} =
      Enum.find(@endpoint.__sockets__(), &match?({_, ^handler, _}, &1))

    Phoenix.Socket.Transport.load_config(
      Keyword.fetch!(opts, :websocket),
      Phoenix.Transports.WebSocket
    )
  end

  defp max_frame_size,
    do: Keyword.fetch!(websocket_options(WorkerSocket), :max_frame_size)

  # A step:complete as a worker sends it: the output as an escaped JSON string
  # (the default) or as JSON.
  defp step_complete(output, form) do
    output = if form == :string, do: Jason.encode!(output), else: output

    Jason.encode!([
      "1",
      "2",
      "run:not-joined",
      "step:complete",
      %{
        "step_id" => "s",
        "job_id" => "j",
        "reason" => "success",
        "output_dataclip" => output
      }
    ])
  end

  defp records(count) do
    for i <- 0..(count - 1) do
      %{
        id: i,
        patient_id: "P-#{100_000 + i}",
        name: "Person #{i}",
        age: rem(i, 90),
        weight: 60.5 + rem(i, 30),
        visit: %{date: "2026-12-14", facility: "F-#{rem(i, 500)}"},
        tags: ["a", "b", "c"]
      }
    end
  end

  defp csv_rows(count) do
    for i <- 0..(count - 1),
        do: ["#{i}", "A", "B", "2026-12-14", "#{rem(i, 7)}", "x", "y", "z"]
  end
end
