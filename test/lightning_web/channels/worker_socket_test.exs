defmodule LightningWeb.WorkerSocketTest do
  use LightningWeb.ChannelCase, async: true

  import Lightning.TokenHelpers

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

    test "drops versions that aren't short strings" do
      assert {:ok, socket} =
               LightningWeb.WorkerSocket
               |> connect(%{
                 "token" => ws_worker_token(),
                 "worker_version" => %{"a" => "b"},
                 "api_version" => String.duplicate("1", 65)
               })

      assert %{worker_version: nil, api_version: nil} = socket.assigns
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

  describe "decoding large messages" do
    # Real size on purpose: this shape needs about 56,000,000 words to decode.
    test "decodes the costliest realistic message under max_frame_size" do
      options = websocket_options()
      message = step_complete(Jason.encode!(%{"rows" => csv_rows(173_453)}))

      assert byte_size(message) in 10_900_000..options[:max_frame_size]
      assert decoded?(options, message)
    end

    test "closes with 1009 when a message needs more than max_parse_heap_size" do
      # Only messages over limit / 16 bytes (625 here) get the capped heap.
      options = Keyword.put(websocket_options(), :max_parse_heap_size, 10_000)

      assert decoded?(
               options,
               step_complete(%{"rows" => List.duplicate(1, 500)})
             )

      refute decoded?(
               options,
               step_complete(%{"rows" => List.duplicate(%{}, 5_000)})
             )
    end
  end

  # The topic isn't joined, so an "unmatched topic" reply means it decoded.
  defp decoded?(options, message) do
    {:ok, state} =
      WorkerSocket.connect(%{
        endpoint: @endpoint,
        transport: :websocket,
        options: options,
        params: %{"token" => ws_worker_token(), "vsn" => "2.0.0"},
        connect_info: %{}
      })

    {:ok, state} = WorkerSocket.init(state)

    case WorkerSocket.handle_in({message, opcode: :text}, state) do
      {:reply, :error, {:text, reply}, _state} ->
        assert IO.iodata_to_binary(reply) =~ "unmatched topic"
        true

      {:stop, {:shutdown, :max_parse_heap_size}, {1009, _reason}, _state} ->
        false
    end
  end

  defp websocket_options do
    {_path, WorkerSocket, opts} =
      Enum.find(@endpoint.__sockets__(), &match?({_, WorkerSocket, _}, &1))

    Phoenix.Socket.Transport.load_config(
      Keyword.fetch!(opts, :websocket),
      Phoenix.Transports.WebSocket
    )
  end

  # Pass the output pre-encoded to send it as a string, as the worker does by
  # default: it then decodes to one cheap binary instead of many objects.
  defp step_complete(output) do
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

  defp csv_rows(count) do
    for i <- 0..(count - 1),
        do: ["#{i}", "A", "B", "2026-12-14", "#{rem(i, 7)}", "x", "y", "z"]
  end
end
