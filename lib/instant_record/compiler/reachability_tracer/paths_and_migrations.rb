module InstantRecord
  class Compiler
    class ReachabilityTracer
      private

      def filter_migrations
        dirs = Array(@migration_paths || [File.join(@source_root, "db/migrate")])
        all_files = dirs.flat_map do |dir|
          next [] unless File.directory?(dir)

          Dir.glob("[0-9]*_*.rb", base: dir).map { |name| File.join(dir, name) }
        end.uniq.sort_by { |file| File.basename(file).to_i }

        return [all_files, all_files.map { |f| manifest_migration_label(f) }] unless @island_mode

        reachable_tables = FRAMEWORK_TABLES.to_set.merge(@model_metadata.each_value.filter_map { |meta| meta["table"] })
        table_pattern = word_bounded_union(reachable_tables.to_a) if reachable_tables.none?(&:empty?)

        explicit = @overrides[:include]["migrations"]
        matched_explicit = []

        kept = all_files.select do |file|
          basename = File.basename(file)
          names = [basename.to_i.to_s, basename, manifest_migration_label(file)]
          hit = explicit.find { |item| names.include?(item) || basename.start_with?("#{item}_") }
          hit ? matched_explicit << hit : migration_touches_tables?(file, reachable_tables, table_pattern)
        end

        (explicit - matched_explicit).each do |missing|
          @errors << "Explicit include.migrations entry #{missing.inspect} did not match any migration file."
        end

        [kept, kept.map { |f| manifest_migration_label(f) }]
      end

      def migration_touches_tables?(file, reachable_tables, table_pattern)
        source = read_source(file)
        if table_pattern && ascii_compatible_source?(source) && !source.include?("\\") &&
            !UNDERSCORE_PERCENT_LIT_RE.match?(source) && !table_pattern.match?(source)
          return false
        end

        find_in_source(source, MigrationTableVisitor.new(reachable_tables))
      end

      # Never leak host build-machine paths into public instant_record.manifest.json.
      def manifest_migration_label(file)
        if file.start_with?(@source_root_prefix)
          file.delete_prefix(@source_root_prefix)
        else
          "db/migrate/#{File.basename(file)}"
        end
      end

      def sanitize_relative_path(entry)
        raw = entry.to_s.delete_prefix("/")
        return nil if raw.empty?

        expanded = File.expand_path(raw, @source_root)
        return nil unless expanded.start_with?(@source_root_prefix)

        expanded.delete_prefix(@source_root_prefix)
      end

      def safe_source_file?(rel)
        @safe_source_files.fetch(rel) { @safe_source_files[rel] = inside_source_root?(rel) }
      end

      def inside_source_root?(rel)
        expanded = File.expand_path(rel, @source_root)
        return false unless expanded.start_with?(@source_root_prefix)
        return false unless File.file?(expanded)

        @source_root_realpath_prefix ||= "#{File.realpath(@source_root)}#{File::SEPARATOR}"
        File.realpath(expanded).start_with?(@source_root_realpath_prefix)
      end

      # A file's bytes, taken as UTF-8.
      def read_source(path)
        File.binread(path).force_encoding(Encoding::UTF_8)
      end

      def ascii_compatible_source?(source)
        source.valid_encoding? && !ENCODING_PRAGMA_RE.match?(source)
      end

      def word_bounded_union(names)
        if names.all? { |name| ASCII_IDENT_RE.match?(name) }
          /(?<![A-Za-z0-9_])(?:#{Regexp.union(names)})(?![A-Za-z0-9_])/
        else
          Regexp.union(names)
        end
      end

      def glob_rel(pattern)
        Dir.glob(pattern, base: @source_root).sort
      end

      def const_from_rel(rel, prefix)
        stem = rel.delete_prefix(prefix).delete_suffix(".rb")
        if @acronyms_empty && LOWERCASE_REL_RE.match?(stem)
          parts = stem.split("/", -1)
          parts.map! { |part| part.split("_").each(&:capitalize!).join }
        else
          parts = stem.split("/")
          parts.map! { |part| ActiveSupport::Inflector.camelize(part) }
        end
        parts.join("::")
      end
    end
  end
end
