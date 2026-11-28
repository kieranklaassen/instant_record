require "json"
require "uri"

module InstantRecord
  module Testing
    # Executes shared model, controller, sync, 32-bit boundary, identity-reset,
    # mid-bootstrap-abort, split-SSE, and frontend/http.js assertions simultaneously
    # across all active runtimes (CRuby, Wasm AppHost, Native C ABI Fiddle) and
    # asserts empty WASI/native stderr plus bit-for-bit convergence.
    class ParitySuite
      MODELS = Testing::DEFAULT_MODELS
      ENDPOINT = Testing::DEFAULT_ENDPOINT
      HTTP_SUCCESS_STATUSES = [200, 302, 303].freeze
      IDENTITY_SEED_NOTES = [
        ["n-everyone", "Public note", "all", "everyone", "ada"],
        ["n-members", "Members note", "team", "members", "ben"],
        ["n-admins", "Payroll", "secret", "admins", "ada"],
        ["n-ada", "Ada private", "mine", "owner", "ada"],
        ["n-ben", "Ben private", "mine", "owner", "ben"]
      ].freeze

      ScenarioResult = Struct.new(:name, :runtimes, :elapsed_ms, :status, keyword_init: true)

      def initialize(runtimes:, artifacts:, rails_app: nil, database_url: nil, out: $stdout)
        @runtime_names = Array(runtimes).map(&:to_sym)
        @artifacts = artifacts
        @rails_app = rails_app
        @database_url = database_url
        @out = out
      end

      def run
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        Testing.with_runtime_harness(
          runtime_names: @runtime_names,
          artifacts: @artifacts,
          rails_app: @rails_app,
          database_url: @database_url,
          models: MODELS
        ) do |server, network, drivers|
          @server = server
          @network = network
          @drivers = drivers

          @out.puts "InstantRecord dual-runtime parity (#{@server.backend_label}; runtimes: #{@runtime_names.join(', ')})"
          results = scenarios.map { |scenario_name| run_scenario(scenario_name) }

          total_ms = Testing.elapsed_ms(started)
          @out.puts "All #{results.size} parity scenarios passed across [#{@runtime_names.join(', ')}] in #{total_ms}ms."
          { ok: true, backend: @server.backend_label, runtimes: @runtime_names, scenarios: results, elapsed_ms: total_ms }
        end
      end

      private

      def run_scenario(scenario_name)
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @server.reset_data!
        @network.heal_all!
        send(:"scenario_#{scenario_name}")
        ms = Testing.elapsed_ms(t0)
        @out.puts "  [PASS] #{scenario_name} (#{ms}ms)"
        ScenarioResult.new(name: scenario_name, runtimes: @runtime_names, elapsed_ms: ms, status: :passed)
      end

      def scenarios
        list = %i[
          boot_and_config_32bit_safety
          controller_crud_and_outbox_sync
          server_only_validation_rejection_rollback
          int32_boundary_values
          identity_scoping_switch_and_reset
          mid_bootstrap_abort_and_idempotent_retry
          split_sse_framing_and_echo_suppression
          write_status_from_waiting_to_settled
        ]
        list << :frontend_http_compiled_fetch_path if @runtime_names.include?(:wasm)
        list
      end

      def spawn_clients(prefix, identity: nil)
        @drivers.each_with_object({}) do |(rt, driver), acc|
          cid = "#{prefix}_#{rt}"
          @network.register_client(cid, identity: identity)
          acc[rt] = driver.create_client(cid)
        end
      end

      def assert_equal!(expected, actual, message)
        return if expected == actual

        raise ParityMismatch, "#{message}\nExpected: #{expected.inspect}\nActual:   #{actual.inspect}"
      end

      def assert_true!(cond, message)
        raise ParityMismatch, message unless cond
      end

      def assert_http_success!(response, label)
        assert_true!(HTTP_SUCCESS_STATUSES.include?(response[:status]), "#{label} returned #{response[:status]}")
      end

      def change_event_payload(record, type: "Issue", operation: "create", version: record.server_version)
        JSON.generate(
          "type" => type,
          "id" => record.id,
          "operation" => operation,
          "version" => version,
          "attributes" => InstantRecord.wire_attributes(record.attributes)
        )
      end

      def sse_change_frame(cursor, payload)
        "id: #{cursor}\nevent: change\ndata: #{payload}\n\n"
      end

      # Assert all clients match the authoritative server's visible state AND
      # match each other bit-for-bit in canonical JSON.
      def assert_converged!(clients, identity: nil, label:)
        expected_tables = @server.visible_state(identity: identity)
        expected_json = Testing.canonical_json(expected_tables)

        snapshots = {}
        canonical_by_rt = {}
        clients.each do |rt, client|
          snap = client.snapshot_state(model_names: MODELS)
          snapshots[rt] = snap

          assert_equal!(0, snap[:pending], "#{label} [#{rt}]: expected pending=0 after convergence")
          snap[:sync_states].each do |model, rows|
            unsynced = rows.reject { |r| r["sync_state"] == "synced" }
            assert_true!(unsynced.empty?, "#{label} [#{rt}]: unsynced #{model} rows remain: #{unsynced.inspect}")
          end

          actual_json = Testing.canonical_json(snap[:tables])
          unless actual_json == expected_json
            raise ConvergenceError,
              "#{label} [#{rt}] diverged from authoritative server (#{@server.backend_label}):\n" \
              "--- server ---\n#{expected_json}\n--- #{rt} ---\n#{actual_json}"
          end
          canonical_by_rt[rt] = actual_json
        end

        # Cross-runtime bit-for-bit comparison.
        ref_rt, ref_json = canonical_by_rt.first
        canonical_by_rt.each do |rt, other_json|
          next if rt == ref_rt
          next if other_json == ref_json

          raise ParityMismatch,
            "#{label}: #{rt} diverged from #{ref_rt}:\n--- #{ref_rt} ---\n#{ref_json}\n--- #{rt} ---\n#{other_json}"
        end

        snapshots
      end

      def converge_all!(clients, rounds: 4)
        rounds.times do
          clients.each_value { |c| c.sync(ENDPOINT) }
        end
      end

      # 1. Boot & 32-bit config safety (catches wasm32 RangeError on boot/first sync).
      def scenario_boot_and_config_32bit_safety
        clients = spawn_clients("boot")
        clients.each do |rt, client|
          state = client.sync_state
          assert_equal!(false, state[:bootstrapped], "boot [#{rt}]: must start unbootstrapped")
          assert_equal!(0, state[:cursor], "boot [#{rt}]: cursor must start at 0")
          assert_equal!(0, state[:pending], "boot [#{rt}]: pending must start at 0")

          plan = client.sync_plan
          assert_equal!(true, plan["bootstrap"], "boot [#{rt}]: sync_plan must request bootstrap")
          assert_equal!("", plan["push"], "boot [#{rt}]: sync_plan push must be empty")

          res = client.sync(ENDPOINT)
          assert_equal!(0, res[:exit], "boot [#{rt}]: sync exit must be 0")
          assert_equal!(0, res[:pending], "boot [#{rt}]: pending must be 0 after empty bootstrap")
          assert_equal!(true, client.sync_state[:bootstrapped], "boot [#{rt}]: must be bootstrapped after sync")
        end

        assert_converged!(clients, label: "boot_and_config_32bit_safety")
      end

      # 2. Model & controller CRUD (GET/POST/PATCH/DELETE via _method) + outbox sync.
      def scenario_controller_crud_and_outbox_sync
        clients = spawn_clients("crud")
        converge_all!(clients, rounds: 1)

        created_ids = clients.each_with_object({}) do |(rt, client), acc|
          acc[rt] = create_and_patch_issue(rt, client)
        end

        # All runtimes now pull each other's issues and converge.
        converge_all!(clients, rounds: 2)
        snaps = assert_converged!(clients, label: "crud_after_create_and_patch")
        assert_equal!(clients.size, snaps.values.first[:tables]["Issue"].size, "crud: all clients' issues must be present")
        snaps.values.first[:tables]["Issue"].each do |row|
          assert_equal!("done", row["state"], "crud: PATCH state=done must converge on #{row['id']}")
        end

        # DELETE via _method=delete from the first runtime and verify convergence everywhere.
        first_rt = clients.keys.first
        victim_id = created_ids[first_rt]
        del_res = clients[first_rt].request("POST", "/todo/issues/#{victim_id}", body: URI.encode_www_form("_method" => "delete"))
        assert_http_success!(del_res, "crud [#{first_rt}]: DELETE")

        converge_all!(clients, rounds: 2)
        snaps_after = assert_converged!(clients, label: "crud_after_delete")
        assert_equal!(clients.size - 1, snaps_after.values.first[:tables]["Issue"].size, "crud: deleted issue must be gone everywhere")
      end

      def create_and_patch_issue(rt, client)
        title = "Parity issue from #{rt}"
        post_res = client.request("POST", "/todo/issues", body: URI.encode_www_form("issue[title]" => title))
        assert_http_success!(post_res, "crud [#{rt}]: POST /todo/issues")

        index_res = client.request("GET", "/todo")
        assert_equal!(200, index_res[:status], "crud [#{rt}]: GET /todo status")
        assert_true!(index_res[:body].include?(title), "crud [#{rt}]: GET /todo body missing #{title.inspect}")

        plan = client.sync_plan
        assert_true!(!plan["push"].to_s.empty?, "crud [#{rt}]: sync_plan must carry queued create mutation")
        assert_equal!(1, client.sync_state[:pending], "crud [#{rt}]: pending must be 1 before sync")

        snap = client.snapshot_state(model_names: MODELS)
        created = snap[:tables]["Issue"].find { |r| r["title"] == title }
        assert_true!(!created.nil?, "crud [#{rt}]: created Issue missing from local SQLite")

        # PATCH via Rails form _method=patch.
        patch_res = client.request("POST", "/todo/issues/#{created['id']}", body: URI.encode_www_form("_method" => "patch", "done" => "1"))
        assert_http_success!(patch_res, "crud [#{rt}]: PATCH")

        client.sync(ENDPOINT)
        created["id"]
      end

      # 3. Server-only validation rejection ("reject me") & rollback alongside a valid write.
      def scenario_server_only_validation_rejection_rollback
        clients = spawn_clients("reject")
        converge_all!(clients, rounds: 1)

        clients.each do |rt, client|
          client.local_write(model: "Issue", operation: "create", attributes: { "title" => "reject me" })
          client.local_write(model: "Issue", operation: "create", attributes: { "title" => "keep from #{rt}" })
          assert_equal!(2, client.sync_state[:pending], "reject [#{rt}]: both writes must queue optimistically")

          res = client.sync(ENDPOINT)
          assert_equal!(0, res[:pending], "reject [#{rt}]: rejected mutation must not jam the outbox")
        end

        converge_all!(clients, rounds: 2)
        snaps = assert_converged!(clients, label: "server_only_validation_rejection")
        titles = snaps.values.first[:tables]["Issue"].map { |r| r["title"] }
        assert_true!(!titles.include?("reject me"), "reject: 'reject me' must be rolled back everywhere")
        clients.each_key do |rt|
          assert_true!(titles.include?("keep from #{rt}"), "reject: valid write from #{rt} must survive")
        end
      end

      # 4. 32-bit signed integer boundary values (wasm32 INT32_MAX = 2_147_483_647).
      def scenario_int32_boundary_values
        boundary_title = "int32 [#{INT32_MIN}, #{INT32_MAX}, #{INT32_MAX + 1}, 9223372036854775807]"
        seeded = @server.seed_boundary_record(
          model_name: "Issue",
          id: "int32-bootstrap-row",
          title: boundary_title,
          server_version: INT32_MAX - 1,
          cursor_id: INT32_MAX - 1
        )
        assert_equal!(INT32_MAX - 1, seeded[:change].id, "int32: server seed cursor must equal INT32_MAX - 1")

        clients = spawn_clients("int32")
        clients.each do |rt, client|
          res = client.sync(ENDPOINT)
          assert_equal!(0, res[:exit], "int32 [#{rt}]: bootstrap sync exit must be 0")
          assert_equal!(INT32_MAX - 1, client.sync_state[:cursor], "int32 [#{rt}]: cursor must preserve INT32_MAX - 1")
        end
        assert_converged!(clients, label: "int32_after_bootstrap")

        # Now stream an SSE event right at INT32_MAX (2_147_483_647) for both id and version.
        updated_stamp = (Time.now.utc + 5).iso8601(InstantRecord::TIME_PRECISION)
        max_row = @server.seed_boundary_record(
          model_name: "Issue",
          id: "int32-max-stream-row",
          title: "max int32 cursor & version",
          server_version: INT32_MAX,
          cursor_id: INT32_MAX,
          updated_at: Time.parse(updated_stamp)
        )
        frame = sse_change_frame(INT32_MAX, change_event_payload(max_row[:record], version: INT32_MAX))

        clients.each do |rt, client|
          res = client.consume_stream(frame)
          assert_equal!(1, res[:applied], "int32 [#{rt}]: INT32_MAX SSE frame must apply")
          assert_equal!(INT32_MAX, res[:cursor], "int32 [#{rt}]: cursor must equal INT32_MAX without overflow")
          assert_equal!(INT32_MAX, client.sync_state[:cursor], "int32 [#{rt}]: persisted cursor must equal INT32_MAX")
        end

        snaps = assert_converged!(clients, label: "int32_after_max_stream")
        row = snaps.values.first[:tables]["Issue"].find { |r| r["id"] == "int32-max-stream-row" }
        assert_equal!(INT32_MAX, row["server_version"], "int32: server_version must round-trip INT32_MAX")
      end

      # 5. Identity scoping, switch (ada -> ben), event: reset, scoped purge vs unscoped survival.
      def scenario_identity_scoping_switch_and_reset
        IDENTITY_SEED_NOTES.each do |id, title, body, audience, owner_id|
          @server.server_write(
            model_name: "AuthNote",
            operation: "create",
            id: id,
            attributes: { title: title, body: body, audience: audience, owner_id: owner_id }
          )
        end
        @server.server_write(model_name: "Issue", operation: "create", id: "i-shared", attributes: { title: "Shared unscoped issue", state: "open" })

        clients = spawn_clients("ident", identity: "ada")
        converge_all!(clients, rounds: 1)
        snaps_ada = assert_converged!(clients, identity: "ada", label: "identity_as_ada")
        ada_note_ids = snaps_ada.values.first[:tables]["AuthNote"].map { |r| r["id"] }
        assert_equal!(%w[n-ada n-admins n-everyone n-members], ada_note_ids, "identity: ada must see public, members, admins, and own")

        # Queue one scoped AuthNote and one unscoped Issue while offline, then switch identity to ben.
        clients.each do |rt, client|
          @network.set_partition(client.id, :offline)
          client.local_write(model: "AuthNote", operation: "create", attributes: { title: "Ada queued #{rt}", body: "queued", audience: "owner", owner_id: "ada" })
          client.local_write(model: "Issue", operation: "create", attributes: { title: "Unscoped queued #{rt}" })
          assert_equal!(2, client.sync_state[:pending], "identity [#{rt}]: 2 writes must be queued")

          @network.set_identity(client.id, "ben")
          @network.set_partition(client.id, :online)
        end

        # First sync receives rejection for stale scoped write + reset event on /events;
        # follow-up sync re-bootstraps cleanly as ben while keeping unscoped Issue writes.
        converge_all!(clients, rounds: 3)
        snaps_ben = assert_converged!(clients, identity: "ben", label: "identity_after_switch_to_ben")

        ben_note_ids = snaps_ben.values.first[:tables]["AuthNote"].map { |r| r["id"] }
        assert_equal!(%w[n-ben n-everyone n-members], ben_note_ids, "identity: ben must not see admin or ada-private notes")

        issue_titles = snaps_ben.values.first[:tables]["Issue"].map { |r| r["title"] }
        clients.each_key do |rt|
          assert_true!(issue_titles.include?("Unscoped queued #{rt}"), "identity: unscoped Issue from #{rt} must survive reset")
        end
      end

      # 6. Mid-bootstrap abort (network_drop, server_503, truncated_body) + idempotent retry.
      def scenario_mid_bootstrap_abort_and_idempotent_retry
        @server.server_write(model_name: "Issue", operation: "create", id: "boot-1", attributes: { title: "Server row 1" })
        @server.server_write(model_name: "Issue", operation: "create", id: "boot-2", attributes: { title: "Server row 2" })

        Testing::BOOTSTRAP_ABORT_MODES.each do |abort_mode|
          clients = spawn_clients("abort_#{abort_mode}")
          clients.each do |rt, client|
            # Queue a local write before bootstrap has ever succeeded.
            client.local_write(model: "Issue", operation: "create", attributes: { title: "Pre-boot #{abort_mode} #{rt}" })
            @network.arm_bootstrap_abort(client.id, abort_mode)

            client.sync(ENDPOINT)
            state = client.sync_state
            assert_equal!(false, state[:bootstrapped], "abort(#{abort_mode}) [#{rt}]: must remain unbootstrapped after aborted bootstrap")
          end

          # Retry now that the one-shot abort cleared: must bootstrap idempotently & converge.
          converge_all!(clients, rounds: 2)
          assert_converged!(clients, label: "mid_bootstrap_abort_#{abort_mode}")
        end
      end

      # 7. Split SSE chunk framing (including multibyte UTF-8) & echo suppression.
      def scenario_split_sse_framing_and_echo_suppression
        clients = spawn_clients("sse")
        converge_all!(clients, rounds: 1)

        stamp = Time.now.utc.iso8601(InstantRecord::TIME_PRECISION)
        seeded = @server.server_write(
          model_name: "Issue",
          operation: "create",
          id: "sse-split-1",
          attributes: { title: "café — split frame", state: "open", created_at: Time.parse(stamp), updated_at: Time.parse(stamp) }
        )
        cursor = @server.current_cursor
        payload = change_event_payload(seeded)
        frame = sse_change_frame(cursor, payload)
        part1 = frame[0, 17]
        part2 = frame[17, 29]
        part3 = frame[46..]

        clients.each do |rt, client|
          r1 = client.consume_stream(part1)
          assert_equal!(0, r1[:applied], "sse [#{rt}]: partial chunk 1 must apply 0")
          r2 = client.consume_stream(part2)
          assert_equal!(0, r2[:applied], "sse [#{rt}]: partial chunk 2 must apply 0")
          r3 = client.consume_stream(part3)
          assert_equal!(1, r3[:applied], "sse [#{rt}]: final chunk must apply 1")
          assert_equal!(cursor, r3[:cursor], "sse [#{rt}]: cursor must advance to #{cursor}")
          assert_equal!(true, r3[:notified], "sse [#{rt}]: genuine remote change must notify")
          assert_equal!([{ type: "Issue", id: "sse-split-1" }], r3[:changes], "sse [#{rt}]: notice must list Issue:sse-split-1")

          # Echo suppression: re-applying the exact same row with equal updated_at changes nothing.
          echo_frame = sse_change_frame(cursor + 1, payload)
          echo = client.consume_stream(echo_frame)
          assert_equal!(0, echo[:applied], "sse [#{rt}]: identical echo must apply 0")
          assert_equal!(false, echo[:notified], "sse [#{rt}]: identical echo must stay quiet")
          assert_equal!(cursor + 1, echo[:cursor], "sse [#{rt}]: cursor still advances past echoed event")
        end

        assert_converged!(clients, label: "split_sse_framing_and_echo_suppression")
      end

      # 8. How a write stands, in every runtime: queued while offline, refused, read
      # again, amended and accepted.
      def scenario_write_status_from_waiting_to_settled
        clients = spawn_clients("standing")
        converge_all!(clients, rounds: 1)

        told = {}
        ids = {}
        clients.each do |rt, client|
          @network.set_partition(client.id, :offline)
          ids[rt] = client.local_write(model: "Issue", operation: "create", attributes: { "title" => "reject me" })
          client.request("POST", "/todo/issues/#{ids[rt]}", body: URI.encode_www_form("_method" => "patch", "done" => "1"))
          3.times { client.sync(ENDPOINT) }
          told[rt] = [write_status(client, ids[rt])]
        end
        assert_same_told!(told, "waiting")
        assert_equal!(["waiting", 2, ["amend"]], told.values.first.last.values_at("state", "queued", "actions"), "standing: offline")

        clients.each do |rt, client|
          @network.set_partition(client.id, :online)
          client.sync(ENDPOINT)
          told[rt] << write_status(client, ids[rt])
        end
        assert_same_told!(told, "returned")
        back = told.values.first.last
        assert_equal!(["returned", %w[amend retry let_go]], back.values_at("state", "actions"), "standing: refused")
        assert_true!(back["reason"].include?("not allowed by the server"), "standing: the reason is the server's, got #{back["reason"].inspect}")
        assert_equal!(["reject me", "done"], back["wrote"].values_at("title", "state"), "standing: what was written is kept")

        clients.each do |rt, client|
          refused = client.notices("action" => "write_amend", "type" => "Issue", "id" => ids[rt], "overrides" => { "title" => "" })
          assert_equal!(false, refused["ok"], "standing [#{rt}]: the model's own rules hold for an amend")
          assert_equal!("returned", write_status(client, ids[rt])["state"], "standing [#{rt}]: a failed amend changes nothing")
          done = client.notices("action" => "write_amend", "type" => "Issue", "id" => ids[rt], "overrides" => { "title" => "allowed" })
          assert_equal!(true, done["ok"], "standing [#{rt}]: amend")
          told[rt] << write_status(client, ids[rt])
          client.sync(ENDPOINT)
          told[rt] << write_status(client, ids[rt])
        end
        assert_same_told!(told, "settled")
        assert_equal!(%w[waiting settled], told.values.first.last(2).map { |one| one["state"] }, "standing: amended")

        converge_all!(clients, rounds: 2)
        snaps = assert_converged!(clients, label: "write_status_from_waiting_to_settled")
        assert_equal!(Array.new(clients.size, %w[allowed done]), snaps.values.first[:tables]["Issue"].map { |row| row.values_at("title", "state") }, "standing: one write carried both edits")
        assert_returned_edit_is_drawn!(clients, ids)
      end

      # A refused edit keeps its row, so the page has a place to draw it. The CRuby
      # client answers with a page of its own.
      def assert_returned_edit_is_drawn!(clients, ids)
        clients.each do |rt, client|
          client.request("POST", "/todo/issues/#{ids[rt]}", body: URI.encode_www_form("_method" => "patch", "done" => "0"))
          client.notices("action" => "write_amend", "type" => "Issue", "id" => ids[rt], "overrides" => { "title" => "reject me" })
          client.sync(ENDPOINT)
          assert_equal!("returned", write_status(client, ids[rt])["state"], "standing [#{rt}]: refused edit")
          unless rt == :cruby
            page = client.request("GET", "/todo")[:body]
            ['data-write-state="returned"', "not allowed by the server", "reject me</textarea>", "writes/amend", "writes/retry", "writes/let_go"].each do |part|
              assert_true!(page.include?(part), "standing [#{rt}]: the page must draw #{part}")
            end
          end
          done = client.notices("action" => "write_let_go", "type" => "Issue", "id" => ids[rt])["statuses"].first
          assert_equal!("settled", done["state"], "standing [#{rt}]: let go")
          assert_true!(!client.request("GET", "/todo")[:body].include?("data-write-state"), "standing [#{rt}]: nothing left to draw")
        end
      end

      def write_status(client, id)
        client.notices("action" => "write_statuses", "type" => "Issue", "ids" => [id])["statuses"].first
      end

      # The same in each runtime, but for ids and times.
      def assert_same_told!(told, label)
        plain = told.transform_values do |list|
          list.map { |one| one.except("record_id", "mutation_id", "at", "release_at").merge("wrote" => one["wrote"].except("id")) }
        end
        first = plain.values.first
        plain.each { |rt, list| assert_equal!(first, list, "standing #{label}: #{rt} differs from #{plain.keys.first}") }
      end

      # 9. Exercise frontend/http.js (`write` and `localHttpClient.request`) directly
      # against live AppHost#request in Node.
      def scenario_frontend_http_compiled_fetch_path
        wasm_driver = @drivers[:wasm]
        @network.register_client("frontend_http_wasm")
        client = wasm_driver.create_client("frontend_http_wasm")
        client.sync(ENDPOINT)

        res = client.verify_frontend_http
        assert_equal!(true, res["ok"], "frontend/http.js: verify_frontend_http must succeed")
        assert_equal!(true, res["containsWrittenTitle"], "frontend/http.js: write() POST must persist to AppHost SQLite")

        # What the frontend sends: these two requests, with these headers and nothing added to the address.
        sent = res["calls"].map { |call| call.slice("method", "path", "headers") }
        expected = [
          {
            "method" => "POST", "path" => "/todo/issues",
            "headers" => { "x-requested-with" => "XMLHttpRequest", "x-xsrf-token" => "test-csrf-token" }
          },
          {
            "method" => "GET", "path" => "/email?member=maya&inbox=support",
            "headers" => {
              "accept" => "text/html, application/xhtml+xml",
              "x-inertia" => "true",
              "x-inertia-partial-component" => "Email/Inbox",
              "x-inertia-partial-data" => "mail",
              "x-requested-with" => "XMLHttpRequest"
            }
          }
        ]
        assert_equal!(expected, sent, "frontend/http.js: write() and localHttpClient must send their headers")

        # What the compiled app answers: the page object, with the one prop the headers asked for.
        page = res["page"]
        assert_equal!(200, page["status"], "frontend/http.js: localHttpClient GET must return 200")
        assert_equal!("true", page["headers"]["x-inertia"], "frontend/http.js: the compiled app must answer X-Inertia with a page object")
        assert_true!(page["headers"]["content-type"].to_s.start_with?("application/json"), "frontend/http.js: the page object must be JSON")
        object = JSON.parse(page["data"])
        assert_equal!("Email/Inbox", object["component"], "frontend/http.js: page object component")
        assert_equal!(%w[errors mail], object["props"].keys.sort, "frontend/http.js: a partial reload must carry only the props it names")

        client.sync(ENDPOINT)
        assert_converged!({ wasm: client }, label: "frontend_http_compiled_fetch_path")
      end
    end
  end
end
