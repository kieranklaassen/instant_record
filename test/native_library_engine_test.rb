require "test_helper"
require "open3"
require "pathname"
require "tmpdir"

class NativeLibraryEngineTest < ActiveSupport::TestCase
  ROOT = Pathname(__dir__).join("..")

  test "LibraryEngine.swift compiles against instant_record_native.h and passes lifecycle and bounds checks" do
    skip "requires macOS with swiftc and cc" unless darwin_toolchain?

    header = ROOT.join("compiled/pipeline/native/instant_record_native.h")
    template = ROOT.join("lib/generators/instant_record/ios/templates/LibraryEngine.swift")
    engine_proto = ROOT.join("native/ios/InstantRecordNative/Sources/InstantRecordNative/Engine.swift")
    lender_src = ROOT.join("native/ios/InstantRecordNative/Sources/InstantRecordNative/DatabaseLender.swift")

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      stub_h = dir.join("bridge.h")
      stub_h.write(<<~H)
        #include "#{header}"
        void stub_reset(void);
        void stub_set_null_strings(int on);
        void stub_set_begin_result(int rc, unsigned size, unsigned count, unsigned version);
        int stub_set_exchange_calls(void);
        int stub_rollback_calls(void);
        int stub_close_calls(void);
        int stub_read_calls(void);
        int stub_commit_calls(void);
        int stub_null_pages_calls(void);
        const char *stub_invoke_exchange(const char *req);
      H

      stub_c = dir.join("stub.c")
      stub_c.write(<<~C)
        #include "bridge.h"
        #include <stdlib.h>
        #include <string.h>

        struct ir_pages { int dummy; };
        static struct ir_pages g_pages;
        static ir_exchange_fn g_exchange = NULL;
        static void *g_context = NULL;
        static int g_set_exchange_calls = 0;
        static int g_null_strings = 0;
        static int g_begin_rc = 0;
        static unsigned g_begin_size = 4096;
        static unsigned g_begin_count = 4;
        static unsigned g_begin_version = 1;
        static int g_rollback_calls = 0;
        static int g_close_calls = 0;
        static int g_read_calls = 0;
        static int g_commit_calls = 0;
        static int g_null_pages_calls = 0;

        void stub_reset(void) {
          g_null_strings = 0;
          g_begin_rc = 0;
          g_begin_size = 4096;
          g_begin_count = 4;
          g_begin_version = 1;
          g_rollback_calls = 0;
          g_close_calls = 0;
          g_read_calls = 0;
          g_commit_calls = 0;
          g_null_pages_calls = 0;
        }
        void stub_set_null_strings(int on) { g_null_strings = on; }
        void stub_set_begin_result(int rc, unsigned size, unsigned count, unsigned version) {
          g_begin_rc = rc; g_begin_size = size; g_begin_count = count; g_begin_version = version;
        }
        int stub_set_exchange_calls(void) { return g_set_exchange_calls; }
        int stub_rollback_calls(void) { return g_rollback_calls; }
        int stub_close_calls(void) { return g_close_calls; }
        int stub_read_calls(void) { return g_read_calls; }
        int stub_commit_calls(void) { return g_commit_calls; }
        int stub_null_pages_calls(void) { return g_null_pages_calls; }
        const char *stub_invoke_exchange(const char *req) {
          if (!g_exchange) return NULL;
          return g_exchange(req, g_context);
        }

        void ir_set_exchange(ir_exchange_fn exchange, void *context) {
          g_exchange = exchange; g_context = context; g_set_exchange_calls++;
        }
        int ir_boot(const char *database_path) { return database_path ? 0 : 1; }
        int ir_open(const char *database_path) { return database_path ? 0 : 1; }
        const char *ir_call(const char *entry, const char *input) {
          (void)entry; (void)input;
          return g_null_strings ? NULL : "ok";
        }
        const char *ir_notice(void) { return g_null_strings ? NULL : "records_changed"; }
        const char *ir_reads(void) { return g_null_strings ? NULL : "{}"; }
        const char *ir_error(void) { return g_null_strings ? NULL : "boom"; }

        ir_pages *ir_pages_open(const char *database_path) {
          return (database_path && database_path[0] != '\\0') ? &g_pages : NULL;
        }
        int ir_pages_begin(ir_pages *pages, unsigned *page_size, unsigned *page_count, unsigned *version) {
          if (!pages) { g_null_pages_calls++; return 1; }
          if (g_begin_rc != 0) return g_begin_rc;
          *page_size = g_begin_size; *page_count = g_begin_count; *version = g_begin_version;
          return 0;
        }
        int ir_pages_read(ir_pages *pages, unsigned first, unsigned count, void *into) {
          if (!pages) { g_null_pages_calls++; return 1; }
          if (!into || first == 0 || count == 0) return 1;
          g_read_calls++;
          memset(into, 0x2A, (size_t)count * g_begin_size);
          return 0;
        }
        int ir_pages_commit(ir_pages *pages, unsigned count, const unsigned *numbers, const void *data, unsigned page_count) {
          if (!pages) { g_null_pages_calls++; return 1; }
          if (!numbers || !data || count == 0 || page_count == 0) return 1;
          g_commit_calls++;
          return 0;
        }
        void ir_pages_rollback(ir_pages *pages) {
          if (!pages) { g_null_pages_calls++; return; }
          g_rollback_calls++;
        }
        int ir_pages_copy(ir_pages *pages, const char *path) {
          if (!pages) { g_null_pages_calls++; return 1; }
          return path ? 0 : 1;
        }
        void ir_pages_close(ir_pages *pages) {
          if (!pages) { g_null_pages_calls++; return; }
          g_close_calls++;
        }
      C

      main_swift = dir.join("main.swift")
      main_swift.write(<<~SWIFT)
        import Foundation
        import InstantRecordNative

        var failures: [String] = []
        @MainActor func check(_ cond: Bool, _ msg: String) {
            if !cond { failures.append(msg) }
        }

        // 1. Exchange installed once, owner deinit does not clobber newer instance or race C buffer.
        do {
            var first: LibraryEngine? = LibraryEngine()
            first!.onExchange { req in
                first = nil // drop sole external ref mid-callback
                return "200\\n\\(req)"
            }
            let ptr = stub_invoke_exchange("GET /x")
            check(ptr != nil && String(cString: ptr!) == "200\\nGET /x", "reply buffer valid after deinit inside callback")
            check(stub_invoke_exchange("GET /y") == nil, "cleared after owner deinit")
            check(stub_set_exchange_calls() == 1, "C trampoline installed once")
        }

        // 2. Replacing a handler that holds the sole strong reference to an older engine
        //    deallocates that engine outside OSAllocatedUnfairLock without deadlocking.
        do {
            weak var weakOlder: LibraryEngine?
            let newer = LibraryEngine()
            do {
                let older = LibraryEngine()
                weakOlder = older
                older.onExchange { _ in _ = older; return "old" }
            }
            check(weakOlder != nil, "older kept alive solely by active exchange closure")
            newer.onExchange { req in "new:\\(req)" }
            check(weakOlder == nil, "older deallocated during handler swap without deadlock")
            let ptr = stub_invoke_exchange("ping")
            check(ptr != nil && String(cString: ptr!) == "new:ping", "newer handler active after swap")
            check(stub_set_exchange_calls() == 1, "C trampoline still installed once")
        }

        // 3. Dropping an owner whose exchange closure holds another LibraryEngine
        //    deallocates that retained engine outside OSAllocatedUnfairLock without deadlocking.
        do {
            weak var weakHeld: LibraryEngine?
            do {
                let owner = LibraryEngine()
                do {
                    let held = LibraryEngine()
                    weakHeld = held
                    owner.onExchange { _ in _ = held; return "held" }
                }
                check(weakHeld != nil, "held engine retained solely by owner's exchange closure")
            }
            check(weakHeld == nil, "held engine deallocated during owner deinit without deadlock")
            check(stub_invoke_exchange("after") == nil, "exchange cleared after owner deinit")
        }

        // 4. Stale engine deinit does not clear a newer owner's handler.
        do {
            var e1: LibraryEngine? = LibraryEngine()
            let e2 = LibraryEngine()
            e1!.onExchange { _ in "one" }
            e2.onExchange { _ in "two" }
            e1 = nil
            let ptr = stub_invoke_exchange("req")
            check(ptr != nil && String(cString: ptr!) == "two", "older deinit did not clobber newer owner")
        }

        // 5. NULL C strings handled safely.
        do {
            let engine = LibraryEngine()
            stub_set_null_strings(1)
            check(engine.call("render", "{}") == nil, "nil ir_call")
            check(engine.notice() == "", "nil ir_notice")
            check(engine.reads() == "", "nil ir_reads")
            check(engine.error() == "", "nil ir_error")
            stub_set_null_strings(0)
        }

        // 6. LibraryPages lifecycle, begin zero-size rollback, read bounds/overflow, commit rollback, idempotent close.
        do {
            stub_reset()
            stub_set_begin_result(0, 0, 4, 1)
            let pZero = LibraryPages("db.sqlite")!
            check(pZero.begin() == nil, "size==0 rejected")
            check(stub_rollback_calls() == 1, "size==0 rolled back")
            pZero.close()
            pZero.close()
            check(stub_close_calls() == 1, "close is idempotent")
            check(pZero.begin() == nil && pZero.read(first: 1, count: 1) == nil && !pZero.commit([1], Data(count: 4), count: 1) && !pZero.copy(to: "/tmp/x"), "post-close operations refused")
            pZero.rollback()
            check(stub_rollback_calls() == 1, "post-close rollback is a no-op")
            check(stub_null_pages_calls() == 0, "post-close methods never pass NULL handle to C")

            stub_reset()
            do {
                let pAuto = LibraryPages("db.sqlite")!
                _ = pAuto
            }
            check(stub_close_calls() == 1, "deinit closes unclosed handle")

            stub_reset()
            stub_set_begin_result(0, 16, 3, 2)
            let p = LibraryPages("db.sqlite")!
            check(p.read(first: 1, count: 1) == nil, "pre-begin read refused")
            let started = p.begin()
            check(started?.size == 16 && started?.count == 3 && started?.version == 2, "begin succeeds")
            check(p.read(first: 0, count: 1) == nil, "first==0 refused")
            check(p.read(first: 1, count: 0) == nil, "count==0 refused")
            check(p.read(first: 4, count: 1) == nil, "first > leasedCount refused without UInt32 underflow")
            check(p.read(first: 2, count: 3) == nil, "read past leasedCount refused")
            check(p.read(first: 1, count: Int.max) == nil, "Int.max count refused")
            let okData = p.read(first: 1, count: 2)
            check(okData?.count == 32 && stub_read_calls() == 1, "valid read succeeds")

            // Invalid commits roll back lease cleanly.
            check(!p.commit([], Data(), count: 3) && stub_rollback_calls() == 1, "empty numbers rolls back")
            check(p.begin() != nil, "re-begin after rollback")
            check(!p.commit([1], Data(count: 8), count: 3) && stub_rollback_calls() == 2, "mismatched data size rolls back")
            check(p.begin() != nil, "re-begin after second rollback")
            check(!p.commit([1], Data(count: 16), count: 0) && stub_rollback_calls() == 3, "count==0 rolls back")
            check(p.begin() != nil, "re-begin for valid commit")
            check(p.commit([1], Data(count: 16), count: 3) && stub_commit_calls() == 1, "valid commit succeeds")
            check(p.read(first: 1, count: 1) == nil, "post-commit read refused until next begin")
            p.close()

            // Post-close checks on a handle closed while a lease is active (non-zero size and leasedCount).
            stub_reset()
            stub_set_begin_result(0, 16, 3, 2)
            let pActive = LibraryPages("db.sqlite")!
            check(pActive.begin() != nil, "active lease begins")
            pActive.close()
            check(pActive.read(first: 1, count: 1) == nil, "post-close read refused on previously begun handle")
            check(!pActive.commit([1], Data(count: 16), count: 3), "post-close commit refused on previously begun handle")
            check(pActive.begin() == nil, "post-close begin refused on previously begun handle")
            check(!pActive.copy(to: "/tmp/x"), "post-close copy refused on previously begun handle")
            pActive.rollback()
            check(stub_rollback_calls() == 0, "post-close rollback is a no-op on previously begun handle")
            check(stub_null_pages_calls() == 0, "post-close methods on previously begun handle never pass NULL to C")

            // Exercise count.multipliedReportingOverflow(by: size) when both fit in UInt32.
            stub_reset()
            stub_set_begin_result(0, UInt32.max, UInt32.max, 1)
            let pOverflow = LibraryPages("db.sqlite")!
            check(pOverflow.begin() != nil, "large lease begins")
            check(pOverflow.read(first: 1, count: Int(UInt32.max)) == nil && stub_read_calls() == 0, "UInt32.max * UInt32.max overflow rejected")
            pOverflow.close()
        }

        if !failures.isEmpty {
            fputs("FAIL:\\n" + failures.joined(separator: "\\n") + "\\n", stderr)
            exit(1)
        }
      SWIFT

      stub_o = dir.join("stub.o")
      _, err, status = Open3.capture3("cc", "-c", stub_c.to_s, "-I#{header.dirname}", "-o", stub_o.to_s)
      assert status.success?, "C stub compile failed: #{err}"

      mod_o = dir.join("InstantRecordNative.o")
      _, err, status = Open3.capture3(
        "swiftc", "-whole-module-optimization", "-emit-module", "-emit-object", "-module-name", "InstantRecordNative",
        "-emit-module-path", dir.join("InstantRecordNative.swiftmodule").to_s,
        "-o", mod_o.to_s,
        engine_proto.to_s, lender_src.to_s
      )
      assert status.success?, "InstantRecordNative module compile failed: #{err}"

      bin = dir.join("library_engine_test")
      _, err, status = Open3.capture3(
        "swiftc", "-strict-concurrency=complete",
        "-I", dir.to_s,
        "-import-objc-header", stub_h.to_s,
        template.to_s, main_swift.to_s, mod_o.to_s, stub_o.to_s,
        "-o", bin.to_s
      )
      assert status.success?, "LibraryEngine compile failed: #{err}"

      out, err, status = Open3.capture3(bin.to_s)
      assert status.success?, "LibraryEngine runtime checks failed: #{out}#{err}"
    end
  end

  test "InboxStoreFilename sanitizes member and inbox segments safely across boundaries" do
    skip "requires macOS with swiftc and cc" unless darwin_toolchain?

    filename_src = ROOT.join("native/ios/Inbox/Inbox/InboxStoreFilename.swift")

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      main_swift = dir.join("main.swift")
      main_swift.write(<<~SWIFT)
        import Foundation

        var failures: [String] = []
        @MainActor func check(_ cond: Bool, _ msg: String) {
            if !cond { failures.append(msg) }
        }

        check(InboxStoreFilename.filename(member: "maya", inbox: "support") == "maya-support.sqlite3", "plain lowercase ASCII preserved")
        check(InboxStoreFilename.filename(member: "", inbox: "") == "_-_.sqlite3", "empty segments map to underscore")

        let upper = InboxStoreFilename.filename(member: "Maya", inbox: "support")
        let lower = InboxStoreFilename.filename(member: "maya", inbox: "support")
        check(upper != lower && upper.lowercased() != lower.lowercased(), "APFS case-insensitive collision prevented")

        let traversal = InboxStoreFilename.filename(member: "../etc/passwd", inbox: "a\\\\b\\0c")
        check(!traversal.contains("/") && !traversal.contains("\\\\") && !traversal.contains("..") && !traversal.contains("\\0"), "traversal and NUL escaped")

        check(InboxStoreFilename.filename(member: "a-b", inbox: "c") != InboxStoreFilename.filename(member: "a", inbox: "b-c"), "hyphen boundary collision prevented")
        check(InboxStoreFilename.filename(member: "a_2D", inbox: "b") != InboxStoreFilename.filename(member: "a-", inbox: "b"), "underscore escape collision prevented")

        let unicode = InboxStoreFilename.filename(member: "m\\u{00E9}l", inbox: "inbox")
        check(unicode.allSatisfy { $0.isASCII }, "non-ASCII encoded to ASCII")

        let exact64 = String(repeating: "a", count: 64)
        let over64 = String(repeating: "a", count: 65)
        let exactOut = InboxStoreFilename.safeSegment(exact64)
        let overOut = InboxStoreFilename.safeSegment(over64)
        check(exactOut == exact64, "exact 64-byte segment stays unhashed")
        check(overOut.hasPrefix("_h") && overOut.utf8.count == 66, "65-byte segment switches to SHA-256")

        let shortEscapedOver64 = String(repeating: "A", count: 22) // 22 * 3 = 66 bytes > 64
        let shortEscapedOut = InboxStoreFilename.safeSegment(shortEscapedOver64)
        check(shortEscapedOut.hasPrefix("_h") && shortEscapedOut.utf8.count == 66, "short input whose _XX escaping crosses 64 bytes hashes cleanly")

        let longA = String(repeating: "a", count: 80)
        let longB = String(repeating: "a", count: 79) + "b"
        let hashedA = InboxStoreFilename.filename(member: longA, inbox: longA)
        let hashedB = InboxStoreFilename.filename(member: longB, inbox: longA)
        check(hashedA.hasPrefix("_h") && hashedA.utf8.count <= 141, "long segment uses bounded SHA-256 fallback")
        check(hashedA != hashedB, "distinct long segments hash distinctly")

        if !failures.isEmpty {
            fputs("FAIL:\\n" + failures.joined(separator: "\\n") + "\\n", stderr)
            exit(1)
        }
      SWIFT

      bin = dir.join("inbox_store_filename_test")
      _, err, status = Open3.capture3(
        "swiftc", "-strict-concurrency=complete",
        filename_src.to_s, main_swift.to_s,
        "-o", bin.to_s
      )
      assert status.success?, "InboxStoreFilename compile failed: #{err}"

      out, err, status = Open3.capture3(bin.to_s)
      assert status.success?, "InboxStoreFilename runtime checks failed: #{out}#{err}"
    end
  end

  test "InboxLaunchConfiguration validates server arguments, heals bad stored servers, and guards token switching" do
    skip "requires macOS with swift, swiftc, and cc" unless darwin_toolchain? && system("command -v swift >/dev/null 2>&1")

    config_src = ROOT.join("native/ios/Inbox/Inbox/InboxLaunchConfiguration.swift")
    native = built_instant_record_native

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      main_swift = dir.join("main.swift")
      main_swift.write(<<~SWIFT)
        import Foundation
        import InstantRecordNative

        var failures: [String] = []
        @MainActor func check(_ cond: Bool, _ msg: String) {
            if !cond { failures.append(msg) }
        }

        func withSuite(_ body: (UserDefaults, String) -> Void) {
            let suite = "InboxLaunchConfigurationTests.\\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            body(defaults, suite)
        }

        func withArgumentDomain(_ args: [String: Any], on defaults: UserDefaults, body: () -> Void) {
            let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
            defer {
                defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
                defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain)
            }
            body()
        }

        // 1. Valid -server normalizes and persists server and credentials.
        withSuite { defaults, suite in
            withArgumentDomain(
                [
                    "server": "  https://example.com/app///  ",
                    "member": "alice",
                    "inbox": "billing",
                    "token": "tok-123",
                ],
                on: defaults
            ) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(
                    config == InboxLaunchConfiguration(
                        server: "https://example.com/app",
                        member: "alice",
                        inbox: "billing",
                        token: "tok-123"
                    ),
                    "valid -server normalizes and returns all credentials"
                )
            }
            let persisted = defaults.persistentDomain(forName: suite)
            check(persisted?["server"] as? String == "https://example.com/app", "valid -server persisted normalized")
            check(persisted?["member"] as? String == "alice", "member persisted")
            check(persisted?["inbox"] as? String == "billing", "inbox persisted")
            check(persisted?["token"] as? String == "tok-123", "token persisted")
        }

        // 2. Invalid or non-String -server does not mutate stored defaults and returns fallback + empty token.
        let invalidServers: [Any] = [
            "javascript:alert(1)",
            "",
            "http://localhost:",
            "http://localhost:3000 / ",
            "http://localhost:3000/ /",
            123,
            true,
            ["http://localhost:3000"],
        ]
        for badServer in invalidServers {
            withSuite { defaults, suite in
                defaults.set("https://saved.example.com", forKey: "server")
                defaults.set("alice", forKey: "member")
                defaults.set("billing", forKey: "inbox")
                defaults.set("saved-token", forKey: "token")

                withArgumentDomain(
                    [
                        "server": badServer,
                        "member": "mallory",
                        "inbox": "ops",
                        "token": "leaked-token",
                    ],
                    on: defaults
                ) {
                    let config = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: suite,
                        normalize: ServerAddress.normalized
                    )
                    check(
                        config == InboxLaunchConfiguration(
                            server: "http://localhost:3000",
                            member: "alice",
                            inbox: "billing",
                            token: ""
                        ),
                        "invalid -server \\(badServer) falls back with empty token and preserves stored member/inbox"
                    )
                }
                let persisted = defaults.persistentDomain(forName: suite)
                check(persisted?["server"] as? String == "https://saved.example.com", "invalid -server leaves stored server untouched")
                check(persisted?["member"] as? String == "alice", "invalid -server leaves stored member untouched")
                check(persisted?["inbox"] as? String == "billing", "invalid -server leaves stored inbox untouched")
                check(persisted?["token"] as? String == "saved-token", "invalid -server leaves stored token untouched")
            }
        }

        // Fresh defaults with invalid -server use default member/inbox and remain empty.
        withSuite { defaults, suite in
            withArgumentDomain(
                ["server": "ftp://example.com", "member": "mallory", "inbox": "ops", "token": "secret"],
                on: defaults
            ) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(
                    config == InboxLaunchConfiguration(
                        server: "http://localhost:3000",
                        member: "maya",
                        inbox: "support",
                        token: ""
                    ),
                    "fresh invalid -server returns defaults and empty token"
                )
            }
            let persisted = defaults.persistentDomain(forName: suite) ?? [:]
            check(persisted["server"] == nil && persisted["member"] == nil && persisted["inbox"] == nil && persisted["token"] == nil, "fresh invalid -server writes nothing")
        }

        // 3. Invalid or non-String stored server heals to fallback, clears orphaned token, and skips credential persistence.
        let invalidStoredServers: [Any] = ["ftp://bad.example.com", "", 42, ["https://example.com"]]
        for badStored in invalidStoredServers {
            withSuite { defaults, suite in
                defaults.set(badStored, forKey: "server")
                defaults.set("alice", forKey: "member")
                defaults.set("billing", forKey: "inbox")
                defaults.set("orphan-token", forKey: "token")

                withArgumentDomain(
                    ["member": "mallory", "inbox": "ops", "token": "new-token"],
                    on: defaults
                ) {
                    let config = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: suite,
                        normalize: ServerAddress.normalized
                    )
                    check(
                        config == InboxLaunchConfiguration(
                            server: "http://localhost:3000",
                            member: "alice",
                            inbox: "billing",
                            token: ""
                        ),
                        "corrupt stored server \\(badStored) heals to fallback with empty token"
                    )
                }
                let persisted = defaults.persistentDomain(forName: suite)
                check(persisted?["server"] as? String == "http://localhost:3000", "corrupt stored server healed to fallback")
                check(persisted?["member"] as? String == "alice", "healing skips persisting member launch arg")
                check(persisted?["inbox"] as? String == "billing", "healing skips persisting inbox launch arg")
                check(persisted?["token"] == nil, "healing removes orphaned stored token")
            }
        }

        // Valid unnormalized stored server is normalized in place while keeping stored token; already-canonical stays intact.
        for (rawStored, canonicalStored) in [
            ("  https://saved.example.com///  ", "https://saved.example.com"),
            ("HTTP://LOCALHOST:3000", "http://localhost:3000"),
            ("HTTPS://Saved.Example.COM/App/", "https://saved.example.com/App"),
        ] {
            withSuite { defaults, suite in
                defaults.set(rawStored, forKey: "server")
                defaults.set("saved-token", forKey: "token")

                withArgumentDomain([:], on: defaults) {
                    let first = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: suite,
                        normalize: ServerAddress.normalized
                    )
                    check(first.server == canonicalStored && first.token == "saved-token", "unnormalized stored server \\(rawStored) normalized to \\(canonicalStored) and token preserved")
                    let second = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: suite,
                        normalize: ServerAddress.normalized
                    )
                    check(second == first, "already-canonical stored server relaunch keeps server and token for \\(canonicalStored)")
                }
                check(defaults.persistentDomain(forName: suite)?["server"] as? String == canonicalStored, "normalized server \\(canonicalStored) rewritten in defaults")
                check(defaults.persistentDomain(forName: suite)?["token"] as? String == "saved-token", "stored token preserved when healing \\(rawStored)")
            }
        }

        // Fresh launch without -server returns defaults without writing server, and persists supplied member/inbox/token.
        withSuite { defaults, suite in
            withArgumentDomain([:], on: defaults) {
                let emptyConfig = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(
                    emptyConfig == InboxLaunchConfiguration(
                        server: "http://localhost:3000",
                        member: "maya",
                        inbox: "support",
                        token: ""
                    ),
                    "fresh empty launch returns defaults and empty token"
                )
            }
            check((defaults.persistentDomain(forName: suite) ?? [:]).isEmpty, "fresh empty launch writes no defaults")

            withArgumentDomain(["member": "alice", "inbox": "billing", "token": "local-token"], on: defaults) {
                let seeded = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(
                    seeded == InboxLaunchConfiguration(
                        server: "http://localhost:3000",
                        member: "alice",
                        inbox: "billing",
                        token: "local-token"
                    ),
                    "fresh launch with credentials persists them against defaultServer"
                )
            }
            check(defaults.persistentDomain(forName: suite)?["server"] == nil, "fresh launch without -server does not write server")

            // Passing -server matching the implicit fallback preserves the stored token.
            withArgumentDomain(["server": "http://localhost:3000/"], on: defaults) {
                let sameAsFallback = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(sameAsFallback.server == "http://localhost:3000" && sameAsFallback.token == "local-token", "explicit fallback -server over implicit default preserves token")
            }
        }

        // Switching away from implicit default server (no stored server, stored token) clears stored token.
        withSuite { defaults, suite in
            defaults.set("local-token", forKey: "token")

            withArgumentDomain(["server": "https://other.example.com/"], on: defaults) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(config.server == "https://other.example.com" && config.token == "", "switching away from implicit default clears stored token")
            }
            check(defaults.persistentDomain(forName: suite)?["token"] == nil, "implicit default token removed after switch")
        }

        // Replacing a corrupt stored server with a valid -server (including http://localhost:3000) clears orphaned token.
        for (badStored, newServer, expectedServer): (Any, String, String) in [
            ("ftp://bad.example.com", "https://good.example.com/", "https://good.example.com"),
            (42, "http://localhost:3000/", "http://localhost:3000"),
        ] {
            withSuite { defaults, suite in
                defaults.set(badStored, forKey: "server")
                defaults.set("orphan-token", forKey: "token")

                withArgumentDomain(["server": newServer], on: defaults) {
                    let config = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: suite,
                        normalize: ServerAddress.normalized
                    )
                    check(config.server == expectedServer && config.token == "", "valid -server \\(newServer) over corrupt stored server \\(badStored) clears orphaned token")
                }
                let persisted = defaults.persistentDomain(forName: suite)
                check(persisted?["server"] as? String == expectedServer, "valid -server replaces corrupt stored server")
                check(persisted?["token"] == nil, "orphaned token removed when replacing corrupt stored server")
            }
        }

        // 4. Same-server -server relaunch preserves saved token when persistentDomainName is known (even with argumentDomain shadowing),
        // including when either the stored server or -server argument differs in outer whitespace, trailing slashes, or scheme/host case.
        for (storedServer, launchServer, expectedServer) in [
            ("https://same.example.com", "  https://same.example.com///  ", "https://same.example.com"),
            ("  https://same.example.com///  ", "https://same.example.com", "https://same.example.com"),
            ("http://localhost:3000", "HTTP://LOCALHOST:3000", "http://localhost:3000"),
            ("https://example.com/App", "  HTTPS://Example.COM/App///  ", "https://example.com/App"),
            ("https://[2001:db8::1]:8443/App", "HTTPS://[2001:DB8::1]:8443/App/", "https://[2001:db8::1]:8443/App"),
        ] {
            withSuite { defaults, suite in
                defaults.set(storedServer, forKey: "server")
                defaults.set("alice", forKey: "member")
                defaults.set("billing", forKey: "inbox")
                defaults.set("same-token", forKey: "token")

                withArgumentDomain(["server": launchServer], on: defaults) {
                    let config = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: suite,
                        normalize: ServerAddress.normalized
                    )
                    check(
                        config == InboxLaunchConfiguration(
                            server: expectedServer,
                            member: "alice",
                            inbox: "billing",
                            token: "same-token"
                        ),
                        "same-server -server relaunch (stored: \\(storedServer), arg: \\(launchServer)) via argumentDomain preserves token when persistent domain is known"
                    )
                }
                let persisted = defaults.persistentDomain(forName: suite)
                check(persisted?["server"] as? String == expectedServer, "same-server persists normalized server \\(expectedServer) for stored \\(storedServer) and arg \\(launchServer)")
                check(persisted?["token"] as? String == "same-token", "same-server keeps stored token for stored \\(storedServer) and arg \\(launchServer)")
            }
        }

        // 5. Switching to a different -server clears old token (including via argumentDomain).
        withSuite { defaults, suite in
            defaults.set("https://old.example.com", forKey: "server")
            defaults.set("alice", forKey: "member")
            defaults.set("billing", forKey: "inbox")
            defaults.set("old-token", forKey: "token")

            withArgumentDomain(["server": "https://new.example.com/"], on: defaults) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(
                    config == InboxLaunchConfiguration(
                        server: "https://new.example.com",
                        member: "alice",
                        inbox: "billing",
                        token: ""
                    ),
                    "switching to different -server clears old token"
                )
            }
            let persisted = defaults.persistentDomain(forName: suite)
            check(persisted?["server"] as? String == "https://new.example.com", "new server stored")
            check(persisted?["token"] == nil, "old token removed on server switch")
        }

        // 6. Switching to a different -server with a new -token stores and returns the new token.
        withSuite { defaults, suite in
            defaults.set("https://old.example.com", forKey: "server")
            defaults.set("old-token", forKey: "token")

            withArgumentDomain(["server": "https://new.example.com/", "token": "new-token"], on: defaults) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(config.server == "https://new.example.com" && config.token == "new-token", "server switch with new -token stores new token")
            }
            let persisted = defaults.persistentDomain(forName: suite)
            check(persisted?["server"] as? String == "https://new.example.com", "switched server stored")
            check(persisted?["token"] as? String == "new-token", "new token stored")
        }

        // 7. Shadowed argumentDomain without a persistent domain fails closed and clears stored token,
        // including when -server matches the fallback URL (isolating the serverShadowed guard).
        for (domainArg, givenServer, expectedServer): (String?, String, String) in [
            (nil, "http://localhost:3000/", "http://localhost:3000"),
            ("", "http://localhost:3000/", "http://localhost:3000"),
            (nil, "https://same.example.com/", "https://same.example.com"),
        ] {
            withSuite { defaults, suite in
                defaults.set("https://saved.example.com", forKey: "server")
                defaults.set("alice", forKey: "member")
                defaults.set("billing", forKey: "inbox")
                defaults.set("saved-token", forKey: "token")

                withArgumentDomain(["server": givenServer], on: defaults) {
                    let config = InboxLaunchConfiguration.resolve(
                        defaults: defaults,
                        persistentDomainName: domainArg,
                        normalize: ServerAddress.normalized
                    )
                    check(
                        config == InboxLaunchConfiguration(
                            server: expectedServer,
                            member: "alice",
                            inbox: "billing",
                            token: ""
                        ),
                        "shadowed argumentDomain with domain \\(String(describing: domainArg)) and -server \\(givenServer) fails closed and clears token"
                    )
                }
                let persisted = defaults.persistentDomain(forName: suite)
                check(persisted?["server"] as? String == expectedServer, "shadowed switch stores normalized server \\(expectedServer)")
                check(persisted?["token"] == nil, "shadowed switch without persistent domain removes stored token")
            }
        }

        // Shadowed argumentDomain with invalid -server and no persistent domain ignores shadowed member/inbox args.
        withSuite { defaults, suite in
            defaults.set("https://saved.example.com", forKey: "server")
            defaults.set("alice", forKey: "member")
            defaults.set("billing", forKey: "inbox")
            defaults.set("saved-token", forKey: "token")

            withArgumentDomain(["server": "javascript:alert(1)", "member": "mallory", "inbox": "ops", "token": "bad"], on: defaults) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: nil,
                    normalize: ServerAddress.normalized
                )
                check(
                    config == InboxLaunchConfiguration(
                        server: "http://localhost:3000",
                        member: "maya",
                        inbox: "support",
                        token: ""
                    ),
                    "shadowed invalid -server without persistentDomainName does not leak volatile member/inbox/token"
                )
            }
            let persisted = defaults.persistentDomain(forName: suite)
            check(persisted?["server"] as? String == "https://saved.example.com", "stored server preserved")
            check(persisted?["member"] as? String == "alice", "stored member preserved")
            check(persisted?["inbox"] as? String == "billing", "stored inbox preserved")
            check(persisted?["token"] as? String == "saved-token", "stored token preserved")
        }

        // Non-String member/inbox/token launch arguments are ignored while stored strings remain intact.
        withSuite { defaults, suite in
            defaults.set("https://saved.example.com", forKey: "server")
            defaults.set("alice", forKey: "member")
            defaults.set("billing", forKey: "inbox")
            defaults.set("saved-token", forKey: "token")

            withArgumentDomain(["member": 1, "inbox": true, "token": ["x"]], on: defaults) {
                let config = InboxLaunchConfiguration.resolve(
                    defaults: defaults,
                    persistentDomainName: suite,
                    normalize: ServerAddress.normalized
                )
                check(
                    config == InboxLaunchConfiguration(
                        server: "https://saved.example.com",
                        member: "alice",
                        inbox: "billing",
                        token: "saved-token"
                    ),
                    "non-String credential launch arguments are ignored"
                )
            }
        }

        if !failures.isEmpty {
            fputs("FAIL:\\n" + failures.joined(separator: "\\n") + "\\n", stderr)
            exit(1)
        }
      SWIFT

      bin = dir.join("inbox_launch_configuration_test")
      _, err, status = Open3.capture3(
        "swiftc", "-strict-concurrency=complete",
        "-I", native[:modules_dir].to_s,
        "-I", native[:bin_path].to_s,
        config_src.to_s, main_swift.to_s,
        *native[:link_args],
        "-o", bin.to_s
      )
      assert status.success?, "InboxLaunchConfiguration compile failed: #{err}"

      out, err, status = Open3.capture3(bin.to_s)
      assert status.success?, "InboxLaunchConfiguration runtime checks failed: #{out}#{err}"
    end
  end

  private

  def built_instant_record_native
    package_dir = ROOT.join("native/ios/InstantRecordNative")
    build_log, status = Open3.capture2e("swift", "build", "--package-path", package_dir.to_s)
    assert status.success?, "swift build InstantRecordNative failed:\n#{build_log}"

    bin_path_out, err, status = Open3.capture3("swift", "build", "--package-path", package_dir.to_s, "--show-bin-path")
    assert status.success?, "swift build --show-bin-path failed: #{err}"

    bin_path = Pathname(bin_path_out.strip)
    modules_dir = bin_path.join("Modules")
    modules_dir = bin_path unless modules_dir.directory?

    link_args =
      if bin_path.join("libInstantRecordNative.a").file?
        [bin_path.join("libInstantRecordNative.a").to_s]
      elsif bin_path.join("InstantRecordNative.o").file?
        [bin_path.join("InstantRecordNative.o").to_s]
      else
        objects = Dir[bin_path.join("InstantRecordNative.build/*.o").to_s].sort
        refute_empty objects, "No compiled InstantRecordNative library or object files found in #{bin_path}"
        objects
      end

    { bin_path: bin_path, modules_dir: modules_dir, link_args: link_args }
  end

  def darwin_toolchain?
    RUBY_PLATFORM.include?("darwin") &&
      system("command -v swiftc >/dev/null 2>&1") &&
      system("command -v cc >/dev/null 2>&1")
  end
end
