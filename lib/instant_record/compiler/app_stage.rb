require "fileutils"
require "pathname"
require "prism"
require "set"
require "stringio"
require "strscan"
require_relative "browser_migrations"
require_relative "manifest"
require_relative "reachability_tracer"
require_relative "route_analyzer"
require_relative "runner"

module InstantRecord
  class Compiler
    module FileCopy
      EMPTY_ARRAY = [].freeze
      EMPTY_SET = Set.new.freeze
      SMALL_FILE_THRESHOLD = 262_144
      CREATE_EXCL_MODE = File::WRONLY | File::CREAT | File::EXCL | File::BINARY
      CREATE_TRUNC_MODE = File::WRONLY | File::CREAT | File::TRUNC | File::BINARY

      module_function

      def copy_tree(source, target, ignore: EMPTY_ARRAY, visited: EMPTY_SET)
        source_str = normalize_tree_path(source)
        target_str = normalize_tree_path(target)

        root_stat = File.stat(source_str)
        seen = {}
        unless visited.empty?
          visited.each do |entry|
            st = File.stat(entry)
            (seen[st.dev] ||= {})[st.ino] = true
          rescue SystemCallError
            next
          end
        end

        ignored = if ignore.is_a?(Array)
          ignore.empty? ? nil : ignore.to_h { |name| [name, true] }
        elsif ignore.respond_to?(:empty?) && ignore.empty?
          nil
        else
          ignore
        end

        copy_tree_dir(source_str, target_str, root_stat, ignored, seen, top: true)
      end

      def normalize_tree_path(path)
        path = File.path(path)
        while path.length > 1 && path.end_with?(File::SEPARATOR)
          path = path.chomp(File::SEPARATOR)
        end
        path
      end
      private_class_method :normalize_tree_path

      def copy_tree_dir(source_str, target_str, dir_stat, ignored, seen, top:)
        dev_seen = (seen[dir_stat.dev] ||= {})
        ino = dir_stat.ino
        return if dev_seen.key?(ino)

        dev_seen[ino] = true
        begin
          begin
            Dir.mkdir(target_str)
          rescue Errno::ENOENT
            raise unless top

            FileUtils.mkdir_p(target_str)
          rescue Errno::EEXIST
            raise unless File.directory?(target_str)
          end

          Dir.each_child(source_str) do |name|
            next if ignored&.include?(name)

            src = "#{source_str}/#{name}"
            dest = "#{target_str}/#{name}"
            stat = File.stat(src)
            if stat.directory?
              copy_tree_dir(src, dest, stat, ignored, seen, top: false)
            else
              copy_file(src, dest, stat)
            end
          end
        ensure
          dev_seen.delete(ino)
        end
      end
      private_class_method :copy_tree_dir

      def copy_file(src, dest, stat)
        mode = stat.mode & 0o777
        if stat.file? && stat.size <= SMALL_FILE_THRESHOLD
          data = File.binread(src)
          begin
            File.binwrite(dest, data, mode: CREATE_EXCL_MODE, perm: mode)
          rescue Errno::EEXIST
            check_not_same_file!(src, dest, stat)
            File.binwrite(dest, data, perm: mode)
          end
        else
          File.open(src, File::RDONLY | File::BINARY) do |in_f|
            begin
              File.open(dest, CREATE_EXCL_MODE, mode) { |out_f| IO.copy_stream(in_f, out_f) }
            rescue Errno::EEXIST
              check_not_same_file!(src, dest, stat)
              File.open(dest, CREATE_TRUNC_MODE, mode) { |out_f| IO.copy_stream(in_f, out_f) }
            end
          end
        end
      end

      def check_not_same_file!(src, dest, stat)
        dest_stat = begin
          File.stat(dest)
        rescue SystemCallError
          nil
        end
        if dest_stat && dest_stat.dev == stat.dev && dest_stat.ino == stat.ino
          raise ArgumentError, "same file: #{src} and #{dest}"
        end
      end
      private_class_method :check_not_same_file!
    end

    # Stage a Rails app (or one declared local-first island within a monolith)
    # for Roundhouse without touching the original checkout, and emit a
    # canonical `instant_record.manifest.json`.
    module AppStage
      STATIC_FOLDERS = %w[app/assets app/javascript config/locales].freeze

      FILES = %w[
        Gemfile config/application.rb config/routes.rb config/importmap.rb db/schema.rb
      ].freeze

      FOREIGN_KEY = /^[ \t]*add_foreign_key\s+["'](\w+)["'],\s*["'](\w+)["'].*\n?/

      DUMP_HEADER = /
        \A(?:\#[^\n]*\n|\n)*
        ActiveRecord::Schema\[\d+\.\d+\]\.define\(version:\ [\d_]+\)\ do\n
        (?:\n|[ ]{2}\#[^\n]*\n|[ ]{2}enable_extension\ "[\w.]+"\n)*
      /x
      DUMP_STRING = /"[^"\\#\r\n]*"/
      DUMP_OPTIONS = /(?:, \w+: (?:#{DUMP_STRING}|:\w+|-?\d+(?:\.\d+)?|true|false|nil|\{\}))*/
      DUMP_COLUMN = /    t\.\w+ (?:#{DUMP_STRING}|\[#{DUMP_STRING}(?:, #{DUMP_STRING})*\])#{DUMP_OPTIONS}\n/
      DUMP_TABLE = /(\n*  create_table "(\w+)"#{DUMP_OPTIONS} do \|t\|\n)(?:#{DUMP_COLUMN})+  end\n/
      private_constant :DUMP_HEADER, :DUMP_STRING, :DUMP_OPTIONS, :DUMP_COLUMN, :DUMP_TABLE

      StageResult = Struct.new(:manifest, :route_analysis, :trace, :overrides, keyword_init: true)

      module_function

      # `sync_windows` is what the loaded app says of its models' windows (Compiler.sync_windows).
      # It knows every number; the source tells those that are written in it.
      def analyze(source:, native: false, island: nil, overrides: nil, models: nil, sync_windows: nil, migration_paths: nil, overlay_dir: nil)
        source_path = File.expand_path(source.to_s)
        file_config = Manifest.load_config(source_path, island: island)
        routes_config = Manifest.load_routes_config(source_path, island: island)
        route_analysis = RouteAnalyzer.analyze(
          source_root: source_path,
          island: island,
          config_routes: routes_config[:routes],
          config_islands: routes_config[:declared_islands]
        )
        merged_overrides = Manifest.merge_overrides(file_config, route_analysis.overrides, overrides)

        trace = ReachabilityTracer.trace(
          source_root: source_path,
          route_analysis: route_analysis,
          overrides: merged_overrides,
          native: native,
          migration_paths: migration_paths,
          overlay_dir: overlay_dir
        )

        manifest_models = build_manifest_models(trace, explicit_models: models, island_mode: route_analysis.has_local_first, sync_windows: sync_windows)
        unread_windows = sync_windows ? [] : unread_sync_windows(trace, manifest_models)
        server_routes = Manifest.deduplicate_routes(route_analysis.server_routes + merged_overrides[:server_routes])

        manifest = Manifest.new(
          "schema_version" => Manifest::SCHEMA_VERSION,
          "mode" => route_analysis.has_local_first ? "island" : "full",
          "island" => route_analysis.island,
          "models" => manifest_models,
          "local_routes" => route_analysis.local_routes,
          "server_routes" => server_routes,
          "staged" => {
            "controllers" => trace.controllers,
            "models" => trace.models,
            "views" => trace.views,
            "helpers" => trace.helpers,
            "migrations" => trace.manifest_migrations,
            "screens" => trace.screens
          },
          "includes" => merged_overrides[:include],
          "diagnostics" => trace.diagnostics + unread_windows
        )

        StageResult.new(
          manifest: manifest,
          route_analysis: route_analysis,
          trace: trace,
          overrides: merged_overrides
        )
      end

      def stage(source:, target:, native: false, island: nil, overrides: nil, models: nil, sync_windows: nil, migration_paths: nil, overlay_dir: nil, manifest_path: nil)
        src_root = File.realpath(source)
        dst_root = File.expand_path(target.to_s)
        analysis = analyze(
          source: src_root,
          native: native,
          island: island,
          overrides: overrides,
          models: models,
          sync_windows: sync_windows,
          migration_paths: migration_paths,
          overlay_dir: overlay_dir
        )
        # A build without its window syncs the whole table, and nothing would say so.
        unread = analysis.manifest.diagnostics.select { |diagnostic| diagnostic["kind"] == "sync_window" }
        raise BuildError, unread.map { |diagnostic| diagnostic["message"] }.join("\n") if unread.any?

        remove_if_present(dst_root)
        mkdir_or_mkpath(dst_root)

        src_prefix = "#{src_root}#{File::SEPARATOR}"
        dst_prefix = "#{dst_root}#{File::SEPARATOR}"
        created_dirs = { dst_root => true }

        STATIC_FOLDERS.each do |rel|
          dir = "#{src_root}/#{rel}"
          next unless File.directory?(dir)

          dest_dir = "#{dst_root}/#{rel}"
          ensure_dir(File.dirname(dest_dir), created_dirs)
          FileCopy.copy_tree(dir, dest_dir)
          created_dirs[dest_dir] = true
        end

        has_local_first = analysis.route_analysis.has_local_first
        FILES.each do |rel|
          next if has_local_first && (rel == "config/routes.rb" || rel == "config/application.rb")

          stage_file_if_present(src_root, dst_root, src_prefix, dst_prefix, rel, created_dirs)
        end

        if has_local_first
          routes_dest = "#{dst_root}/config/routes.rb"
          ensure_dir("#{dst_root}/config", created_dirs)
          File.write(routes_dest, analysis.route_analysis.local_routes_source)
          stage_island_application_rb(src_root, dst_root, src_prefix, dst_prefix, created_dirs)
        else
          routes_dir = "#{src_root}/config/routes"
          if File.directory?(routes_dir)
            ensure_dir("#{dst_root}/config", created_dirs)
            FileCopy.copy_tree(routes_dir, "#{dst_root}/config/routes")
            created_dirs["#{dst_root}/config/routes"] = true
          end
        end

        trace = analysis.trace
        trace.controllers.union(trace.models, trace.views, trace.helpers, trace.screens, trace.extra_files).each do |rel|
          stage_file_if_present(src_root, dst_root, src_prefix, dst_prefix, rel, created_dirs)
        end

        if overlay_dir && File.directory?(overlay_dir)
          FileCopy.copy_tree(overlay_dir, "#{dst_root}/app")
        end

        schema_path = "#{dst_root}/db/schema.rb"
        unless File.file?(schema_path)
          raise BuildError, "The compiled app needs db/schema.rb. Run bin/rails db:migrate and db:schema:dump first."
        end
        if has_local_first
          stage_island_schema(schema_path, analysis)
        else
          drop_foreign_keys_to_unsynced_tables(schema_path, analysis.manifest)
        end

        if manifest_path
          manifest_dir = File.dirname(manifest_path.to_s)
          FileUtils.mkdir_p(manifest_dir) unless created_dirs[manifest_dir] || File.directory?(manifest_dir)
          File.write(manifest_path, analysis.manifest.to_json)
        end

        analysis
      end

      # Emit a minimal config/application.rb for island builds so host monolith
      # middleware, ActiveStorage config, and server-only requires never break
      # Roundhouse while preserving the application module name and defaults.
      def stage_island_application_rb(src_root, dst_root, src_prefix, dst_prefix, created_dirs)
        src_path = "#{src_root}/config/application.rb"
        return unless File.file?(src_path)

        source = File.read(src_path)
        synthesized = synthesize_island_application_rb(source)
        if synthesized
          ensure_dir("#{dst_root}/config", created_dirs)
          File.write("#{dst_root}/config/application.rb", synthesized)
        else
          stage_file_if_present(src_root, dst_root, src_prefix, dst_prefix, "config/application.rb", created_dirs)
        end
      end
      private_class_method :stage_island_application_rb

      def synthesize_island_application_rb(source)
        parsed = Prism.parse(source)
        return nil unless parsed.success?

        app_module, app_class = find_rails_application_class(parsed.value.statements)
        return nil unless app_class

        settings = []
        extract_safe_app_settings(app_class.body, settings)

        lines = [%(require "rails"), ""]
        indent = ""
        if app_module
          lines << "module #{app_module}"
          indent = "  "
        end
        lines << "#{indent}class Application < Rails::Application"
        settings.each { |line| lines << "#{indent}  #{line}" }
        lines << "#{indent}end"
        lines << "end" if app_module
        "#{lines.join("\n")}\n"
      end
      private_class_method :synthesize_island_application_rb

      def find_rails_application_class(node, namespace = [])
        return nil unless node

        body = node.is_a?(Prism::StatementsNode) ? node.body : [node]
        body.each do |stmt|
          case stmt
          when Prism::ModuleNode
            mod_name = stmt.constant_path.slice
            found = find_rails_application_class(stmt.body, namespace + [mod_name])
            return found if found
          when Prism::ClassNode
            sup = stmt.superclass&.slice
            if sup == "Rails::Application" || sup == "::Rails::Application"
              return [namespace.empty? ? nil : namespace.join("::"), stmt]
            end
          end
        end
        nil
      end
      private_class_method :find_rails_application_class

      def extract_safe_app_settings(node, out)
        return unless node

        body = node.is_a?(Prism::StatementsNode) ? node.body : [node]
        body.each do |stmt|
          next unless stmt.is_a?(Prism::CallNode)
          next unless stmt.receiver.is_a?(Prism::CallNode) && stmt.receiver.receiver.nil? && stmt.receiver.name == :config

          if stmt.name == :load_defaults || stmt.name == :time_zone=
            out << stmt.slice.strip
          end
        end
      end
      private_class_method :extract_safe_app_settings

      # In island mode, filter db/schema.rb to only tables reachable by the island's
      # staged models plus InstantRecord's framework tables, dropping Postgres
      # extensions, unrelated host tables, and foreign keys to unsynced or dropped
      # tables, and injecting any missing framework tables from the gem's migrations.
      def stage_island_schema(schema_path, analysis)
        source = File.read(schema_path)
        reachable = ReachabilityTracer::FRAMEWORK_TABLES.to_set
        analysis.trace.model_metadata.each_value do |meta|
          reachable << meta["table"] if meta["table"]
        end
        analysis.manifest.models.each do |entry|
          reachable << entry["table"] if entry["table"]
        end

        source = compact_schema_dump(source, reachable)
        parsed = Prism.parse(source)
        unless parsed.success?
          return drop_foreign_keys_to_unsynced_tables(schema_path, analysis.manifest)
        end

        define_call = find_schema_define_call(parsed.value.statements)
        unless define_call
          return drop_foreign_keys_to_unsynced_tables(schema_path, analysis.manifest)
        end

        stmts = define_call.block.body.is_a?(Prism::StatementsNode) ? define_call.block.body.body : []
        create_calls = stmts.select { |s| schema_call_name?(s, :create_table) }
        if create_calls.empty?
          return drop_foreign_keys_to_unsynced_tables(schema_path, analysis.manifest)
        end

        synced = analysis.manifest.models.to_h { |entry| [entry["table"], true] }

        present_tables = Set.new
        dropped_tables = Set.new
        create_calls.each do |call|
          name = schema_first_string_arg(call)
          next unless name

          if reachable.include?(name)
            present_tables << name
          else
            dropped_tables << name
          end
        end

        kept_blocks = []
        stmts.each do |stmt|
          next unless stmt.is_a?(Prism::CallNode) && stmt.receiver.nil?

          case stmt.name
          when :enable_extension
            next
          when :create_table
            name = schema_first_string_arg(stmt)
            kept_blocks << indent_schema_block(stmt.slice) if name && reachable.include?(name)
          when :add_foreign_key
            args = stmt.arguments&.arguments
            from = schema_string_literal(args&.dig(0))
            to = schema_string_literal(args&.dig(1))
            next if from && to && ((synced[from] && !synced[to]) || dropped_tables.include?(from) || dropped_tables.include?(to))

            kept_blocks << indent_schema_block(stmt.slice)
          else
            table = schema_first_string_arg(stmt)
            next if table && dropped_tables.include?(table)

            kept_blocks << indent_schema_block(stmt.slice)
          end
        end

        missing_framework = ReachabilityTracer::FRAMEWORK_TABLES.reject { |t| present_tables.include?(t) }
        unless missing_framework.empty?
          blocks = framework_table_blocks
          missing_framework.each do |table|
            kept_blocks << blocks[table] if blocks[table]
          end
        end

        header_end = define_call.block.opening_loc.end_offset
        header = source.byteslice(define_call.location.start_offset, header_end - define_call.location.start_offset)
        rebuilt = +"#{header}\n"
        rebuilt << kept_blocks.join("\n\n") << "\n" unless kept_blocks.empty?
        rebuilt << "end\n"
        File.write(schema_path, rebuilt)
      end
      private_class_method :stage_island_schema

      # In ordinary Rails dumps most AST nodes describe columns of tables the
      # island drops. Keep their declarations for index and foreign-key lookup.
      # Stop at the first unfamiliar construct and let Prism handle the suffix.
      def compact_schema_dump(source, reachable)
        return source if source.bytesize < 32 * 1024 || !source.ascii_only?

        scanner = StringScanner.new(source)
        return source unless scanner.skip(DUMP_HEADER)

        compact = source.byteslice(0, scanner.pos)
        while scanner.skip(DUMP_TABLE)
          if reachable.include?(scanner[2])
            compact << scanner.matched
          else
            compact << scanner[1] << "  end\n"
          end
        end
        # Checking syntax separately pays off only if enough of the AST goes away.
        return source if scanner.pos - compact.bytesize <= source.bytesize / 3
        return source unless Prism.parse_success?(source)

        compact << scanner.rest
      end
      private_class_method :compact_schema_dump

      def find_schema_define_call(statements)
        return nil unless statements.is_a?(Prism::StatementsNode)

        statements.body.find { |stmt| stmt.is_a?(Prism::CallNode) && stmt.name == :define && stmt.block.is_a?(Prism::BlockNode) }
      end
      private_class_method :find_schema_define_call

      def schema_call_name?(node, name)
        node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == name
      end
      private_class_method :schema_call_name?

      def schema_first_string_arg(call)
        schema_string_literal(call.arguments&.arguments&.first)
      end
      private_class_method :schema_first_string_arg

      def schema_string_literal(node)
        case node
        when Prism::StringNode, Prism::SymbolNode then node.unescaped
        end
      end
      private_class_method :schema_string_literal

      def indent_schema_block(slice)
        lines = slice.lines(chomp: true)
        return "" if lines.empty?

        first = "  #{lines.first.lstrip}"
        return first if lines.length == 1

        rest = lines[1..].map { |line| line.strip.empty? ? "" : line }
        ([first] + rest).join("\n")
      end
      private_class_method :indent_schema_block

      # Derive canonical create_table blocks for InstantRecord's framework tables
      # directly from the gem's own db/migrate/ using an isolated in-memory SQLite pool.
      def framework_table_blocks
        @framework_table_blocks ||= begin
          require "active_record"
          require "active_record/database_configurations"

          gem_migrate = File.expand_path("../../../db/migrate", __dir__)
          db_config = ActiveRecord::DatabaseConfigurations::HashConfig.new(
            "instant_record_framework",
            "primary",
            { adapter: "sqlite3", database: ":memory:" }
          )
          pool_config = ActiveRecord::ConnectionAdapters::PoolConfig.new(ActiveRecord::Base, db_config, :writing, :default)
          pool = ActiveRecord::ConnectionAdapters::ConnectionPool.new(pool_config)
          begin
            pool.with_connection do |conn|
              compiler = BrowserMigrations.new(conn)
              Dir.glob(File.join(gem_migrate, "[0-9]*_*.rb")).sort.each do |file|
                compiler.compile(file).each { |sql| conn.execute(sql) }
              end
            end
            io = StringIO.new
            ActiveRecord::SchemaDumper.dump(pool, io)
            dumped = io.string
          ensure
            pool.disconnect!
          end

          blocks = {}
          parsed = Prism.parse(dumped)
          define_call = find_schema_define_call(parsed.value.statements) if parsed.success?
          stmts = define_call&.block&.body.is_a?(Prism::StatementsNode) ? define_call.block.body.body : []
          stmts.each do |stmt|
            next unless schema_call_name?(stmt, :create_table)

            name = schema_first_string_arg(stmt)
            blocks[name] = indent_schema_block(stmt.slice) if name
          end
          blocks.freeze
        end
      end
      private_class_method :framework_table_blocks

      # SQLite on the device enforces foreign keys, but only synced tables are filled
      # there: a synced row that names a row of another table would be refused. The
      # server keeps every constraint.
      def drop_foreign_keys_to_unsynced_tables(schema, manifest)
        source = File.read(schema)
        return unless source.include?("add_foreign_key")

        synced = manifest.models.to_h { |entry| [entry["table"], true] }
        kept = source.gsub(FOREIGN_KEY) do |line|
          from = Regexp.last_match(1)
          to = Regexp.last_match(2)
          synced[from] && !synced[to] ? "" : line
        end
        File.write(schema, kept) unless kept == source
      end
      private_class_method :drop_foreign_keys_to_unsynced_tables

      def copy_file_if_present(source_path, target_path, rel)
        src_root = File.realpath(source_path)
        dst_root = File.expand_path(target_path.to_s)
        stage_file_if_present(
          src_root,
          dst_root,
          "#{src_root}#{File::SEPARATOR}",
          "#{dst_root}#{File::SEPARATOR}",
          rel,
          {}
        )
      end
      private_class_method :copy_file_if_present

      def stage_file_if_present(src_root, dst_root, src_prefix, dst_prefix, rel, created_dirs)
        rel_str = rel.to_s
        if File.absolute_path?(rel_str)
          raise BuildError, "Refusing to stage path outside app root: #{rel.inspect}"
        end

        path = File.expand_path(rel_str, src_root)
        dest = File.expand_path(rel_str, dst_root)
        unless path.start_with?(src_prefix) && dest.start_with?(dst_prefix)
          raise BuildError, "Refusing to stage path outside app root: #{rel.inspect}"
        end

        stat = begin
          File.stat(path)
        rescue SystemCallError
          return
        end
        return unless stat.file?

        ensure_dir(File.dirname(dest), created_dirs)
        FileCopy.copy_file(path, dest, stat)
      end
      private_class_method :stage_file_if_present

      def remove_if_present(path)
        File.lstat(path)
        FileUtils.rm_rf(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      end
      private_class_method :remove_if_present

      def mkdir_or_mkpath(path)
        Dir.mkdir(path)
      rescue Errno::ENOENT
        FileUtils.mkdir_p(path)
      end
      private_class_method :mkdir_or_mkpath

      def ensure_dir(dir, created_dirs)
        return if created_dirs[dir]

        begin
          Dir.mkdir(dir)
        rescue Errno::ENOENT
          parent = File.dirname(dir)
          raise if parent == dir

          ensure_dir(parent, created_dirs)
          begin
            Dir.mkdir(dir)
          rescue Errno::EEXIST
            raise unless File.directory?(dir)
          end
        rescue Errno::EEXIST
          raise unless File.directory?(dir)
        end
        created_dirs[dir] = true
      end
      private_class_method :ensure_dir

      def build_manifest_models(trace, explicit_models:, island_mode:, sync_windows: nil)
        discovered = trace.model_metadata.values.select { |meta| meta["syncable"] }
        by_name = discovered.to_h { |meta| [meta["name"], format_model_entry(meta)] }

        if !island_mode && explicit_models
          Array(explicit_models).each do |name|
            by_name[name] ||= format_model_entry(
              trace.model_metadata[name] || { "name" => name, "table" => ActiveSupport::Inflector.tableize(name) }
            )
          end
        end

        windows = sync_windows&.to_h { |name, spec| [name.to_s, format_sync_window(spec)] }
        by_name.keys.sort.map do |name|
          windows ? by_name[name].merge("sync_window" => windows[name]) : by_name[name]
        end
      end
      private_class_method :build_manifest_models

      def format_sync_window(spec)
        limit, partition_by = spec.to_h.transform_keys(&:to_s).values_at("limit", "partition_by")
        { "limit" => limit, "partition_by" => (partition_by.to_s unless partition_by.to_s.empty?) }
      end
      private_class_method :format_sync_window

      # One diagnostic for each synced model whose window the source does not tell.
      def unread_sync_windows(trace, manifest_models)
        manifest_models.filter_map do |entry|
          unread = trace.model_metadata.dig(entry["name"], "unread_sync_window")
          next unless unread

          {
            "level" => "error",
            "kind" => "sync_window",
            "file" => unread["file"],
            "line" => unread["line"],
            "message" => "#{entry["name"]}'s sync window cannot be read at #{unread["file"]}:#{unread["line"]}: " \
                         "`#{unread["source"]}`. Give it a positive integer, or a constant the same file sets to one, " \
                         "or build with bin/rails instant_record:compile, which asks the loaded app."
          }
        end
      end
      private_class_method :unread_sync_windows

      def format_model_entry(meta)
        {
          "name" => meta["name"],
          "table" => meta["table"],
          "file" => meta["file"],
          "sync_window" => meta["sync_window"],
          "sync_scope" => meta["sync_scope"],
          "sync_file" => meta["sync_file"] == true
        }
      end
      private_class_method :format_model_entry
    end
  end
end
