defmodule LightningWeb.RunChannelTest do
  use LightningWeb.ChannelCase, async: true

  alias Lightning.Extensions.UsageLimiting.Context
  alias Lightning.Invocation.Dataclip
  alias Lightning.Invocation.Step
  alias Lightning.Workers
  alias Lightning.Workflows

  import Ecto.Query
  import Lightning.AdaptorTestHelpers
  import Lightning.Factories
  import Lightning.TestUtils
  import Lightning.TokenHelpers
  import Lightning.Utils.Maps, only: [stringify_keys: 1]

  setup do
    Mox.verify_on_exit!()

    Mox.stub(Lightning.Extensions.MockUsageLimiter, :check_limits, fn _context ->
      :ok
    end)

    Mox.stub(
      Lightning.Extensions.MockUsageLimiter,
      :limit_action,
      fn _action, _context ->
        :ok
      end
    )

    Mox.stub(Lightning.MockConfig, :default_max_run_duration, fn -> 1 end)

    :ok
  end

  describe "joining" do
    test "without providing a token" do
      assert LightningWeb.WorkerSocket
             |> socket("socket_id", %{})
             |> subscribe_and_join(LightningWeb.WorkerChannel, "worker:queue") ==
               {:error, %{reason: "unauthorized"}}
    end
  end

  describe "joining the run:* channel" do
    setup :create_socket

    test "rejects joining when the token isn't valid", %{socket: socket} do
      assert {:error, %{reason: "unauthorized"}} =
               socket
               |> subscribe_and_join(LightningWeb.RunChannel, "run:123")

      assert {:error, %{reason: "unauthorized"}} =
               socket
               |> subscribe_and_join(
                 LightningWeb.RunChannel,
                 "run:123",
                 %{"token" => "invalid"}
               )

      # A valid token, but the id doesn't match the channel name
      id = Ecto.UUID.generate()
      other_id = Ecto.UUID.generate()

      bearer =
        Workers.generate_run_token(%{id: id}, %{
          run_timeout_ms: 1000
        })

      assert {:error, %{reason: "unauthorized"}} =
               socket
               |> subscribe_and_join(
                 LightningWeb.RunChannel,
                 "run:#{other_id}",
                 %{"token" => bearer}
               )
    end

    # The channel only ever says "unauthorized", which cannot tell "refused for
    # nbf" apart from "refused because the claim set is not a run token's", so
    # this test and the next each name the verifier's own reason as well.
    test "rejects a WorkerToken claim set signed with the run signer", %{
      socket: socket
    } do
      {:ok, bearer, _} =
        Workers.WorkerToken.generate_and_sign(
          %{
            "nbf" =>
              DateTime.utc_now()
              |> DateTime.add(5, :second)
              |> DateTime.to_unix()
          },
          Lightning.Config.run_token_signer()
        )

      # Positive control on the same signer and the same context: a genuine run
      # token is accepted here, so the refusal below is about the claim set and
      # not about the signer or the context being wrong.
      "123"
      |> valid_run_claims()
      |> raw_run_token()
      |> Workers.verify_run_token(%{id: "123"})
      |> assert_accepted(
        "positive control: the run signer refused a genuine run token, so the WorkerToken " <>
          "refusal below says nothing about its claim set."
      )

      bearer
      |> Workers.verify_run_token(%{id: "123"})
      |> assert_refused_naming(
        ~w(id exp sub),
        "verify_run_token/2 accepted a WorkerToken claim set carrying a valid run-signer " <>
          "signature, so anything minted off that key authorises as a run token."
      )

      assert {:error, %{reason: "unauthorized"}} =
               socket
               |> subscribe_and_join(
                 LightningWeb.RunChannel,
                 "run:123",
                 %{"token" => bearer}
               )
    end

    test "rejects a complete run token whose nbf has not been reached", %{
      socket: socket
    } do
      id = Ecto.UUID.generate()
      now = DateTime.utc_now()

      # Mint and verification must agree on "now" for "five seconds ahead" to
      # mean anything.
      Lightning.Stub.freeze_time(now)

      claims = valid_run_claims(id)

      # Positive control off the same claim set, nbf left alone, so the refusal
      # below is about nbf and not about a fixture that never verified.
      claims
      |> raw_run_token()
      |> Workers.verify_run_token(%{id: id})
      |> assert_accepted(
        "positive control: the claim set this test moves nbf on does not verify " <>
          "unmodified, so refusing it with nbf ahead proves nothing."
      )

      not_yet =
        claims |> Map.put("nbf", DateTime.to_unix(now) + 5) |> raw_run_token()

      # Pinned to the exact atom so a refusal here cannot be the presence gate
      # swallowing an nbf failure as a missing claim.
      assert Workers.verify_run_token(not_yet, %{id: id}) ==
               {:error, :nbf_not_reached},
             "a run token complete in every other respect must be refused for its nbf, " <>
               "and say so — a worker that presents one early would otherwise look like " <>
               "a malformed-token bug."

      assert {:error, %{reason: "unauthorized"}} =
               socket
               |> subscribe_and_join(
                 LightningWeb.RunChannel,
                 "run:#{id}",
                 %{"token" => not_yet}
               )
    end

    # The join payload is decoded JSON, so `"token"` can be a number, null, an
    # object or an array. Each must be refused rather than crash the channel,
    # which would cost an error log and a Sentry event per attempt.
    test "rejects a token param that is not a string at all", %{socket: socket} do
      id = Ecto.UUID.generate()

      # Positive control on the same socket and topic: a genuine run token gets
      # past verification and is refused for the run not existing, so the
      # refusals below are about the token param, not an unusable socket.
      assert {:error, %{reason: "not_found"}} =
               socket
               |> subscribe_and_join(
                 LightningWeb.RunChannel,
                 "run:#{id}",
                 %{
                   "token" =>
                     Workers.generate_run_token(%{id: id}, %{
                       run_timeout_ms: 1000
                     })
                 }
               )

      # Compared with ==, not matched: assert/2 is a function, so a match would
      # raise MatchError before the message naming the offending param is read.
      for token <- [nil, 123, %{"alg" => "none"}, ["a", "b"], true] do
        assert subscribe_and_join(
                 socket,
                 LightningWeb.RunChannel,
                 "run:#{id}",
                 %{"token" => token}
               ) == {:error, %{reason: "unauthorized"}},
               "joining with a #{inspect(token)} token param must be refused, " <>
                 "not crash the channel process."
      end
    end

    test "a worker joins regardless of the email verification flag",
         %{socket: socket} do
      # A worker arrives on /worker via WorkerSocket, which resolves a run token
      # rather than a person and carries no confirmation check at all — so this
      # holds by construction. Pinned anyway because turning the flag on must
      # never break every run on the instance.
      Mox.stub(Lightning.MockConfig, :check_flag?, fn
        :require_email_verification -> true
        flag -> Lightning.Config.API.check_flag?(flag)
      end)

      run = run_in(insert(:project))

      bearer =
        Workers.generate_run_token(run, %Lightning.Runs.RunOptions{
          run_timeout_ms: 2
        })

      assert {:ok, _reply, _socket} =
               subscribe_and_join(
                 socket,
                 LightningWeb.RunChannel,
                 "run:#{run.id}",
                 %{"token" => bearer}
               )
    end

    test "joining with a valid token but run is not found", %{socket: socket} do
      id = Ecto.UUID.generate()

      bearer =
        Workers.generate_run_token(%{id: id}, %{run_timeout_ms: 1000})

      assert {:error, %{reason: "not_found"}} =
               socket
               |> subscribe_and_join(
                 LightningWeb.RunChannel,
                 "run:#{id}",
                 %{"token" => bearer}
               )
    end

    test "clears claim_expires_at when joining with matching claimed_at token", %{
      socket: socket
    } do
      claimed_at = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      run =
        run_in(insert(:project),
          state: :claimed,
          claimed_at: claimed_at,
          claim_expires_at: DateTime.add(claimed_at, 30, :second)
        )

      bearer =
        Workers.generate_run_token(run, %Lightning.Runs.RunOptions{
          run_timeout_ms: 60_000
        })

      assert {:ok, _reply, _socket} =
               subscribe_and_join(
                 socket,
                 LightningWeb.RunChannel,
                 "run:#{run.id}",
                 %{"token" => bearer}
               )

      assert is_nil(Lightning.Repo.reload!(run).claim_expires_at)
    end

    test "rejects joining with a stale token after requeue or re-claim", %{
      socket: socket
    } do
      old_claimed_at =
        DateTime.utc_now()
        |> DateTime.add(-60, :second)
        |> DateTime.truncate(:microsecond)

      new_claimed_at = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      run =
        run_in(insert(:project),
          state: :claimed,
          claimed_at: new_claimed_at,
          claim_expires_at: DateTime.add(new_claimed_at, 30, :second)
        )

      stale_token =
        Workers.generate_run_token(
          %{id: run.id, claimed_at: old_claimed_at},
          %Lightning.Runs.RunOptions{run_timeout_ms: 60_000}
        )

      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(
                 socket,
                 LightningWeb.RunChannel,
                 "run:#{run.id}",
                 %{"token" => stale_token}
               )

      # Claim lease must remain intact for the legitimate claiming worker.
      refute is_nil(Lightning.Repo.reload!(run).claim_expires_at)
    end

    test "rejects joining with a token missing claimed_at when lease is active",
         %{socket: socket} do
      claimed_at = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      run =
        run_in(insert(:project),
          state: :claimed,
          claimed_at: claimed_at,
          claim_expires_at: DateTime.add(claimed_at, 30, :second)
        )

      bare_token =
        Workers.generate_run_token(
          %{id: run.id},
          %Lightning.Runs.RunOptions{run_timeout_ms: 60_000}
        )

      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(
                 socket,
                 LightningWeb.RunChannel,
                 "run:#{run.id}",
                 %{"token" => bare_token}
               )
    end
  end

  describe "fetching run data" do
    setup :isolated_adaptors
    setup :set_google_credential
    setup :create_socket_and_run

    test "fetch:plan success", %{
      socket: socket,
      run: run,
      workflow: workflow,
      credential: credential
    } do
      id = run.id
      ref = push(socket, "fetch:plan", %{})

      # { id, triggers, jobs, edges, options ...etc }
      assert_reply ref, :ok, payload

      triggers =
        workflow.triggers
        |> Enum.map(&Map.take(&1, [:id]))
        |> Enum.map(&stringify_keys/1)

      [job] = workflow.jobs

      jobs =
        [
          %{
            "id" => job.id,
            "name" => job.name,
            "body" => job.body,
            "credential_id" => credential.id,
            "adaptor" => "@openfn/language-common@1.6.2"
          }
        ]

      edges =
        workflow.edges
        |> Enum.map(
          &(Map.take(&1, [
              :id,
              :source_trigger_id,
              :source_job_id,
              :enabled,
              :target_job_id
            ])
            |> Map.put(:condition, "state.a == 33"))
        )
        |> Enum.map(&stringify_keys/1)

      assert payload == %{
               "id" => id,
               "project_id" => workflow.project_id,
               "triggers" => triggers,
               "jobs" => jobs,
               "edges" => edges,
               "starting_node_id" => run.starting_trigger_id,
               "dataclip_id" => run.dataclip_id,
               "options" => %{
                 output_dataclips: true,
                 run_timeout_ms: 1000
               },
               "meta" => %{
                 "work_order_id" => run.work_order_id,
                 "workflow_id" => workflow.id,
                 "project_id" => workflow.project_id
               }
             }
    end

    @tag run_state: :claimed
    test "fetch:plan replies with an error when a job adaptor cannot be resolved",
         %{project: project} = context do
      seed_ready_catalogue()

      trigger = build(:trigger, type: :webhook, enabled: true)
      job = build(:job, adaptor: "@openfn/language-never-published-zzz@latest")

      workflow =
        %{triggers: [trigger]} =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(job)
        |> with_edge({trigger, job}, %{condition_type: :always})
        |> insert()

      {:ok, snapshot} = Workflows.Snapshot.create(workflow)

      %{socket: socket, run: run} =
        context
        |> Map.merge(%{workflow: workflow, trigger: trigger, snapshot: snapshot})
        |> merge_setups([:create_run, :create_socket, :join_run_channel])

      ref = push(socket, "fetch:plan", %{})

      assert_reply ref, :error, %{reason: "adaptor_not_found"}
      assert %{state: :claimed} = Lightning.Repo.reload!(run)
    end

    @tag project_retention_policy: :erase_all
    test "fetch:plan for project with erase_all retention setting", %{
      credential: credential,
      socket: socket,
      run: run,
      workflow: workflow
    } do
      id = run.id
      ref = push(socket, "fetch:plan", %{})

      assert_reply ref, :ok, payload

      triggers =
        workflow.triggers
        |> Enum.map(&Map.take(&1, [:id]))
        |> Enum.map(&stringify_keys/1)

      [job] = workflow.jobs

      jobs =
        [
          %{
            "id" => job.id,
            "name" => job.name,
            "body" => job.body,
            "credential_id" => credential.id,
            "adaptor" => "@openfn/language-common@1.6.2"
          }
        ]

      edges =
        workflow.edges
        |> Enum.map(
          &(Map.take(&1, [
              :id,
              :source_trigger_id,
              :source_job_id,
              :enabled,
              :target_job_id
            ])
            |> Map.put(:condition, "state.a == 33"))
        )
        |> Enum.map(&stringify_keys/1)

      assert payload == %{
               "id" => id,
               "project_id" => workflow.project_id,
               "triggers" => triggers,
               "jobs" => jobs,
               "edges" => edges,
               "starting_node_id" => run.starting_trigger_id,
               "dataclip_id" => run.dataclip_id,
               "options" => %{
                 output_dataclips: false,
                 run_timeout_ms: run.options.run_timeout_ms
               },
               "meta" => %{
                 "work_order_id" => run.work_order_id,
                 "workflow_id" => workflow.id,
                 "project_id" => workflow.project_id
               }
             }
    end

    @tag project_retention_policy: :erase_all
    test "fetch:plan includes options from usage limiter", context do
      project_id = context.project.id

      extra_options = [
        run_timeout_ms: 5000,
        save_dataclips: false,
        run_memory_limit_mb: 1024
      ]

      expected_worker_options = %{
        run_timeout_ms: 5000,
        output_dataclips: false,
        run_memory_limit_mb: 1024
      }

      Mox.expect(
        Lightning.Extensions.MockUsageLimiter,
        :get_run_options,
        fn %{project_id: ^project_id} -> extra_options end
      )

      %{socket: socket} =
        merge_setups(context, [
          :create_run,
          :create_socket,
          :join_run_channel
        ])

      ref = push(socket, "fetch:plan", %{})

      assert_reply ref, :ok, payload

      assert match?(%{"options" => ^expected_worker_options}, payload)
    end

    @tag project_retention_policy: :erase_all
    test "fetch:plan does not include options from usage limiter with nil values",
         context do
      project_id = context.project.id

      extra_options = [
        run_timeout_ms: 5000,
        save_dataclips: false,
        run_memory_limit_mb: nil
      ]

      expected_worker_options = %{run_timeout_ms: 5000, output_dataclips: false}

      Mox.expect(
        Lightning.Extensions.MockUsageLimiter,
        :get_run_options,
        fn %{project_id: ^project_id} -> extra_options end
      )

      %{socket: socket} =
        merge_setups(context, [
          :create_run,
          :create_socket,
          :join_run_channel
        ])

      ref = push(socket, "fetch:plan", %{})

      assert_reply ref, :ok, payload

      assert match?(%{"options" => ^expected_worker_options}, payload)
    end

    test "fetch:dataclip handles all types", %{
      socket: socket,
      dataclip: dataclip
    } do
      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref,
                   :ok,
                   {:binary,
                    ~s<{"data": {"foo": "bar"}, "request": {"headers": {"content-type": "application/json"}}}>}

      Ecto.Changeset.change(dataclip, type: :step_result)
      |> Repo.update()

      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref, :ok, {:binary, ~s<{"foo": "bar"}>}

      Ecto.Changeset.change(dataclip, type: :saved_input)
      |> Repo.update()

      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref, :ok, {:binary, ~s<{"foo": "bar"}>}

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      dataclip
      |> Ecto.Changeset.change(body: nil, wiped_at: now)
      |> Repo.update()

      ref = push(socket, "fetch:dataclip", %{})
      assert_reply ref, :ok, {:binary, "null"}
    end

    test "fetch:dataclip passes stored request headers through unscrubbed", %{
      socket: socket,
      dataclip: dataclip
    } do
      dataclip
      |> Ecto.Changeset.change(
        request: %{
          "headers" => %{
            "content-type" => "application/json",
            "x-api-key" => "a-pre-fix-stored-secret"
          }
        }
      )
      |> Repo.update!()

      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref, :ok, {:binary, payload}

      assert payload =~ "a-pre-fix-stored-secret"
      assert payload =~ "application/json"
    end

    @tag project_retention_policy: :erase_all
    test "fetch:dataclip wipes dataclip body for projects with erase_all retention policy",
         %{socket: socket, dataclip: dataclip} do
      Lightning.Stub.freeze_time(DateTime.utc_now())

      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref, :ok, {:binary, _payload}

      %{wiped_at: wiped_at, body: body} = get_dataclip_with_body(dataclip.id)

      # dataclip body is cleared
      assert wiped_at == Lightning.current_time() |> DateTime.truncate(:second)

      refute body
    end

    @tag project_retention_policy: :erase_all
    test "fetch:dataclip does not wipe :global dataclip body for projects with erase_all retention policy",
         %{socket: socket, dataclip: dataclip} do
      dataclip
      |> Ecto.Changeset.change(type: :global, body: %{})
      |> Repo.update!()

      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref, :ok, {:binary, "{}"}

      %{wiped_at: wiped_at, body: body} = get_dataclip_with_body(dataclip.id)
      assert is_nil(wiped_at)
      assert body == %{}
    end

    @tag project_retention_policy: :retain_all
    test "fetch:dataclip wipes dataclip body for projects with retain_all retention policy",
         context do
      %{socket: socket, dataclip: dataclip} = context

      ref = push(socket, "fetch:dataclip", %{})

      assert_reply ref, :ok, {:binary, _payload}

      dataclip_query = from(Dataclip, select: [:wiped_at, :body, :request])
      updated_dataclip = Lightning.Repo.get(dataclip_query, dataclip.id)
      refute updated_dataclip.wiped_at
      assert updated_dataclip.body
    end

    test "fetch:credential", %{socket: socket, credential: credential} do
      credential = Repo.preload(credential, :oauth_client)
      oauth_client = credential.oauth_client

      credential_body =
        Lightning.Credentials.get_credential_body(credential.id, "main")

      current_expires_at = credential_body.body["expires_at"]
      new_expiry = current_expires_at + 3600

      endpoint = oauth_client.token_endpoint

      Mox.expect(Lightning.AuthProviders.OauthHTTPClient.Mock, :call, fn
        %Tesla.Env{
          method: :post,
          url: ^endpoint
        } = env,
        _opts ->
          {:ok,
           %Tesla.Env{
             env
             | status: 200,
               body:
                 Jason.encode!(%{
                   "access_token" => "ya29.a0AWY7CknfkidjXaoDTuNi",
                   "expires_at" => new_expiry,
                   "refresh_token" => "1//03dATMQTmE5NSCgYIARAAGAMSNwF",
                   "scope" => "https://www.googleapis.com/auth/spreadsheets",
                   "token_type" => "Bearer"
                 })
           }}
      end)

      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_receive %Phoenix.Socket.Reply{
        ref: ^ref,
        status: :ok,
        payload: payload
      }

      assert payload["access_token"] == "ya29.a0AWY7CknfkidjXaoDTuNi"

      assert payload["expires_at"] >= current_expires_at

      assert payload["refresh_token"] == "1//03dATMQTmE5NSCgYIARAAGAMSNwF"
      assert payload["sandbox"] == false
      assert payload["scope"] == "https://www.googleapis.com/auth/spreadsheets"
      assert Map.has_key?(payload, "token_type")
      assert Map.has_key?(payload, "updated_at")
    end
  end

  describe "fetch:credential" do
    setup :set_google_credential

    test "doesn't cast credential body fields" do
      user = insert(:user)

      credential =
        insert(:credential,
          name: "Test Postgres",
          schema: "postgresql",
          user: user
        )
        |> with_body(%{
          name: "main",
          body: %{
            "user" => "user1",
            "password" => "pass1",
            "host" => "https://dbhost",
            "port" => "5000",
            "database" => "test_db",
            "ssl" => "true",
            "allowSelfSignedCert" => "false"
          }
        })

      %{socket: socket} =
        create_socket_and_run(%{credential: credential, user: user})

      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_reply ref,
                   :ok,
                   %{
                     "allowSelfSignedCert" => "false",
                     "database" => "test_db",
                     "host" => "https://dbhost",
                     "password" => "pass1",
                     "port" => "5000",
                     "ssl" => "true",
                     "user" => "user1"
                   }
    end

    test "returns saved credential body" do
      user = insert(:user)

      credential =
        insert(:credential,
          name: "Test Postgres",
          schema: "postgresql",
          user: user
        )
        |> with_body(%{
          name: "main",
          body: %{
            "user" => "user1",
            "password" => "pass1",
            "host" => "https://dbhost",
            "database" => "test_db",
            "port" => 5000,
            "ssl" => true,
            "allowSelfSignedCert" => false
          }
        })

      %{socket: socket} =
        create_socket_and_run(%{credential: credential, user: user})

      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_reply ref,
                   :ok,
                   %{
                     "allowSelfSignedCert" => false,
                     "database" => "test_db",
                     "host" => "https://dbhost",
                     "password" => "pass1",
                     "port" => 5000,
                     "ssl" => true,
                     "user" => "user1"
                   }
    end

    test "does not send keys with empty strings" do
      user = insert(:user)

      credential =
        insert(:credential,
          name: "Test Commcare",
          schema: "commcare",
          user: user
        )
        |> with_body(%{
          name: "main",
          body: %{
            "apiKey" => "",
            "appId" => "12345",
            "domain" => "localhost",
            "hostUrl" => "http://localhost:2500",
            "password" => "test",
            "username" => "test"
          }
        })

      %{socket: socket} =
        create_socket_and_run(%{credential: credential, user: user})

      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_reply ref,
                   :ok,
                   %{
                     "appId" => "12345",
                     "domain" => "localhost",
                     "hostUrl" => "http://localhost:2500",
                     "password" => "test",
                     "username" => "test"
                   }
    end

    test "fetch:credential for OAuth credential merges body with oauth_token body" do
      user = insert(:user)
      oauth_client = insert(:oauth_client)

      credential =
        insert(:credential,
          name: "OAuth Test",
          schema: "oauth",
          oauth_client: oauth_client,
          user: user
        )
        |> with_body(%{
          name: "main",
          body: %{
            "apiVersion" => 23,
            "sandbox" => true,
            "access_token" => "test_access_token",
            "refresh_token" => "test_refresh_token",
            "expires_at" =>
              DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_unix()
          }
        })

      %{socket: socket} =
        create_socket_and_run(%{credential: credential, user: user})

      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_reply ref, :ok, response

      assert response["apiVersion"] == 23
      assert response["sandbox"] == true
      assert response["access_token"] == "test_access_token"
      assert response["refresh_token"] == "test_refresh_token"
      assert Map.has_key?(response, "expires_at")
    end

    @tag capture_log: true
    test "translates error messages properly", %{
      credential: credential,
      user: user
    } do
      credential = Repo.preload(credential, :oauth_client)
      oauth_client = credential.oauth_client

      endpoint = oauth_client.token_endpoint

      Lightning.AuthProviders.OauthHTTPClient.Mock
      |> Mox.expect(:call, fn
        %Tesla.Env{
          method: :post,
          url: ^endpoint
        } = env,
        _opts ->
          {:ok,
           %Tesla.Env{
             env
             | status: 400,
               body: Jason.encode!(%{"error" => "invalid_grant"})
           }}
      end)
      |> Mox.expect(:call, fn
        %Tesla.Env{
          method: :post,
          url: ^endpoint
        } = env,
        _opts ->
          {:ok,
           %Tesla.Env{
             env
             | status: 429,
               body: Jason.encode!(%{"error" => "rate limit"})
           }}
      end)

      %{socket: socket} =
        create_socket_and_run(%{credential: credential, user: user})

      # token expiry
      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_reply ref, :error, error_msg

      assert error_msg =~ credential.name
      assert error_msg =~ "Reauthorize with your external system"

      assert error_msg =~
               "If this is not your credential, send this link to the owner and ask them to reauthorize"

      # temporary failure
      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      assert_reply ref,
                   :error,
                   "Could not reach the OAuth provider. Try again later"
    end

    @tag capture_log: true
    test "replies cleanly when the OAuth provider times out", %{
      credential: credential,
      user: user
    } do
      credential = Repo.preload(credential, :oauth_client)
      endpoint = credential.oauth_client.token_endpoint

      Lightning.AuthProviders.OauthHTTPClient.Mock
      |> Mox.expect(:call, fn
        %Tesla.Env{method: :post, url: ^endpoint}, _opts ->
          {:error, :timeout}
      end)

      %{socket: socket} =
        create_socket_and_run(%{credential: credential, user: user})

      ref = push(socket, "fetch:credential", %{"id" => credential.id})

      # The timeout is an untyped transport error; the channel must reply with
      # an error rather than crashing with a FunctionClauseError.
      assert_reply ref,
                   :error,
                   "Could not reach the OAuth provider. Try again later"
    end
  end

  describe "fetch:credential for a keychain when dataclips are not saved" do
    setup do
      user = insert(:user)

      project =
        insert(:project,
          project_users: [%{user: user}],
          retention_policy: :erase_all
        )

      [selected, default] =
        for {external_id, username} <- [{"alice", "alice"}, {nil, "default"}] do
          credential =
            insert(:credential,
              schema: "raw",
              external_id: external_id,
              user: user
            )
            |> with_body(%{name: "main", body: %{"username" => username}})

          insert(:project_credential, project: project, credential: credential)
          credential
        end

      keychain =
        insert(:keychain_credential,
          path: "$.user_id",
          default_credential: default,
          project: project,
          created_by: user
        )

      workflow =
        %{triggers: [trigger]} =
        build(:workflow, project: project)
        |> with_trigger(build(:trigger, type: :webhook, enabled: true))
        |> with_job(build(:job, keychain_credential: keychain))
        |> insert()

      {:ok, snapshot} = Workflows.Snapshot.create(workflow)

      dataclip =
        insert(:http_request_dataclip,
          project: project,
          body: %{"user_id" => "alice"}
        )

      run =
        insert(:run,
          work_order:
            insert(:workorder,
              workflow: workflow,
              trigger: trigger,
              dataclip: dataclip,
              snapshot: snapshot
            ),
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot,
          options: %{save_dataclips: false}
        )

      %{run: run, keychain: keychain, selected: selected}
      |> merge_setups([:create_socket, :join_run_channel])
    end

    test "resolves against the input as it was before the wipe", %{
      socket: socket,
      keychain: keychain
    } do
      ref = push(socket, "fetch:dataclip", %{})
      assert_reply ref, :ok, {:binary, _}

      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :ok, %{"username" => "alice"}
    end

    test "resolves when the credential is fetched before the dataclip", %{
      socket: socket,
      keychain: keychain
    } do
      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :ok, %{"username" => "alice"}

      ref = push(socket, "fetch:dataclip", %{})
      assert_reply ref, :ok, {:binary, _}

      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :ok, %{"username" => "alice"}
    end

    test "fetching the dataclip again keeps the selection made before the wipe",
         %{socket: socket, keychain: keychain} do
      for _ <- 1..2 do
        ref = push(socket, "fetch:dataclip", %{})
        assert_reply ref, :ok, {:binary, _}
      end

      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :ok, %{"username" => "alice"}
    end

    test "a path Postgres can't parse only fails that keychain's credential", %{
      socket: socket,
      keychain: keychain
    } do
      # Passes the changeset's regex, but isn't SQL/JSON path syntax.
      keychain |> Ecto.Changeset.change(path: "$..user_id") |> Repo.update!()

      ref = push(socket, "fetch:dataclip", %{})
      assert_reply ref, :ok, {:binary, _}

      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :error, "Could not select a keychain credential: " <> _
    end

    test "errors rather than falling back to the default when the input was never read",
         %{run: run, keychain: keychain} = context do
      # A rejoin lands in a fresh channel process; the worker does not fetch
      # the dataclip again, and the stored copy is already gone.
      Lightning.Runs.wipe_dataclips(run)

      %{socket: socket} =
        merge_setups(context, [:create_socket, :join_run_channel])

      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :error, _
    end

    test "errors when a rejoined channel fetches the already-wiped dataclip",
         %{run: run, keychain: keychain} = context do
      Lightning.Runs.wipe_dataclips(run)

      %{socket: socket} =
        merge_setups(context, [:create_socket, :join_run_channel])

      ref = push(socket, "fetch:dataclip", %{})
      assert_reply ref, :ok, {:binary, _}

      ref = push(socket, "fetch:credential", %{"id" => keychain.id})
      assert_reply ref, :error, "Could not select a keychain credential: " <> _
    end
  end

  describe "marking steps as started and finished" do
    setup :create_socket

    setup context do
      user = insert(:user)

      %{project: project} = create_project(%{user: user} |> Map.merge(context))

      credential =
        insert(:credential,
          name: "My Credential",
          user: user
        )
        |> with_body(%{
          name: "main",
          body: %{"pin" => "1234"}
        })

      %{id: project_credential_id} =
        insert(:project_credential, credential: credential, project: project)

      dataclip = insert(:dataclip, body: %{"foo" => "bar"}, project: project)

      %{triggers: [trigger], jobs: [job]} =
        workflow = insert(:simple_workflow, project: project)

      {:ok, snapshot} = Workflows.Snapshot.create(workflow)

      Repo.update(
        Ecto.Changeset.change(job, project_credential_id: project_credential_id)
      )

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot,
          options:
            Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
              project_id: project.id
            })
            |> Map.new()
        )

      run_options =
        Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
          project_id: project.id
        })
        |> Enum.into(%{})

      {:ok, _, socket} =
        context.socket
        |> subscribe_and_join(
          LightningWeb.RunChannel,
          "run:#{run.id}",
          %{"token" => Workers.generate_run_token(run, run_options)}
        )

      %{
        socket: socket,
        run: run,
        user: user,
        workflow: workflow,
        credential: credential,
        project: project,
        trigger: trigger,
        snapshot: snapshot
      }
    end

    @tag api_version: "1.2"
    test "step:start with API v1.2", %{
      socket: socket,
      run: %{dataclip_id: dataclip_id},
      workflow: workflow,
      credential: %{id: credential_id},
      project: project
    } do
      # { id, job_id, input_dataclip_id }
      step_id = Ecto.UUID.generate()
      [%{id: job_id}] = workflow.jobs

      timestamp = 1_727_423_491_748_984

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "credential_id" => credential_id,
          "job_id" => job_id,
          "input_dataclip_id" => dataclip_id,
          "timestamp" => to_string(timestamp)
        })

      assert_reply ref, :ok, %{step_id: ^step_id}, 1_000

      assert project.retention_policy == :retain_all

      assert %{
               credential_id: ^credential_id,
               job_id: ^job_id,
               input_dataclip_id: ^dataclip_id,
               started_at: started_at
             } =
               Repo.get!(Step, step_id)

      assert DateTime.to_unix(started_at, :microsecond) == timestamp
    end

    test "step:start", %{
      socket: socket,
      run: %{dataclip_id: dataclip_id},
      workflow: workflow,
      credential: %{id: credential_id},
      project: project
    } do
      # { id, job_id, input_dataclip_id }
      step_id = Ecto.UUID.generate()
      [%{id: job_id}] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "credential_id" => credential_id,
          "job_id" => job_id,
          "input_dataclip_id" => dataclip_id
        })

      assert_reply ref, :ok, %{step_id: ^step_id}, 1_000

      assert project.retention_policy == :retain_all

      assert %{
               credential_id: ^credential_id,
               job_id: ^job_id,
               input_dataclip_id: ^dataclip_id
             } =
               Repo.get!(Step, step_id)
    end

    test "step:start rejects an input_dataclip_id from another project", %{
      socket: socket,
      workflow: workflow
    } do
      other_project = insert(:project)

      other_dataclip =
        insert(:dataclip, body: %{"foo" => "bar"}, project: other_project)

      step_id = Ecto.UUID.generate()
      [%{id: job_id}] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "job_id" => job_id,
          "input_dataclip_id" => other_dataclip.id
        })

      assert_reply ref, :error, %{input_dataclip_id: ["does not exist"]}

      refute Repo.get(Step, step_id)
    end

    test "step:start rejects a credential_id from another project", %{
      socket: socket,
      run: %{dataclip_id: dataclip_id},
      workflow: workflow
    } do
      other_project = insert(:project)

      other_credential =
        insert(:credential, name: "Other", user: insert(:user))

      insert(:project_credential,
        credential: other_credential,
        project: other_project
      )

      step_id = Ecto.UUID.generate()
      [%{id: job_id}] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "job_id" => job_id,
          "credential_id" => other_credential.id,
          "input_dataclip_id" => dataclip_id
        })

      assert_reply ref, :error, %{credential_id: ["does not exist"]}

      refute Repo.get(Step, step_id)
    end

    @tag project_retention_policy: :erase_all
    test "step:start providing a dataclip for a project with erase_all retention policy",
         context do
      %{
        socket: socket,
        run: %{dataclip_id: dataclip_id},
        credential: %{id: credential_id},
        project: project,
        workflow: workflow
      } = context

      # input dataclip is saved if provided by the worker
      assert project.retention_policy == :erase_all

      step_id = Ecto.UUID.generate()
      [%{id: job_id}] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "credential_id" => credential_id,
          "job_id" => job_id,
          "input_dataclip_id" => dataclip_id
        })

      assert_reply ref, :ok, %{step_id: ^step_id}

      assert %{
               credential_id: ^credential_id,
               job_id: ^job_id,
               input_dataclip_id: ^dataclip_id
             } =
               Repo.get!(Step, step_id),
             "dataclip is saved if provided"
    end

    @tag project_retention_policy: :erase_all
    test "step:start without a dataclip for a project with erase_all retention policy",
         context do
      %{
        socket: socket,
        credential: %{id: credential_id},
        workflow: workflow
      } = context

      step_id = Ecto.UUID.generate()
      [%{id: job_id}] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "credential_id" => credential_id,
          "job_id" => job_id
        })

      assert_reply ref, :ok, %{step_id: ^step_id}

      assert %{
               credential_id: ^credential_id,
               job_id: ^job_id,
               input_dataclip_id: nil
             } = Repo.get!(Step, step_id)
    end

    @tag api_version: "1.2"
    test "step:complete succeeds with API v1.2", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      [job] = workflow.jobs
      %{id: step_id} = step = insert(:step, runs: [run], job: job)

      timestamp = 1_727_423_491_748_984

      ref =
        push(socket, "step:complete", %{
          "step_id" => step.id,
          "output_dataclip_id" => Ecto.UUID.generate(),
          "output_dataclip" => %{"foo" => "bar"},
          "reason" => "normal",
          "timestamp" => to_string(timestamp)
        })

      assert_reply ref, :ok, %{step_id: ^step_id}

      assert %{exit_reason: "normal", finished_at: finished_at} =
               Repo.get(Step, step.id)

      assert DateTime.to_unix(finished_at, :microsecond) == timestamp
    end

    test "step:complete succeeds with normal reason", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      [job] = workflow.jobs
      %{id: step_id} = step = insert(:step, runs: [run], job: job)

      ref =
        push(socket, "step:complete", %{
          "step_id" => step.id,
          "output_dataclip_id" => Ecto.UUID.generate(),
          "output_dataclip" => %{"foo" => "bar"},
          "reason" => "normal"
        })

      assert_reply ref, :ok, %{step_id: ^step_id}
      assert %{exit_reason: "normal"} = Repo.get(Step, step.id)
    end

    test "step:complete succeeds preserving present tense reason", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      [job] = workflow.jobs
      %{id: step_id} = step = insert(:step, runs: [run], job: job)

      ref =
        push(socket, "step:complete", %{
          "step_id" => step.id,
          "output_dataclip_id" => Ecto.UUID.generate(),
          "output_dataclip" => %{"foo" => "bar"},
          "reason" => "fail"
        })

      assert_reply ref, :ok, %{step_id: ^step_id}
      assert %{exit_reason: "fail"} = Repo.get(Step, step.id)
    end

    @tag project_retention_policy: :retain_all
    test "step:complete saves the dataclip if project retention policy is set to retain_all",
         context do
      %{socket: socket, run: run, workflow: workflow, project: project} = context

      assert project.retention_policy == :retain_all
      [job] = workflow.jobs
      %{id: step_id} = insert(:step, runs: [run], job: job)
      dataclip_id = Ecto.UUID.generate()

      ref =
        push(socket, "step:complete", %{
          "step_id" => step_id,
          "output_dataclip_id" => dataclip_id,
          "output_dataclip" => %{"foo" => "bar"},
          "reason" => "normal"
        })

      assert_reply ref, :ok, %{step_id: ^step_id}

      # dataclip is saved
      assert %{output_dataclip_id: ^dataclip_id} = Repo.get(Step, step_id)
      assert dataclip = get_dataclip_with_body(dataclip_id)
      assert dataclip.body, "body is not wiped"
      assert is_nil(dataclip.wiped_at)
    end

    @tag project_retention_policy: :erase_all
    test "step:complete saves the dataclip but wipes it if project retention policy is set to erase_all",
         context do
      %{socket: socket, run: run, workflow: workflow, project: project} = context

      # dataclip is saved but wiped
      assert project.retention_policy == :erase_all
      assert run.work_order.workflow.project_id == project.id

      run_from_socket = socket.assigns.run
      options = run_from_socket.options

      assert %Lightning.Runs.RunOptions{save_dataclips: false} = options

      [job] = workflow.jobs
      %{id: step_id} = insert(:step, runs: [run], job: job)
      dataclip_id = Ecto.UUID.generate()

      ref =
        push(socket, "step:complete", %{
          "step_id" => step_id,
          "output_dataclip_id" => dataclip_id,
          "output_dataclip" => %{"foo" => "bar"},
          "reason" => "normal"
        })

      assert_reply ref, :ok, %{step_id: ^step_id}

      assert %{output_dataclip_id: ^dataclip_id} = Repo.get(Step, step_id)
      assert dataclip = get_dataclip_with_body(dataclip_id)
      assert is_nil(dataclip.body), "body is wiped"
      assert is_struct(dataclip.wiped_at, DateTime)

      %{socket: socket, run: run} =
        context
        |> merge_setups([
          :create_run,
          :create_socket,
          :join_run_channel
        ])

      [job] = workflow.jobs
      %{id: step_id} = insert(:step, runs: [run], job: job)
      dataclip_id = Ecto.UUID.generate()

      # do not include output_dataclip_id
      ref =
        push(socket, "step:complete", %{
          "step_id" => step_id,
          "output_dataclip" => %{"foo" => "bar"},
          "reason" => "normal"
        })

      assert_reply ref, :ok, %{step_id: ^step_id}

      assert %{output_dataclip_id: nil} = Repo.get(Step, step_id)
      refute get_dataclip_with_body(dataclip_id)
    end

    test "step:complete cannot complete a step belonging to another run/project",
         %{socket: socket} do
      foreign_step = insert_step(insert(:project))
      output_dataclip_id = Ecto.UUID.generate()

      ref =
        push(socket, "step:complete", %{
          "step_id" => foreign_step.id,
          "output_dataclip_id" => output_dataclip_id,
          "output_dataclip" => %{"leaked" => "data"},
          "reason" => "fail"
        })

      assert_reply ref, :error, errors
      assert errors == %{step_id: ["not found"]}

      # The foreign step is left untouched.
      assert %{
               exit_reason: "success",
               error_type: nil,
               finished_at: nil,
               output_dataclip_id: nil
             } = Repo.get(Step, foreign_step.id)

      refute Repo.get(Lightning.Invocation.Dataclip, output_dataclip_id)
    end
  end

  describe "logging" do
    setup do
      project = insert(:project)
      dataclip = insert(:dataclip, body: %{"foo" => "bar"}, project: project)

      %{triggers: [trigger]} =
        workflow = insert(:simple_workflow, project: project)

      {:ok, snapshot} = Workflows.Snapshot.create(workflow)

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot,
          options:
            Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
              project_id: project.id
            })
            |> Map.new()
        )

      %{run: run, workflow: workflow}
    end

    setup [:create_socket, :join_run_channel]

    test "run:log missing message can't be blank", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      step_id = Ecto.UUID.generate()
      [job] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "job_id" => job.id,
          "input_dataclip_id" => run.dataclip_id
        })

      assert_reply ref, :ok, _

      ref =
        push(socket, "run:log", %{
          # we expect a 16 character string for microsecond resolution
          "timestamp" => "1699444653874088"
        })

      assert_reply ref, :error, errors

      assert errors == %{message: ["This field can't be blank."]}
    end

    test "run:log message can't be nil", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      # { id, job_id, input_dataclip_id }
      step_id = Ecto.UUID.generate()
      [job] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "job_id" => job.id,
          "input_dataclip_id" => run.dataclip_id
        })

      assert_reply ref, :ok, _

      ref =
        push(socket, "run:log", %{
          # we expect a 16 character string for microsecond resolution
          "timestamp" => "1699444653874088",
          "message" => nil
        })

      assert_reply ref, :error, errors

      assert errors == %{message: ["This field can't be blank."]}

      ref =
        push(socket, "run:log", %{
          # we expect a 16 character string for microsecond resolution
          "timestamp" => "1699444653874088",
          "message" => [nil]
        })

      assert_reply ref, :ok, %{log_line_id: _}
    end

    test "run:log timestamp is handled at microsecond resolution", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      step_id = Ecto.UUID.generate()
      [job] = workflow.jobs

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id,
          "job_id" => job.id,
          "input_dataclip_id" => run.dataclip_id
        })

      assert_reply ref, :ok, _

      ref =
        push(socket, "run:log", %{
          "level" => "debug",
          "message" => ["Intialising pipeline"],
          "source" => "R/T",
          "timestamp" => "1699444653874083"
        })

      assert_reply ref, :ok, _

      persisted_log_line = Lightning.Repo.one(Lightning.Invocation.LogLine)
      assert persisted_log_line.timestamp == ~U[2023-11-08 11:57:33.874083Z]
    end

    test "run:batch_logs inserts multiple log lines in a single operation", %{
      socket: socket,
      run: run
    } do
      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "level" => "info",
              "message" => ["First log line"],
              "source" => "R/T",
              "timestamp" => "1699444653874083"
            },
            %{
              "level" => "debug",
              "message" => ["Second log line"],
              "source" => "R/T",
              "timestamp" => "1699444653874084"
            },
            %{
              "level" => "error",
              "message" => ["Third log line"],
              "source" => "R/T",
              "timestamp" => "1699444653874085"
            }
          ]
        })

      assert_reply ref, :ok, _

      log_lines =
        Lightning.Invocation.LogLine
        |> where(run_id: ^run.id)
        |> order_by(:timestamp)
        |> Repo.all()

      assert length(log_lines) == 3
      assert Enum.at(log_lines, 0).message == "First log line"
      assert Enum.at(log_lines, 1).message == "Second log line"
      assert Enum.at(log_lines, 2).message == "Third log line"
    end

    test "run:batch_logs validates all messages", %{
      socket: socket
    } do
      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "level" => "info",
              "message" => ["Valid log"],
              "source" => "R/T",
              "timestamp" => "1699444653874083"
            },
            %{
              "level" => "info",
              "timestamp" => "1699444653874084"
              # missing message
            }
          ]
        })

      assert_reply ref, :error, errors
      assert errors == %{message: ["This field can't be blank."]}
    end

    test "run:batch_logs validates step_id association", %{
      socket: socket,
      run: run,
      workflow: workflow
    } do
      [job] = workflow.jobs
      step_id_1 = Ecto.UUID.generate()
      step_id_2 = Ecto.UUID.generate()
      invalid_step_id = Ecto.UUID.generate()

      # Start two steps
      ref =
        push(socket, "step:start", %{
          "step_id" => step_id_1,
          "job_id" => job.id,
          "input_dataclip_id" => run.dataclip_id
        })

      assert_reply ref, :ok, _

      ref =
        push(socket, "step:start", %{
          "step_id" => step_id_2,
          "job_id" => job.id,
          "input_dataclip_id" => run.dataclip_id
        })

      assert_reply ref, :ok, _

      # Send batch with valid step_ids
      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "message" => ["Log for step 1"],
              "timestamp" => "1699444653874083",
              "step_id" => step_id_1
            },
            %{
              "message" => ["Log for step 2"],
              "timestamp" => "1699444653874084",
              "step_id" => step_id_2
            },
            %{
              "message" => ["Log without step"],
              "timestamp" => "1699444653874085"
            }
          ]
        })

      assert_reply ref, :ok, _

      log_lines =
        Lightning.Invocation.LogLine
        |> where(run_id: ^run.id)
        |> order_by(:timestamp)
        |> Repo.all()

      assert length(log_lines) == 3
      assert Enum.at(log_lines, 0).step_id == step_id_1
      assert Enum.at(log_lines, 1).step_id == step_id_2
      assert Enum.at(log_lines, 2).step_id == nil

      # Send batch with invalid step_id
      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "message" => ["Log with invalid step"],
              "timestamp" => "1699444653874086",
              "step_id" => invalid_step_id
            }
          ]
        })

      assert_reply ref, :error, errors
      assert errors == %{step_id: ["must be associated with the run"]}
    end

    test "run:log rejects a step_id belonging to another run/project", %{
      socket: socket
    } do
      foreign_step = insert_step(insert(:project))

      ref =
        push(socket, "run:log", %{
          "message" => ["log for a foreign step"],
          "timestamp" => "1699444653874083",
          "step_id" => foreign_step.id
        })

      assert_reply ref, :error, errors
      assert errors == %{step_id: ["must be associated with the run"]}
    end

    test "run:batch_logs rejects a step_id belonging to another run/project", %{
      socket: socket
    } do
      foreign_step = insert_step(insert(:project))

      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "message" => ["log for a foreign step"],
              "timestamp" => "1699444653874083",
              "step_id" => foreign_step.id
            }
          ]
        })

      assert_reply ref, :error, errors
      assert errors == %{step_id: ["must be associated with the run"]}
    end

    test "run:batch_logs handles empty logs array", %{
      socket: socket
    } do
      ref = push(socket, "run:batch_logs", %{"logs" => []})

      assert_reply ref, :ok, _
    end

    test "run:batch_logs broadcasts events for each inserted log line", %{
      socket: socket,
      run: run
    } do
      # Subscribe to run events
      Lightning.Runs.Events.subscribe(run)

      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "message" => ["Log 1"],
              "timestamp" => "1699444653874083"
            },
            %{
              "message" => ["Log 2"],
              "timestamp" => "1699444653874084"
            }
          ]
        })

      assert_reply ref, :ok, _

      # Should receive 2 log_appended events
      assert_receive %Lightning.Runs.Events.LogAppended{log_line: log_line_1}
      assert log_line_1.message == "Log 1"

      assert_receive %Lightning.Runs.Events.LogAppended{log_line: log_line_2}
      assert log_line_2.message == "Log 2"
    end
  end

  describe "logging on a trigger with webhook auth methods" do
    setup do
      project = insert(:project)
      dataclip = insert(:dataclip, body: %{"foo" => "bar"}, project: project)

      %{triggers: [trigger]} =
        workflow = insert(:simple_workflow, project: project)

      auth_methods = [
        insert(:webhook_auth_method,
          project: project,
          auth_type: :api,
          api_key: "sup3r-s3cret-api-key"
        ),
        insert(:webhook_auth_method,
          project: project,
          auth_type: :basic,
          username: "caller",
          password: "sup3r-s3cret-password"
        )
      ]

      trigger
      |> Repo.preload(:webhook_auth_methods)
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_assoc(:webhook_auth_methods, auth_methods)
      |> Repo.update!()

      {:ok, snapshot} = Workflows.Snapshot.create(workflow)

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot,
          options:
            Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
              project_id: project.id
            })
            |> Map.new()
        )

      %{run: run, workflow: workflow}
    end

    setup [:create_socket, :join_run_channel]

    # The channel scrubber used to be seeded only by `fetch:credential`, so a job
    # that read an inbound auth header out of `state.request.headers` and logged
    # it wrote the secret into `log_lines` verbatim -- readable by any project
    # member, including a `:viewer` who is not allowed to see auth methods.
    test "run:log scrubs the trigger's api key out of the message", %{
      socket: socket
    } do
      ref =
        push(socket, "run:log", %{
          "message" => ["the inbound key was sup3r-s3cret-api-key"],
          "timestamp" => "1699444653874083"
        })

      assert_reply ref, :ok, %{log_line_id: _}

      assert Repo.one(Lightning.Invocation.LogLine).message ==
               "the inbound key was ***"
    end

    test "run:log scrubs the trigger's basic password and its base64 form", %{
      socket: socket
    } do
      credentials = Base.encode64("caller:sup3r-s3cret-password")

      ref =
        push(socket, "run:log", %{
          "message" => ["Basic #{credentials} / sup3r-s3cret-password"],
          "timestamp" => "1699444653874083"
        })

      assert_reply ref, :ok, %{log_line_id: _}

      message = Repo.one(Lightning.Invocation.LogLine).message

      refute message =~ credentials
      refute message =~ "sup3r-s3cret-password"
      assert message == "Basic *** / ***"
    end

    test "run:batch_logs scrubs every line in the batch", %{socket: socket} do
      ref =
        push(socket, "run:batch_logs", %{
          "logs" => [
            %{
              "message" => ["first sup3r-s3cret-api-key"],
              "timestamp" => "1699444653874083"
            },
            %{
              "message" => ["second sup3r-s3cret-api-key"],
              "timestamp" => "1699444653874084"
            }
          ]
        })

      assert_reply ref, :ok, _

      messages =
        Lightning.Invocation.LogLine
        |> order_by(asc: :timestamp)
        |> Repo.all()
        |> Enum.map(& &1.message)

      assert messages == ["first ***", "second ***"]
    end

    test "a message with no secret in it is stored verbatim", %{socket: socket} do
      ref =
        push(socket, "run:log", %{
          "message" => ["nothing sensitive here"],
          "timestamp" => "1699444653874083"
        })

      assert_reply ref, :ok, %{log_line_id: _}

      assert Repo.one(Lightning.Invocation.LogLine).message ==
               "nothing sensitive here"
    end
  end

  describe "run:start" do
    setup [:create_user, :create_project]

    setup context do
      run_state = Map.get(context, :run_state, :available)

      project = context.project
      dataclip = insert(:http_request_dataclip, project: project)

      %{triggers: [trigger]} =
        workflow = insert(:simple_workflow, project: project)

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          state: run_state,
          options:
            Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
              project_id: project.id
            })
            |> Map.new()
        )

      %{
        run: run,
        workflow: workflow,
        work_order: work_order
      }
    end

    setup [:create_socket, :join_run_channel]

    @tag run_state: :claimed
    test "run:start", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      ref = push(socket, "run:start", %{})

      assert_reply ref, :ok, nil

      assert %{state: :started} = Lightning.Repo.reload!(run)
      assert %{state: :running} = Lightning.Repo.reload!(work_order)
    end

    @tag run_state: :claimed, api_version: "1.2"
    test "run:start with API v1.2", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      timestamp = 1_727_423_491_748_984

      ref = push(socket, "run:start", %{"timestamp" => to_string(timestamp)})

      assert_reply ref, :ok, nil

      assert %{state: :started, started_at: started_at} =
               Lightning.Repo.reload!(run)

      assert DateTime.to_unix(started_at, :microsecond) == timestamp
      assert %{state: :running} = Lightning.Repo.reload!(work_order)
    end
  end

  describe "run:complete" do
    setup [:create_user, :create_project]

    setup context do
      run_state = Map.get(context, :run_state, :available)

      project = context.project
      dataclip = insert(:http_request_dataclip, project: project)

      %{triggers: [trigger]} =
        workflow = insert(:simple_workflow, project: project)

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          state: run_state,
          options:
            Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
              project_id: project.id
            })
            |> Map.new()
        )

      %{
        run: run,
        workflow: workflow,
        work_order: work_order
      }
    end

    setup [:create_socket, :join_run_channel]

    @tag run_state: :claimed
    test "run:complete when claimed", %{socket: socket} do
      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "error_type" => nil,
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      ref =
        push(socket, "run:complete", %{
          "reason" => "failed",
          "error_type" => nil,
          "error_message" => nil
        })

      assert_reply ref, :error, errors

      assert errors == %{
               state: ["already in completed state"]
             }
    end

    @tag run_state: :started, api_version: "1.2"
    test "run:complete with API v1.2", %{
      socket: socket,
      run: run
    } do
      timestamp = 1_727_423_491_748_984

      ref =
        push(socket, "run:complete", %{
          "timestamp" => to_string(timestamp),
          "reason" => "success",
          "error_type" => nil,
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert %{state: :success, finished_at: finished_at} =
               Lightning.Repo.reload!(run)

      assert DateTime.to_unix(finished_at, :microsecond) == timestamp
    end

    @tag run_state: :started
    test "run:complete when started", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "error_type" => nil,
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert %{state: :success} = Lightning.Repo.reload!(run)
      assert %{state: :success} = Lightning.Repo.reload!(work_order)
    end

    @tag run_state: :started
    test "run:complete when started and cancelled", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "cancel",
          "error_type" => nil,
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert %{state: :cancelled} = Lightning.Repo.reload!(run)
      assert %{state: :cancelled} = Lightning.Repo.reload!(work_order)
    end

    @tag run_state: :started
    test "run:complete when started and fails", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "fail",
          "error_type" => "UserError",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert %{state: :failed} = Lightning.Repo.reload!(run)
      assert %{state: :failed} = Lightning.Repo.reload!(work_order)
    end

    @tag run_state: :started
    test "run:complete when started and crashes", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "crash",
          "error_type" => "RuntimeCrash",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil, 1_000

      assert %{state: :crashed} = Lightning.Repo.reload!(run)
      assert %{state: :crashed} = Lightning.Repo.reload!(work_order)
    end

    @tag run_state: :started
    test "run:complete when started and gets a kill", %{
      socket: socket,
      run: run,
      work_order: work_order
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "kill",
          "error_type" => "TimeoutError",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert %{state: :killed} = Lightning.Repo.reload!(run)
      assert %{state: :killed} = Lightning.Repo.reload!(work_order)
    end

    @tag run_state: :started
    test "run:complete with final_dataclip_id reuses existing dataclip", %{
      socket: socket,
      run: run
    } do
      existing_dataclip =
        insert(:dataclip,
          project: run.work_order.workflow.project,
          body: %{"reused" => true},
          type: :step_result
        )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_dataclip_id" => existing_dataclip.id
        })

      assert_reply ref, :ok, nil

      run = Lightning.Repo.reload!(run)
      assert run.state == :success
      assert run.final_dataclip_id == existing_dataclip.id
    end

    @tag run_state: :started
    test "run:complete with both final_dataclip_id and final_state uses final_dataclip_id",
         %{
           socket: socket,
           run: run
         } do
      existing_dataclip =
        insert(:dataclip,
          project: run.work_order.workflow.project,
          body: %{"reused" => true},
          type: :step_result
        )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_dataclip_id" => existing_dataclip.id,
          "final_state" => %{"should_be" => "ignored"}
        })

      assert_reply ref, :ok, nil

      run = Lightning.Repo.reload!(run)
      assert run.state == :success
      assert run.final_dataclip_id == existing_dataclip.id
    end

    @tag run_state: :started
    test "run:complete with non-existent final_dataclip_id returns error", %{
      socket: socket,
      run: run
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_dataclip_id" => Ecto.UUID.generate()
        })

      assert_reply ref, :error, %{errors: %{final_dataclip_id: _}}

      run = Lightning.Repo.reload!(run)
      assert run.state == :started
      assert run.final_dataclip_id == nil
    end

    @tag run_state: :started
    test "run:complete rejects a final_dataclip_id from another project", %{
      socket: socket,
      run: run
    } do
      other_project = insert(:project)

      other_dataclip =
        insert(:dataclip,
          project: other_project,
          body: %{"secret" => "from B"},
          type: :step_result
        )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_dataclip_id" => other_dataclip.id
        })

      assert_reply ref, :error, %{errors: %{final_dataclip_id: _}}

      run = Lightning.Repo.reload!(run)
      assert run.state == :started
      assert run.final_dataclip_id == nil
    end

    @tag run_state: :started
    test "run:complete with final_state inserts a new dataclip", %{
      socket: socket,
      run: run
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"merged" => "output"}
        })

      assert_reply ref, :ok, nil

      run = Lightning.Repo.reload!(run)

      assert run.state == :success
      assert run.final_dataclip_id != nil

      final_dataclip =
        from(d in Dataclip, where: d.id == ^run.final_dataclip_id)
        |> Lightning.Repo.one!()

      assert final_dataclip.type == :step_result
    end

    @tag run_state: :started
    test "run:complete with final_state respects save_dataclips: false" do
      # Build a run with save_dataclips: false directly
      project = insert(:project)
      dataclip = insert(:http_request_dataclip, project: project)

      %{triggers: [trigger]} =
        workflow = insert(:simple_workflow, project: project)

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      run_options = %Lightning.Runs.RunOptions{
        save_dataclips: false,
        run_timeout_ms: 2
      }

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          state: :started,
          options: run_options |> Map.from_struct()
        )

      claims = ws_worker_claims()

      socket =
        LightningWeb.WorkerSocket
        |> socket("socket_id", %{
          token: raw_worker_token(claims),
          claims: claims
        })

      {:ok, _, socket} =
        socket
        |> subscribe_and_join(
          LightningWeb.RunChannel,
          "run:#{run.id}",
          %{
            "token" => Lightning.Workers.generate_run_token(run, run_options)
          }
        )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"should_be" => "wiped"}
        })

      assert_reply ref, :ok, nil

      run = Lightning.Repo.reload!(run)
      assert run.final_dataclip_id != nil

      final_dataclip =
        from(d in Dataclip, where: d.id == ^run.final_dataclip_id)
        |> Lightning.Repo.one!()

      assert final_dataclip.wiped_at != nil
    end

    @tag run_state: :started
    test "run:complete without final state fields is backward compatible", %{
      socket: socket,
      run: run
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "success"
        })

      assert_reply ref, :ok, nil

      run = Lightning.Repo.reload!(run)
      assert run.state == :success
      assert run.final_dataclip_id == nil
    end
  end

  describe "webhook response broadcasting" do
    setup [:create_user, :create_project]

    setup %{project: project} do
      dataclip = insert(:http_request_dataclip, project: project)

      trigger =
        build(:trigger,
          type: :webhook,
          enabled: true,
          webhook_reply: :after_completion
        )

      job = build(:job)

      %{triggers: [trigger], jobs: [job]} =
        workflow =
        build(:workflow, project: project)
        |> with_trigger(trigger)
        |> with_job(job)
        |> with_edge({trigger, job}, condition_type: :always)
        |> insert()

      work_order =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip
        )

      run =
        insert(:run,
          work_order: work_order,
          starting_trigger: trigger,
          dataclip: dataclip,
          state: :started,
          options:
            Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
              project_id: project.id
            })
            |> Map.new()
        )

      %{run: run, work_order: work_order, trigger: trigger, job: job}
    end

    setup [:create_socket, :join_run_channel]

    setup %{work_order: work_order} do
      Phoenix.PubSub.subscribe(
        Lightning.PubSub,
        "work_order:#{work_order.id}:webhook_response"
      )

      :ok
    end

    test "does not broadcast when webhook_reply is not :after_completion", %{
      socket: socket,
      run: run,
      job: job,
      trigger: trigger
    } do
      trigger
      |> Ecto.Changeset.change(webhook_reply: :before_start)
      |> Repo.update!()

      complete_step(socket, run, job,
        webhook_response: %{"status" => 200, "body" => %{"data" => "ok"}}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil
      refute_receive {:webhook_response, _, _}
    end

    test "broadcasts envelope with final state on success with no captured response",
         %{
           socket: socket,
           run: run,
           work_order: work_order
         } do
      final_state = %{"data" => %{"result" => "ok"}}

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => final_state
        })

      assert_reply ref, :ok, nil
      assert_receive {:webhook_response, 201, body}

      assert %{data: ^final_state, meta: meta} = body
      assert meta.run_id == run.id
      assert meta.work_order_id == work_order.id
      assert meta.state == :success
    end

    test "broadcasts security message on error with no captured response", %{
      socket: socket
    } do
      ref =
        push(socket, "run:complete", %{
          "reason" => "fail",
          "error_type" => "UserError",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 201,
                      %{data: %{message: message}, meta: _meta}}

      assert message =~ "failed"
      assert message =~ "security policy"
    end

    test "uses configured success_code on success", %{
      socket: socket,
      trigger: trigger
    } do
      put_webhook_config(trigger, success_code: 200)

      final_state = %{"data" => "ok"}

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => final_state
        })

      assert_reply ref, :ok, nil
      assert_receive {:webhook_response, 200, %{data: ^final_state, meta: _meta}}
    end

    test "uses configured error_code on error", %{
      socket: socket,
      trigger: trigger
    } do
      put_webhook_config(trigger, error_code: 422)

      ref =
        push(socket, "run:complete", %{
          "reason" => "fail",
          "error_type" => "UserError",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 422,
                      %{data: %{message: _}, meta: _meta}}
    end

    test "uses 201 on success when only error_code is configured", %{
      socket: socket,
      trigger: trigger
    } do
      put_webhook_config(trigger, error_code: 422)

      final_state = %{"data" => "ok"}

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => final_state
        })

      assert_reply ref, :ok, nil
      assert_receive {:webhook_response, 201, %{data: ^final_state, meta: _meta}}
    end

    test "does not broadcast for runs with no starting trigger", %{
      socket: socket,
      run: run,
      job: job
    } do
      run
      |> Ecto.Changeset.change(
        starting_trigger_id: nil,
        starting_job_id: job.id
      )
      |> Repo.update!()

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil
      refute_receive {:webhook_response, _, _}
    end

    test "captured webhook_response from step:complete overrides config", %{
      socket: socket,
      run: run,
      job: job,
      trigger: trigger
    } do
      put_webhook_config(trigger, success_code: 999)

      override_body = %{"custom" => "response"}

      complete_step(socket, run, job,
        webhook_response: %{"status" => 200, "body" => override_body}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 200,
                      %{data: ^override_body, meta: _meta}}
    end

    test "last step:complete with a webhook_response wins (last-write-wins)",
         %{
           socket: socket,
           run: run,
           job: job
         } do
      complete_step(socket, run, job,
        webhook_response: %{"status" => 201, "body" => %{"first" => true}}
      )

      last_body = %{"last" => true}

      complete_step(socket, run, job,
        webhook_response: %{"status" => 202, "body" => last_body}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil
      assert_receive {:webhook_response, 202, %{data: ^last_body, meta: _meta}}
    end

    test "step without webhook_response does not clear a previously captured one",
         %{
           socket: socket,
           run: run,
           job: job
         } do
      captured_body = %{"captured" => true}

      complete_step(socket, run, job,
        webhook_response: %{"status" => 200, "body" => captured_body}
      )

      complete_step(socket, run, job, [])

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 200,
                      %{data: ^captured_body, meta: _meta}}
    end

    test "float status in webhook_response is normalised to integer", %{
      socket: socket,
      run: run,
      job: job
    } do
      override_body = %{"ok" => true}

      complete_step(socket, run, job,
        webhook_response: %{"status" => 200.0, "body" => override_body}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 200,
                      %{data: ^override_body, meta: _meta}}
    end

    test "webhook_response with only status uses default body envelope", %{
      socket: socket,
      run: run,
      job: job
    } do
      final_state = %{"data" => "ok"}

      complete_step(socket, run, job, webhook_response: %{"status" => 200})

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => final_state
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 200, %{data: ^final_state, meta: _meta}}
    end

    test "webhook_response with only body uses config status code", %{
      socket: socket,
      run: run,
      job: job,
      trigger: trigger
    } do
      put_webhook_config(trigger, success_code: 202)

      custom_body = %{"data" => "ok"}

      complete_step(socket, run, job, webhook_response: %{"body" => custom_body})

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil
      assert_receive {:webhook_response, 202, %{data: ^custom_body, meta: _meta}}
    end

    test "webhook_response with only body falls back to 201 when no config", %{
      socket: socket,
      run: run,
      job: job
    } do
      custom_body = %{"data" => "ok"}

      complete_step(socket, run, job, webhook_response: %{"body" => custom_body})

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil
      assert_receive {:webhook_response, 201, %{data: ^custom_body, meta: _meta}}
    end

    test "malformed status in webhook_response yields 201 with explanation", %{
      socket: socket,
      run: run,
      job: job
    } do
      complete_step(socket, run, job,
        webhook_response: %{"status" => "two hundred"}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 201,
                      %{data: %{message: message}, meta: _meta}}

      assert message =~ "webhook_response was malformed"
      assert message =~ "status"
    end

    test "malformed body in webhook_response yields 201 with explanation", %{
      socket: socket,
      run: run,
      job: job
    } do
      complete_step(socket, run, job,
        webhook_response: %{"body" => "not a json object"}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "success",
          "final_state" => %{"data" => "ok"}
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 201,
                      %{data: %{message: message}, meta: _meta}}

      assert message =~ "webhook_response was malformed"
      assert message =~ "body"
    end

    test "malformed webhook_response on failed run uses default error status",
         %{
           socket: socket,
           run: run,
           job: job
         } do
      complete_step(socket, run, job,
        webhook_response: %{"status" => "two hundred"}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "fail",
          "error_type" => "UserError",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 201,
                      %{data: %{message: message}, meta: _meta}}

      assert message =~ "webhook_response was malformed"
    end

    test "malformed webhook_response on failed run uses configured error_code",
         %{
           socket: socket,
           run: run,
           job: job,
           trigger: trigger
         } do
      put_webhook_config(trigger, error_code: 422)

      complete_step(socket, run, job,
        webhook_response: %{"body" => "not a json object"}
      )

      ref =
        push(socket, "run:complete", %{
          "reason" => "fail",
          "error_type" => "UserError",
          "error_message" => nil
        })

      assert_reply ref, :ok, nil

      assert_receive {:webhook_response, 422,
                      %{data: %{message: message}, meta: _meta}}

      assert message =~ "webhook_response was malformed"
    end
  end

  defp put_webhook_config(trigger, attrs) do
    alias Lightning.Workflows.Triggers.WebhookResponseConfig
    config = struct(WebhookResponseConfig, attrs)

    trigger
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(:webhook_response_config, config)
    |> Repo.update!()
  end

  defp complete_step(socket, run, job, opts) do
    step = insert(:step, runs: [run], job: job)

    payload =
      %{
        "step_id" => step.id,
        "output_dataclip_id" => Ecto.UUID.generate(),
        "output_dataclip" => %{"foo" => "bar"},
        "reason" => "normal"
      }
      |> maybe_put("webhook_response", Keyword.get(opts, :webhook_response))

    ref = push(socket, "step:complete", payload)
    assert_reply ref, :ok, %{step_id: _}
    step
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp create_socket_and_run(context) do
    merge_setups(context, [
      :create_project,
      :create_workflow,
      :create_run,
      :create_socket,
      :join_run_channel
    ])
  end

  defp create_user(_context) do
    %{user: insert(:user)}
  end

  defp create_project(%{user: user} = context) do
    %{
      project:
        insert(:project,
          project_users: [%{user: user}],
          retention_policy: fn ->
            context[:project_retention_policy] ||
              %Lightning.Projects.Project{}.retention_policy
          end
        )
    }
  end

  defp create_workflow(context) do
    assert_context_keys(context, [:project, :credential])

    %{credential: credential, project: project} = context
    trigger = build(:trigger, type: :webhook, enabled: true)

    job =
      build(:job,
        adaptor: "@openfn/language-common@1.6.2",
        body: ~s[fn(state => { return {...state, extra: "data"} })],
        project_credential: %{credential: credential, project: project}
      )

    workflow =
      %{triggers: [trigger]} =
      build(:workflow, project: project)
      |> with_trigger(trigger)
      |> with_job(job)
      |> with_edge({trigger, job}, %{
        condition_type: :js_expression,
        condition_expression: "state.a == 33"
      })
      |> insert()

    {:ok, snapshot} = Workflows.Snapshot.create(workflow)

    %{workflow: workflow, job: job, trigger: trigger, snapshot: snapshot}
  end

  defp create_run(context) do
    assert_context_keys(context, [
      :project,
      :credential,
      :workflow,
      :trigger,
      :snapshot
    ])

    %{
      project: project,
      credential: credential,
      workflow: workflow,
      trigger: trigger,
      snapshot: snapshot
    } = context

    dataclip =
      insert(:http_request_dataclip, project: project)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: dataclip,
        snapshot: snapshot
      )

    run =
      insert(:run,
        work_order: work_order,
        starting_trigger: trigger,
        dataclip: dataclip,
        snapshot: snapshot,
        state: Map.get(context, :run_state, :available),
        options:
          Lightning.Extensions.MockUsageLimiter.get_run_options(%Context{
            project_id: project.id
          })
          |> Map.new()
      )

    %{
      run: run,
      workflow: workflow,
      credential: credential,
      dataclip: dataclip
    }
  end

  defp create_socket(context) do
    # `socket/3` bypasses `WorkerSocket.connect/2`, so these claims are assigned
    # rather than verified — but they are still the shape ws-worker sends.
    claims = ws_worker_claims()

    assigns = %{
      token: raw_worker_token(claims),
      claims: claims,
      api_version: context[:api_version]
    }

    socket =
      LightningWeb.WorkerSocket
      |> socket("socket_id", assigns)

    %{socket: socket}
  end

  defp join_run_channel(%{run: run, socket: socket}) do
    {:ok, _, socket} =
      socket
      |> subscribe_and_join(
        LightningWeb.RunChannel,
        "run:#{run.id}",
        %{
          "token" =>
            Workers.generate_run_token(run, %Lightning.Runs.RunOptions{
              run_timeout_ms: 2
            })
        }
      )

    %{socket: socket}
  end

  # ✅ Updated to use credential_bodies structure
  defp set_google_credential(_context) do
    expires_at =
      DateTime.utc_now()
      |> DateTime.add(-299, :second)
      |> DateTime.to_unix()

    user = insert(:user)
    oauth_client = insert(:oauth_client)

    credential =
      insert(:credential,
        name: "Test Googlesheets Credential",
        user: user,
        schema: "oauth",
        oauth_client: oauth_client
      )
      |> with_body(%{
        name: "main",
        body: %{
          "sandbox" => false,
          "access_token" => "ya29.a0AWY7CknfkidjXaoDTuNi",
          "expires_at" => expires_at,
          "refresh_token" => "1//03dATMQTmE5NSCgYIARAAGAMSNwF",
          "scope" => "https://www.googleapis.com/auth/spreadsheets",
          "token_type" => "Bearer"
        }
      })

    {:ok, credential: credential, user: user}
  end

  defp get_dataclip_with_body(dataclip_id) do
    from(d in Dataclip, select: %{d | body: d.body})
    |> Repo.get(dataclip_id)
  end

  # Inserts a completed step belonging to its own run in the given project.
  defp insert_step(project) do
    %{jobs: [job], triggers: [trigger]} =
      workflow = insert(:simple_workflow, project: project)

    {:ok, snapshot} = Workflows.Snapshot.create(workflow)
    dataclip = insert(:dataclip, project: project)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: dataclip,
        snapshot: snapshot
      )

    run =
      insert(:run,
        work_order: work_order,
        starting_trigger: trigger,
        dataclip: dataclip,
        snapshot: snapshot
      )

    insert(:step, runs: [run], job: job, exit_reason: "success")
  end

  # Browser clients reach the channel through `UserSocket`, so their standing
  # comes from the session token rather than a worker run token.
  defp connect_browser_socket(user) do
    session_token = Lightning.Accounts.generate_user_session_token(user)
    token = Phoenix.Token.encrypt(@endpoint, "user socket", session_token)
    {:ok, socket} = connect(LightningWeb.UserSocket, %{"token" => token})
    socket
  end

  # A run a worker can be handed, with the work order chain it needs.
  defp run_in(project, opts \\ []) do
    %{triggers: [trigger]} =
      workflow = insert(:simple_workflow, project: project)

    {:ok, snapshot} = Workflows.Snapshot.create(workflow)
    dataclip = insert(:dataclip, project: project)

    work_order =
      insert(:workorder,
        workflow: workflow,
        trigger: trigger,
        dataclip: dataclip,
        snapshot: snapshot
      )

    [
      work_order: work_order,
      starting_trigger: trigger,
      dataclip: dataclip,
      snapshot: snapshot
    ]
    |> Keyword.merge(opts)
    |> then(&insert(:run, &1))
  end

  # Browser client tests
  describe "joining the run:* channel as browser client" do
    setup do
      user = insert(:user)
      project = insert(:project)
      insert(:project_user, user: user, project: project)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow, type: :webhook)
      dataclip = insert(:dataclip, project: project)
      snapshot = insert(:snapshot, workflow: workflow)

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      session_token = Lightning.Accounts.generate_user_session_token(user)
      token = Phoenix.Token.encrypt(@endpoint, "user socket", session_token)
      {:ok, socket} = connect(LightningWeb.UserSocket, %{"token" => token})

      %{
        socket: socket,
        run: run,
        user: user,
        project: project,
        workflow: workflow
      }
    end

    test "allows authorized user to join", %{socket: socket, run: run} do
      assert {:ok, _reply, _socket} =
               subscribe_and_join(socket, "run:#{run.id}", %{})
    end

    test "rejects unauthorized user", %{socket: socket} do
      other_project = insert(:project)
      other_workflow = insert(:workflow, project: other_project)
      other_trigger = insert(:trigger, workflow: other_workflow, type: :webhook)
      other_dataclip = insert(:dataclip, project: other_project)
      other_snapshot = insert(:snapshot, workflow: other_workflow)

      other_workorder =
        insert(:workorder,
          workflow: other_workflow,
          trigger: other_trigger,
          dataclip: other_dataclip,
          snapshot: other_snapshot
        )

      other_run =
        insert(:run,
          work_order: other_workorder,
          starting_trigger: other_trigger,
          dataclip: other_dataclip,
          snapshot: other_snapshot
        )

      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(socket, "run:#{other_run.id}", %{})
    end

    test "rejects non-existent run", %{socket: socket} do
      fake_id = Ecto.UUID.generate()

      assert {:error, %{reason: "not_found"}} =
               subscribe_and_join(socket, "run:#{fake_id}", %{})
    end

    # The `/mfa_required` page a blocked member lands on still renders their
    # session token, so that session can open the socket by hand. The check has
    # to hold on the join, not only on the LiveView mount.
    test "rejects a member of an MFA-required project who has not enrolled" do
      user = insert(:user, mfa_enabled: false)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: user, role: :admin}]
        )

      run = run_in(project)

      assert {:error, %{reason: "unauthorized"}} =
               user
               |> connect_browser_socket()
               |> subscribe_and_join("run:#{run.id}", %{}),
             "an unenrolled member joined a run channel on a project that " <>
               "requires MFA — this streams log lines and step dataclips"
    end

    # Control: without it, a policy that refuses everybody would pass.
    test "admits a member of an MFA-required project who has enrolled" do
      user = insert(:user, mfa_enabled: true)

      project =
        insert(:project,
          requires_mfa: true,
          project_users: [%{user: user, role: :admin}]
        )

      run = run_in(project)

      assert {:ok, _reply, _socket} =
               user
               |> connect_browser_socket()
               |> subscribe_and_join("run:#{run.id}", %{})
    end
  end

  describe "handle_in fetch:run for browser clients" do
    setup do
      user = insert(:user)
      project = insert(:project)
      insert(:project_user, user: user, project: project)
      workflow = insert(:workflow, project: project)
      job = insert(:job, workflow: workflow)
      trigger = insert(:trigger, workflow: workflow, type: :webhook)
      dataclip = insert(:dataclip, project: project)
      snapshot = insert(:snapshot, workflow: workflow)

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          starting_job: job,
          created_by: user,
          dataclip: dataclip,
          snapshot: snapshot
        )

      step = insert(:step, job: job, runs: [run])

      session_token = Lightning.Accounts.generate_user_session_token(user)
      token = Phoenix.Token.encrypt(@endpoint, "user socket", session_token)
      {:ok, socket} = connect(LightningWeb.UserSocket, %{"token" => token})

      {:ok, _reply, socket} =
        subscribe_and_join(socket, "run:#{run.id}", %{})

      %{socket: socket, run: run, step: step, job: job}
    end

    test "returns run with associations", %{
      socket: socket,
      run: run,
      step: step
    } do
      ref = push(socket, "fetch:run", %{})

      assert_reply ref, :ok, %{run: returned_run}

      # In test environment, data is returned as structs not JSON
      assert returned_run.id == run.id
      assert is_list(returned_run.steps)
      assert length(returned_run.steps) == 1
      assert List.first(returned_run.steps).id == step.id
      assert List.first(returned_run.steps).job.id == step.job_id
    end
  end

  describe "handle_in fetch:logs for browser clients" do
    setup do
      user = insert(:user)
      project = insert(:project)
      insert(:project_user, user: user, project: project)
      workflow = insert(:workflow, project: project)
      trigger = insert(:trigger, workflow: workflow, type: :webhook)
      dataclip = insert(:dataclip, project: project)
      snapshot = insert(:snapshot, workflow: workflow)

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      insert(:log_line,
        run: run,
        message: "Test log message 1",
        timestamp: DateTime.utc_now()
      )

      insert(:log_line,
        run: run,
        message: "Test log message 2",
        timestamp: DateTime.utc_now()
      )

      session_token = Lightning.Accounts.generate_user_session_token(user)
      token = Phoenix.Token.encrypt(@endpoint, "user socket", session_token)
      {:ok, socket} = connect(LightningWeb.UserSocket, %{"token" => token})

      {:ok, _reply, socket} =
        subscribe_and_join(socket, "run:#{run.id}", %{})

      %{socket: socket, run: run}
    end

    test "returns log lines for run", %{socket: socket} do
      ref = push(socket, "fetch:logs", %{})

      assert_reply ref, :ok, %{logs: logs}

      assert is_list(logs)
      assert length(logs) == 2
    end
  end

  describe "handle_info for browser client events" do
    setup do
      user = insert(:user)
      project = insert(:project)
      insert(:project_user, user: user, project: project)
      workflow = insert(:workflow, project: project)
      job = insert(:job, workflow: workflow)
      trigger = insert(:trigger, workflow: workflow, type: :webhook)
      dataclip = insert(:dataclip, project: project)

      # Create snapshot with the job included
      {:ok, snapshot} = Workflows.Snapshot.create(workflow)

      workorder =
        insert(:workorder,
          workflow: workflow,
          trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot
        )

      run =
        insert(:run,
          work_order: workorder,
          starting_trigger: trigger,
          dataclip: dataclip,
          snapshot: snapshot,
          state: :started
        )

      session_token = Lightning.Accounts.generate_user_session_token(user)
      token = Phoenix.Token.encrypt(@endpoint, "user socket", session_token)
      {:ok, socket} = connect(LightningWeb.UserSocket, %{"token" => token})

      {:ok, _reply, socket} =
        subscribe_and_join(socket, "run:#{run.id}", %{})

      %{socket: socket, run: run, job: job, project: project, snapshot: snapshot}
    end

    test "forwards run updated event", %{socket: _socket, run: run} do
      {:ok, updated_run} =
        run
        |> Lightning.Run.complete(%{
          state: :success,
          finished_at: DateTime.utc_now()
        })
        |> Lightning.Repo.update()

      Lightning.Runs.Events.run_updated(updated_run)

      assert_push "run:updated", %{run: pushed_run}
      assert pushed_run.state == :success
    end

    test "forwards step started event", %{
      socket: _socket,
      run: run,
      job: job,
      project: project
    } do
      input_dataclip = insert(:dataclip, project: project)

      {:ok, step} =
        Lightning.Runs.start_step(run, %{
          step_id: Ecto.UUID.generate(),
          job_id: job.id,
          input_dataclip_id: input_dataclip.id,
          started_at: DateTime.utc_now()
        })

      assert_push "step:started", %{step: pushed_step}
      assert pushed_step.id == step.id
      assert pushed_step.job.id == job.id
    end

    test "forwards step completed event", %{
      socket: _socket,
      run: run,
      job: job,
      project: project
    } do
      input_dataclip = insert(:dataclip, project: project)

      {:ok, step} =
        Lightning.Runs.start_step(run, %{
          step_id: Ecto.UUID.generate(),
          job_id: job.id,
          input_dataclip_id: input_dataclip.id,
          started_at: DateTime.utc_now()
        })

      {:ok, completed_step} =
        Lightning.Runs.complete_step(
          %{
            "step_id" => step.id,
            "output_dataclip" => %{"foo" => "bar"},
            "output_dataclip_id" => Ecto.UUID.generate(),
            "reason" => "success",
            "finished_at" => DateTime.utc_now(),
            "run_id" => run.id,
            "project_id" => project.id
          },
          %Lightning.Runs.RunOptions{}
        )

      assert_push "step:completed", %{step: pushed_step}
      assert pushed_step.id == completed_step.id
      assert pushed_step.exit_reason == "success"
    end

    test "forwards log appended event", %{socket: _socket, run: run} do
      {:ok, log_line} =
        Lightning.Runs.append_run_log(run, %{
          message: "test message",
          level: :info,
          source: "TEST",
          timestamp: DateTime.utc_now()
        })

      assert_push "logs", %{logs: [pushed_log]}
      assert pushed_log.id == log_line.id
      assert pushed_log.message == "test message"
    end
  end

  describe "project access revocation for browser clients" do
    setup do
      owner = insert(:user)
      member = insert(:user)

      project =
        insert(:project,
          project_users: [
            %{user_id: owner.id, role: :owner},
            %{user_id: member.id, role: :editor}
          ]
        )

      run = run_in(project)

      {:ok, _reply, socket} =
        member
        |> connect_browser_socket()
        |> subscribe_and_join("run:#{run.id}", %{})

      %{
        actor: insert(:user),
        member: member,
        project: project,
        run: run,
        socket: socket
      }
    end

    test "stops the channel when the joined user is removed from the project",
         %{actor: actor, member: member, project: project, socket: socket} do
      channel_pid = socket.channel_pid
      monitor_ref = Process.monitor(channel_pid)

      remove_member(project, member, actor)

      assert_receive {:DOWN, ^monitor_ref, :process, ^channel_pid, :normal}
    end

    test "stops streaming run data once the joined user is removed", %{
      actor: actor,
      member: member,
      project: project,
      run: run,
      socket: socket
    } do
      # Positive control: the stream is live before the removal.
      append_log(run, "before removal")
      assert_push "logs", %{logs: [%{message: "before removal"}]}

      monitor_ref = Process.monitor(socket.channel_pid)
      remove_member(project, member, actor)
      assert_receive {:DOWN, ^monitor_ref, :process, _pid, :normal}

      append_log(run, "after removal")

      refute_push "logs", %{logs: [%{message: "after removal"}]}
    end

    test "leaves the channel joined when a different member is removed", %{
      actor: actor,
      project: project,
      run: run,
      socket: socket
    } do
      other_member = insert(:user)

      insert(:project_user,
        project: project,
        user: other_member,
        role: :editor
      )

      remove_member(project, other_member, actor)

      # The broadcast is delivered before this push, so once the channel has
      # replied it has necessarily already handled the membership event.
      ref = push(socket, "fetch:logs", %{})
      assert_reply ref, :ok, %{logs: _}
      assert Process.alive?(socket.channel_pid)

      append_log(run, "still a member")
      assert_push "logs", %{logs: [%{message: "still a member"}]}
    end

    test "leaves the channel joined when the user is removed from another project",
         %{actor: actor, member: member, socket: socket} do
      other_project =
        insert(:project,
          project_users: [
            %{user_id: insert(:user).id, role: :owner},
            %{user_id: member.id, role: :editor}
          ]
        )

      remove_member(other_project, member, actor)

      ref = push(socket, "fetch:logs", %{})
      assert_reply ref, :ok, %{logs: _}
      assert Process.alive?(socket.channel_pid)
    end

    test "stops a support user's channel when the project withdraws support access",
         %{actor: actor, project: project, run: run} do
      Mox.stub(
        Lightning.Extensions.MockProjectHook,
        :handle_project_validation,
        & &1
      )

      {:ok, project} =
        Lightning.Projects.update_project(
          project,
          %{allow_support_access: true},
          actor
        )

      support_user = insert(:user, support_user: true)

      {:ok, _reply, socket} =
        support_user
        |> connect_browser_socket()
        |> subscribe_and_join("run:#{run.id}", %{})

      monitor_ref = Process.monitor(socket.channel_pid)

      {:ok, _project} =
        Lightning.Projects.update_project(
          project,
          %{allow_support_access: false},
          actor
        )

      assert_receive {:DOWN, ^monitor_ref, :process, _pid, :normal}
    end

    # Project-wide, with no user on the event: the policies refuse a wound-down
    # project to everybody, so every browser socket streaming its runs goes.
    test "stops the channel when the project is scheduled for deletion", %{
      project: project,
      run: run,
      socket: socket
    } do
      # Positive control: the stream is live before the wind-down.
      append_log(run, "before scheduling")
      assert_push "logs", %{logs: [%{message: "before scheduling"}]}

      monitor_ref = Process.monitor(socket.channel_pid)

      {:ok, _project} = Lightning.Projects.schedule_project_deletion(project)

      assert_receive {:DOWN, ^monitor_ref, :process, _pid, :normal}

      append_log(run, "after scheduling")

      refute_push "logs", %{logs: [%{message: "after scheduling"}]}
    end

    test "leaves the channel joined when another project is scheduled for deletion",
         %{socket: socket} do
      other_project =
        insert(:project, project_users: [%{user: insert(:user), role: :owner}])

      {:ok, _project} =
        Lightning.Projects.schedule_project_deletion(other_project)

      ref = push(socket, "fetch:logs", %{})
      assert_reply ref, :ok, %{logs: _}
      assert Process.alive?(socket.channel_pid)
    end
  end

  defp remove_member(project, user, actor) do
    project
    |> Lightning.Projects.get_project_user(user)
    |> Lightning.Projects.delete_project_user!(actor)
  end

  defp append_log(run, message) do
    {:ok, _log_line} =
      Lightning.Runs.append_run_log(run, %{
        message: message,
        level: :info,
        source: "TEST",
        timestamp: DateTime.utc_now()
      })
  end
end
