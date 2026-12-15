require "json"
require "pathname"
require "rbconfig"
require "time"
require_relative "compiler"

module InstantRecord
  # CI-ready headless dual-runtime parity and seeded chaos simulation harness.
  # Exercises CRuby (with Postgres or SQLite), compiled app.wasm (Node AppHost),
  # and compiled Native C ABI (Ruby Fiddle) against the same authoritative sync
  # server, strictly asserting empty WASI/native stderr and bit-for-bit convergence.
  module Testing
    INT32_MAX = 2_147_483_647
    INT32_MIN = -2_147_483_648

    DEFAULT_MODELS = %w[Issue AuthNote].freeze
    DEFAULT_ENDPOINT = InstantRecord::DEFAULT_MOUNT_PATH
    BOOTSTRAP_ABORT_MODES = %i[network_drop server_503 truncated_body].freeze

    DEFAULT_EXCLUDE_COLUMNS = %w[sync_state].freeze
    INTEGER_COLUMNS = %w[server_version word_count revision].freeze
    ROW_KEY_MISSING = Object.new.freeze
    UTC_SUFFIX_Z = "Z".freeze
    ZERO_FRAC_SUFFIX = ".#{'0' * InstantRecord::TIME_PRECISION}Z".freeze
    ZERO_FRAC_PADS = Array.new(InstantRecord::TIME_PRECISION) { |n| "#{'0' * n}Z".freeze }.freeze
    SQLITE_UTC_FALLBACK_RE = /\A\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:\.\d+)?\z/
    FAST_UTC_FIXED_RE = /\A\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|02-(?:0[1-9]|1\d|2[0-8]))[ T](?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d\.\d{#{InstantRecord::TIME_PRECISION}}Z?\z/
    FAST_UTC_GENERAL_RE = /\A\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|02-(?:0[1-9]|1\d|2[0-9]))[ Tt](?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:[Zz]|[+-]00(?::?00)?)?\z/
    FAST_OFFSET_RE = /\A\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|02-(?:0[1-9]|1\d|2[0-9]))[ Tt](?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?[+-](?:[01]\d|2[0-3]):?[0-5]\d\z/
    private_constant :DEFAULT_EXCLUDE_COLUMNS, :INTEGER_COLUMNS, :ROW_KEY_MISSING,
                     :UTC_SUFFIX_Z, :ZERO_FRAC_SUFFIX, :ZERO_FRAC_PADS,
                     :SQLITE_UTC_FALLBACK_RE, :FAST_UTC_FIXED_RE, :FAST_UTC_GENERAL_RE,
                     :FAST_OFFSET_RE

    Error = Class.new(StandardError)
    ParityMismatch = Class.new(Error)
    StderrError = Class.new(Error)
    ConvergenceError = Class.new(Error)

    Artifacts = Struct.new(:wasm_path, :native_lib_path, :toolchain_path, :web_node_modules, keyword_init: true) do
      def wasm_available?
        !wasm_path.nil? && File.file?(wasm_path) && !web_node_modules.nil? && File.directory?(web_node_modules)
      end

      def native_available?
        !native_lib_path.nil? && File.file?(native_lib_path)
      end
    end

    class << self
      def gem_root
        Compiler.gem_root
      end

      def shared_library_name
        Compiler::NativeBuild.shared_library_name
      end

      # Discover compiled Wasm and Native artifacts (and optionally compile them
      # on demand when build: true and a toolchain file is present).
      def resolve_artifacts(root: nil, wasm_path: nil, native_lib_path: nil, toolchain: nil, build: false)
        search_roots = [root, gem_root].compact.map { |p| Pathname(p).expand_path }.uniq
        toolchain_path = find_toolchain(toolchain, search_roots)

        if build && toolchain_path
          build_artifacts!(root: root, toolchain_path: toolchain_path)
        end

        resolved_wasm = find_wasm(wasm_path, search_roots)
        resolved_native = find_native_lib(native_lib_path, search_roots)
        resolved_modules = find_web_node_modules(toolchain_path, search_roots)

        Artifacts.new(
          wasm_path: resolved_wasm,
          native_lib_path: resolved_native,
          toolchain_path: toolchain_path,
          web_node_modules: resolved_modules
        )
      end

      def select_runtimes(requested: nil, artifacts:, require_compiled: false)
        wanted =
          if requested.nil? || requested.to_s.strip.empty?
            list = [:cruby]
            list << :wasm if artifacts.wasm_available? || require_compiled
            list << :native if artifacts.native_available? || require_compiled
            list
          else
            Array(requested).flat_map { |r| r.to_s.split(",") }.map { |r| r.strip.downcase.to_sym }.reject(&:empty?).uniq
          end

        unknown = wanted - %i[cruby wasm native]
        raise ArgumentError, "Unknown runtime(s): #{unknown.join(', ')}. Expected cruby, wasm, or native." unless unknown.empty?

        if wanted.include?(:wasm) && !artifacts.wasm_available?
          raise Error, "Wasm runtime requested but app.wasm or WEB_NODE_MODULES is missing " \
            "(wasm=#{artifacts.wasm_path.inspect}, web_node_modules=#{artifacts.web_node_modules.inspect}). " \
            "Build with `rake compile` or pass WASM_PATH=..."
        end

        if wanted.include?(:native) && !artifacts.native_available?
          raise Error, "Native C ABI runtime requested but #{shared_library_name} is missing " \
            "(native=#{artifacts.native_lib_path.inspect}). " \
            "Build with `rake compile:native` or pass NATIVE_LIB_PATH=..."
        end

        wanted
      end

      # Canonicalize a record attribute value so Postgres, SQLite, Wasm, and
      # Native values compare bit-for-bit deterministically.
      def canonical_value(column, value)
        canonical_by_kind(column_kind(column.to_s), value)
      end

      def canonical_timestamp(value)
        if value.is_a?(Time)
          time = value.instance_of?(Time) ? (value.utc? ? value : value.getutc) : value.utc
          return time.iso8601(InstantRecord::TIME_PRECISION)
        end

        str = value.instance_of?(String) ? value : value.to_s
        b0 = str.getbyte(0)
        return nil unless b0

        if b0 <= 32 || str.getbyte(-1) <= 32
          str = str.strip
          return nil if str.empty?
        end

        precision = InstantRecord::TIME_PRECISION

        # Ultra-fast path for valid non-Feb-29 SQLite and ISO-8601 UTC strings
        # already carrying TIME_PRECISION fractional digits.
        if FAST_UTC_FIXED_RE.match?(str)
          return str if str.getbyte(10) == 84 && str.end_with?("Z") && timestamp_encoding?(str)

          return utc_timestamp(str.byteslice(0, 20 + precision), UTC_SUFFIX_Z)
        end

        # General fast path for other valid UTC timestamps (varying fraction
        # lengths, Feb 29 leap years, lowercase t/z, and zero offsets).
        if FAST_UTC_GENERAL_RE.match?(str)
          formatted = format_fast_utc_timestamp(str, precision)
          return formatted if formatted
        elsif precision == 6 && FAST_OFFSET_RE.match?(str)
          formatted = format_fast_offset_timestamp(str, precision)
          return formatted if formatted
        end

        # SQLite stores UTC timestamps without zone suffix ("YYYY-MM-DD HH:MM:SS.ffffff").
        time =
          if SQLITE_UTC_FALLBACK_RE.match?(str)
            Time.parse("#{str.tr(' ', 'T')}Z").utc
          else
            Time.parse(str).utc
          end
        time.iso8601(precision)
      end

      def canonical_rows(rows, exclude_columns: DEFAULT_EXCLUDE_COLUMNS)
        row_list = rows.is_a?(Array) ? rows : Array(rows)
        excluded = Array(exclude_columns).to_h { |col| [col.to_s, true] }
        plan = build_row_plan(row_list.first, excluded) if row_list.first.is_a?(Hash)

        result = row_list.map do |row|
          (plan && canonicalize_planned_row(row, *plan)) || canonicalize_row_general(row, excluded)
        end

        # Rows already in order stay as they are: sort_by! may swap equal ids.
        ids = result.map { |row| row["id"].to_s }
        result.sort_by! { |row| row["id"].to_s } unless ids == ids.sort
        result
      end

      def canonical_json(object)
        JSON.pretty_generate(deep_sort(object))
      end

      def elapsed_ms(started)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(1)
      end

      def build_drivers(runtime_names:, artifacts:, network:, server:, models: DEFAULT_MODELS, cruby_bridge: nil)
        drivers = {}
        Array(runtime_names).map(&:to_sym).uniq.each do |sym|
          drivers[sym] =
            case sym
            when :cruby
              Runtimes::CRubyRuntime.new(network: network, server: server, model_names: models, **{ bridge: cruby_bridge }.compact)
            when :wasm
              Runtimes::WasmRuntime.new(
                wasm_path: artifacts.wasm_path,
                web_node_modules: artifacts.web_node_modules,
                network: network
              )
            when :native
              Runtimes::NativeRuntime.new(
                lib_path: artifacts.native_lib_path,
                network: network
              )
            else
              raise ArgumentError, "Unknown runtime: #{sym.inspect}. Expected cruby, wasm, or native."
            end
        end
        drivers
      rescue StandardError
        close_drivers(drivers)
        raise
      end

      def close_drivers(drivers, server: nil)
        drivers&.each_value do |driver|
          driver&.close
        rescue StandardError
          nil
        end
        server&.close
      end

      def with_runtime_harness(runtime_names:, artifacts:, rails_app: nil, database_url: nil, models: DEFAULT_MODELS, cruby_bridge: nil)
        server = AuthoritativeServer.build(rails_app: rails_app, database_url: database_url, models: models)
        network = FaultNetwork.new(server)
        drivers = build_drivers(
          runtime_names: runtime_names,
          artifacts: artifacts,
          network: network,
          server: server,
          models: models,
          cruby_bridge: cruby_bridge
        )
        yield server, network, drivers
      ensure
        close_drivers(drivers, server: server)
      end

      def verify_parity(
        rails_app: nil,
        root: nil,
        database_url: ENV["DATABASE_URL"],
        runtimes: ENV["RUNTIMES"],
        wasm_path: ENV["WASM_PATH"],
        native_lib_path: ENV["NATIVE_LIB_PATH"],
        toolchain: ENV["INSTANT_RECORD_TOOLCHAIN"],
        build: ENV["BUILD"] == "1",
        require_compiled: ENV["REQUIRE_COMPILED"] == "1",
        out: $stdout
      )
        artifacts, selected = prepare_runtimes(
          root: root,
          runtimes: runtimes,
          wasm_path: wasm_path,
          native_lib_path: native_lib_path,
          toolchain: toolchain,
          build: build,
          require_compiled: require_compiled
        )

        suite = ParitySuite.new(
          runtimes: selected,
          artifacts: artifacts,
          rails_app: rails_app,
          database_url: database_url,
          out: out
        )
        suite.run
      end

      def run_chaos(
        seeds: nil,
        steps: ENV.fetch("STEPS", "60").to_i,
        clients: ENV.fetch("CLIENTS", "3").to_i,
        rails_app: nil,
        root: nil,
        database_url: ENV["DATABASE_URL"],
        runtimes: ENV["RUNTIMES"],
        wasm_path: ENV["WASM_PATH"],
        native_lib_path: ENV["NATIVE_LIB_PATH"],
        toolchain: ENV["INSTANT_RECORD_TOOLCHAIN"],
        build: ENV["BUILD"] == "1",
        require_compiled: ENV["REQUIRE_COMPILED"] == "1",
        out: $stdout
      )
        artifacts, selected = prepare_runtimes(
          root: root,
          runtimes: runtimes,
          wasm_path: wasm_path,
          native_lib_path: native_lib_path,
          toolchain: toolchain,
          build: build,
          require_compiled: require_compiled
        )
        seed_list = resolve_seeds(seeds)

        # Each seed has a bridge process of its own. The next seed's starts while
        # this one runs, so its boot is not waited for in full.
        bridge = nil
        next_bridge = nil
        seed_list.each_with_index.map do |seed, index|
          bridge = next_bridge
          next_bridge = nil
          next_bridge = standby_bridge if selected.include?(:cruby) && index + 1 < seed_list.size
          sim = ChaosSimulator.new(
            seed: seed,
            steps: steps,
            client_count: clients,
            runtimes: selected,
            artifacts: artifacts,
            rails_app: rails_app,
            database_url: database_url,
            out: out,
            cruby_bridge: bridge
          )
          sim.run
        end
      ensure
        [bridge, next_bridge].each do |unused|
          unused&.close
        rescue StandardError
          nil
        end
      end

      private

      # Nil when it does not start: its seed then starts a bridge of its own and
      # reports what is wrong in its turn.
      def standby_bridge
        Runtimes::CRubyRuntime::StandbyBridge.new
      rescue StandardError
        nil
      end

      def prepare_runtimes(root:, runtimes:, wasm_path:, native_lib_path:, toolchain:, build:, require_compiled:)
        artifacts = resolve_artifacts(
          root: root,
          wasm_path: wasm_path,
          native_lib_path: native_lib_path,
          toolchain: toolchain,
          build: build
        )
        selected = select_runtimes(requested: runtimes, artifacts: artifacts, require_compiled: require_compiled)
        [artifacts, selected]
      end

      def resolve_seeds(seeds)
        if seeds
          Array(seeds).map(&:to_i)
        elsif ENV["SEED"] && !ENV["SEED"].strip.empty?
          ENV["SEED"].split(",").map { |s| Integer(s.strip) }
        else
          count = ENV.fetch("SEEDS", "3").to_i
          base = 20261121
          Array.new([count, 1].max) { |i| base + i }
        end
      end

      # A "-02-29" date in a year that has none is left to Time.parse.
      def missing_leap_day?(str)
        str.byteslice(5, 5) == "02-29" && !Date.gregorian_leap?(str.byteslice(0, 4).to_i)
      end

      # Where the zone starts: after the seconds and their fraction, if any.
      def zone_position(str)
        str.index(/[^.\d]/, 19) || str.bytesize
      end

      # Ends text, a fresh copy up to its fraction, as "YYYY-MM-DDTHH:MM:SS.ffffffZ".
      def utc_timestamp(text, suffix)
        text.force_encoding(Encoding::UTF_8) unless timestamp_encoding?(text)
        text.setbyte(10, 84)
        text << suffix
      end

      def timestamp_encoding?(str)
        str.encoding == Encoding::UTF_8 || str.encoding == Encoding::US_ASCII
      end

      def format_fast_utc_timestamp(str, precision)
        return nil if missing_leap_day?(str)

        zone_pos = zone_position(str)
        # Lowercase 't' without a zone suffix is parsed in local time by Time.parse.
        return nil if zone_pos == str.bytesize && str.getbyte(10) == 116
        return utc_timestamp(str.byteslice(0, 19), ZERO_FRAC_SUFFIX) if zone_pos == 19

        digits = [zone_pos - 20, precision].min
        utc_timestamp(str.byteslice(0, 20 + digits), ZERO_FRAC_PADS[precision - digits])
      end

      def format_fast_offset_timestamp(str, precision)
        return nil if missing_leap_day?(str)

        year, month, day, hour, min, sec = str.unpack("a4xa2xa2xa2xa2xa2").map(&:to_i)
        zone_pos = zone_position(str)
        usec = zone_pos == 19 ? 0 : str.byteslice(20, [zone_pos - 20, 6].min).ljust(6, "0").to_i

        sign = str.getbyte(zone_pos) == 43 ? 1 : -1
        offset_hours = str.byteslice(zone_pos + 1, 2).to_i
        offset_minutes = str.byteslice(-2, 2).to_i
        offset_sec = sign * (offset_hours * 3600 + offset_minutes * 60)

        (Time.utc(year, month, day, hour, min, sec, usec) - offset_sec).iso8601(precision)
      end

      def column_kind(col)
        if col.end_with?("_at")
          :timestamp
        elsif INTEGER_COLUMNS.include?(col)
          :integer
        else
          :plain
        end
      end

      def canonical_by_kind(kind, value)
        return nil if value.nil?

        case kind
        when :timestamp then canonical_timestamp(value)
        when :integer then value.is_a?(Integer) ? value : value.to_i
        else canonical_plain(value)
        end
      end

      def canonical_plain(value)
        return value if value == true || value == false || value.is_a?(Integer)

        str = value.instance_of?(String) ? value : value.to_s
        str.encoding == Encoding::UTF_8 ? str : str.encode(Encoding::UTF_8)
      end

      # The first row's columns, read once for every row of the same shape:
      # the kept columns in order as [name, key, kind], and the excluded keys.
      # nil where two keys name one column.
      def build_row_plan(row, excluded)
        return nil if row.keys.map(&:to_s).uniq!

        columns = []
        excluded_keys = []
        row.each_key do |key|
          col = key.to_s
          if excluded.key?(col)
            excluded_keys << key
          else
            columns << [col, key, column_kind(col)]
          end
        end

        [columns.sort_by!(&:first), excluded_keys]
      end

      # nil where the row does not have exactly the plan's keys.
      def canonicalize_planned_row(row, columns, excluded_keys)
        return nil unless row.is_a?(Hash) && row.size == columns.size + excluded_keys.size
        return nil unless excluded_keys.all? { |key| row.key?(key) }

        out = {}
        columns.each do |col, key, kind|
          value = row.fetch(key, ROW_KEY_MISSING)
          return nil if value.equal?(ROW_KEY_MISSING)

          out[col] = canonical_by_kind(kind, value)
        end
        out
      end

      def canonicalize_row_general(row, excluded)
        pairs = {}
        row.each do |key, value|
          col = key.to_s
          pairs[col] = canonical_value(col, value) unless excluded.key?(col)
        end
        pairs.sort_by(&:first).to_h
      end

      # Hash keys become sorted Strings; where a String and a Symbol key
      # collide, the String key's value is kept.
      def deep_sort(obj)
        case obj
        when Hash
          obj.keys.map(&:to_s).sort.each_with_object({}) do |key, sorted|
            sorted[key] = deep_sort(obj[obj.key?(key) ? key : key.to_sym])
          end
        when Array
          obj.map { |element| deep_sort(element) }
        else
          obj
        end
      end

      def find_toolchain(explicit, search_roots)
        return explicit if explicit.is_a?(Compiler::Toolchain)

        candidates = []
        candidates << explicit if explicit && !explicit.to_s.empty?
        search_roots.each do |base|
          candidates << base.join("config/instant_record_toolchain.env").to_s
          candidates << base.join("compiled/toolchain.env").to_s
        end
        home = ENV["HOME"]
        candidates << File.join(home, ".cache/instant-record-tools/toolchain.env") if home && !home.empty?
        candidates.find { |path| File.file?(path) && (path == explicit || Compiler::Toolchain.load(path).filled_in?) } || packed_toolchain
      end

      def packed_toolchain
        Compiler::PackedToolchain.find
      rescue Compiler::BuildError
        nil
      end

      def find_wasm(explicit, search_roots)
        return File.expand_path(explicit) if explicit && !explicit.to_s.empty?

        patterns = search_roots.flat_map do |base|
          [
            base.join("compiled/web/dist/app-*.wasm").to_s,
            base.join("tmp/instant_record/compiled/web/dist/app-*.wasm").to_s,
            base.join("public/instant_record_compiled/current/app-*.wasm").to_s
          ]
        end
        patterns.each do |glob|
          found = Dir.glob(glob).max_by { |path| File.mtime(path) }
          return File.expand_path(found) if found
        end
        nil
      end

      def find_native_lib(explicit, search_roots)
        return File.expand_path(explicit) if explicit && !explicit.to_s.empty?

        lib = shared_library_name
        search_roots.each do |base|
          [
            base.join("compiled/.build-native", lib),
            base.join("tmp/instant_record/compiled/.build-native", lib)
          ].each do |candidate|
            return candidate.to_s if candidate.file?
          end
        end
        nil
      end

      def find_web_node_modules(toolchain_path, search_roots)
        if toolchain_path.is_a?(Compiler::Toolchain) || (toolchain_path && File.file?(toolchain_path))
          tc = Compiler::Toolchain.load(toolchain_path)
          configured = tc["WEB_NODE_MODULES"]
          return configured if configured && File.directory?(configured)
        end

        search_roots.each do |base|
          [
            base.join("compiled/web/node_modules"),
            base.join("tmp/instant_record/compiled/web/node_modules")
          ].each do |candidate|
            return candidate.to_s if candidate.directory?
          end
        end
        nil
      end

      def build_artifacts!(root:, toolchain_path:)
        if root && Pathname(root).realpath != gem_root
          models = InstantRecord.syncable_models
          options = {
            root: root, models: models.map(&:name), sync_windows: Compiler.sync_windows(models),
            toolchain: toolchain_path, endpoint: InstantRecord::DEFAULT_MOUNT_PATH
          }
          Compiler.build(**options)
          Compiler.build_native(**options)
        else
          Compiler.build_demo(toolchain: toolchain_path)
          Compiler.build_demo_native(toolchain: toolchain_path)
        end
      end
    end
  end
end

require_relative "testing/authoritative_server"
require_relative "testing/fault_network"
require_relative "testing/runtimes/base"
require_relative "testing/runtimes/cruby_runtime"
require_relative "testing/runtimes/wasm_runtime"
require_relative "testing/runtimes/native_runtime"
require_relative "testing/parity_suite"
require_relative "testing/chaos_simulator"
