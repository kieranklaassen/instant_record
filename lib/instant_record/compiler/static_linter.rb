require "pathname"
require "prism"
require "set"
require_relative "ast_lowerer"
require_relative "runner"

module InstantRecord
  class Compiler
    # Fast pre-Spinel Prism static AOT / 32-bit linter.
    #
    # Catches the three silent/slow AOT failure classes before Roundhouse or
    # Spinel run (and in `instant_record:doctor`):
    #
    # 1. `integer_overflow`: integer literals and constant expressions exceeding
    #    signed 32-bit / 31-bit-magnitude range (-2_147_483_648..2_147_483_647),
    #    which raise RangeError under `-DSP_INT_OVERFLOW_MODE_RAISE`.
    # 2. `untyped_screen_hash`: untyped empty `{}` (or `Hash.new`) passed to
    #    `params:`, `args:`, or `props:` (or defaulted/assigned there) inside
    #    `InstantRecord::Native::Screen` subclasses / `app/screens/`.
    # 3. `server_only_constant`: references from shared / `browser_only` /
    #    `client_only` code to constants defined only inside `server_only`
    #    blocks (or server-only gem constants).
    class StaticLinter
      INT32_MAX = (1 << 31) - 1 #  2_147_483_647 (31 magnitude bits)
      INT32_MIN = -(1 << 31)    # -2_147_483_648
      INT32_RANGE = (INT32_MIN..INT32_MAX)

      SCREEN_HASH_KEYS = %i[params args props].freeze
      SCREEN_HASH_SETTERS = %i[link_params= args= props=].freeze
      SCREEN_HASH_IVARS = %i[@link_params @args @props].freeze

      BYTE_MULTIPLIERS = {
        kilobyte: 1024, kilobytes: 1024, kb: 1024,
        megabyte: 1024**2, megabytes: 1024**2, mb: 1024**2,
        gigabyte: 1024**3, gigabytes: 1024**3, gb: 1024**3,
        terabyte: 1024**4, terabytes: 1024**4, tb: 1024**4,
        petabyte: 1024**5, petabytes: 1024**5, pb: 1024**5
      }.freeze

      SERVER_ONLY_GEM_CONSTANTS = Set.new(%w[
        InstantRecord::Engine
        InstantRecord::Files
        InstantRecord::FileStore
        InstantRecord::MutationApplier
        InstantRecord::AppliedMutation
        InstantRecord::SyncScope
        InstantRecord::Inertia::Renderer
        InstantRecord::CompiledSite
        InstantRecord::Compiler
      ]).freeze

      SERVER_ONLY = "server_only".b.freeze
      BEGIN_COMMENT = "=begin".b.freeze
      SCREEN_B = "Screen".b.freeze
      HASH_B = "Hash".b.freeze
      LBRACE_B = "{".b.freeze
      LSHIFT_B = "<<".b.freeze
      NUL_B = "\0".b.freeze
      # The lines that can hold a magic comment.
      MAGIC_COMMENTS_RE = /\A(?:\xEF\xBB\xBF)?(?:[ \t\r\f\v]*#[^\n]*+\n?){0,2}/n
      CODING_RE = /coding[ \t\r\f\v]*[:=][ \t\r\f\v]*["']?([A-Za-z0-9_\-]*)/in
      ASCII_COMPAT_ENC_RE = /\A(?:utf-?8|us-?ascii|ascii|ascii-?8bit|binary|iso-?8859-\d+|latin\d*|windows-?125\d)\z/i
      HEREDOC_START_RE = /<<[~\-'"`A-Za-z0-9_\x80-\xFF\\]/n

      # Sound byte-level prefilter regexes (ASCII-8BIT /n) used only on verified
      # ASCII-compatible source files without `=begin` block comments.
      HWS = "(?:[ \\t\\r\\f\\v]|\\\\\\r?\\n)*"
      WS_CMT = "(?:[ \\t\\r\\n\\f\\v\\\\]|#[^\\n]*\\n)*"

      # Binary integer operators: those that can overflow in one step, and those
      # that take large operands or many steps. What follows must be able to be
      # an operand, and int_operand_before? checks what precedes.
      INT_RHS = "(?=#{WS_CMT}(?:[0-9(+\\-~A-Z\\x80-\\xFF]|::))"
      FAST_GROWTH_RE = Regexp.new("(?:\\*\\*?|<<)#{INT_RHS}", Regexp::NOENCODING)
      SLOW_GROWTH_RE = Regexp.new("[+\\-^|&]#{INT_RHS}", Regexp::NOENCODING)
      INT_ASSIGN_RE = Regexp.new("=(?!~)(?=#{WS_CMT}[0-9(+\\-~])", Regexp::NOENCODING)
      INT_LHS_RE = /(?:(?:[0-9)@~]|(?<![A-Za-z0-9_\x80-\xFF])(?:[A-Z\x80-\xFF]|0[xX])[A-Za-z0-9_\x80-\xFF]*)[ \t\r\f\v]*|\n[ \t\r\f\v]*(?=[&.:]))(?:(?:&?\.|::)[ \t\r\f\v]*)?\z/n
      # Stops at every operator, so that a long line is not read once for each.
      BEFORE_INT_LHS_RE = /[^A-Za-z0-9_\x80-\xFF \t\r\f\v.&:]|&(?!\.)/n
      CODE_LINE_RE = /^[ \t\r\f\v]*[^#\s]/n
      # Ends in a call dot or a backslash, or may before a comment.
      UNFINISHED_LINE_RE = /(?:\.|::|\\)[ \t\r\f\v]*\z|(?:\.|::).*#|#.*(?:\.|::)/n
      DIGIT_RE = /[0-9]/n
      BIG_LIT_RE = /(?:[0-9](?:_?[0-9]){9,}|0[xX][0-9a-fA-F](?:_?[0-9a-fA-F]){7,}|0[oO0-7](?:_?[0-7]){9,}|0[bB][01](?:_?[01]){30,})/n
      MED_LIT_RE = /(?:[1-9](?:_?[0-9]){4,}|0[xX][0_]*[1-9a-fA-F](?:_?[0-9a-fA-F]){3,}|0[oO]?[0_]*[1-7](?:_?[0-7]){5,}|0[bB][0_]*1(?:_?[01]){14,})/n
      BYTE_MULT_WORD_RE = /\b(?:(?:kilo|mega|giga|tera|peta)bytes?|[kmgtp]b)\b/n
      BYTE_MULT_RE = /(?:\.|::)(?:[ \t\r\n\f\v\\]|#[^\n]*\n)*(?:(?:kilo|mega|giga|tera|peta)bytes?|[kmgtp]b)(?![A-Za-z0-9_\x80-\xFF])/n
      BEGIN_COMMENT_RE = /(?:\A(?:\xEF\xBB\xBF)?|\n)=begin(?:[ \t\r\f\v\n]|\z)/n
      SCREEN_INHERIT_RE = Regexp.new("<#{WS_CMT}(?:::#{WS_CMT})?(?:InstantRecord#{WS_CMT}::#{WS_CMT})?(?:Native#{WS_CMT}::#{WS_CMT})?Screen(?![A-Za-z0-9_\\x80-\\xFF])", Regexp::NOENCODING)
      EMPTY_HASH_LIT_RE = /\{(?:[ \t\r\n\f\v\\]|#[^\n]*\n)*\}|\bHash(?:[ \t\r\n\f\v\\]|#[^\n]*\n)*(?:&?\.|::)(?:[ \t\r\n\f\v\\]|#[^\n]*\n)*new(?![A-Za-z0-9_\x80-\xFF])/n
      SERVER_ONLY_BLOCK_RE = /(?<![A-Za-z0-9_\x80-\xFF])server_only(?:[ \t\r\f\v]|\\\r?\n)*(?:\{|do(?![A-Za-z0-9_\x80-\xFF])|\((?=[ \t\r\n\f\v#)=\\]))/n
      ANY_CONST_DEF_RE = /(?<![A-Za-z0-9_\x80-\xFF])(?:(?:class|module)(?![A-Za-z0-9_\x80-\xFF])|[A-Z\x80-\xFF][A-Za-z0-9_\x80-\xFF]*(?:[ \t\r\f\v]|\\\r?\n)*(?:(?:\|\||&&|[+\-*\/%&|^]|<<|>>|\*\*)=|=(?![=>~])))/n

      # Operations that can produce an overflowing Integer from non-overflowing
      # 32-bit signed operands. Other ops (+@, ~, %, &, |, ^, >>) are still
      # evaluated inside eval_const_int when nested inside an outer expression.
      OVERFLOW_OPS = {
        :-@ => true, :+ => true, :- => true, :* => true,
        :/ => true, :** => true, :<< => true
      }.merge(BYTE_MULTIPLIERS.transform_values { true }).freeze

      HASH_MUTATION_OPS = %i[[]= store merge! update].freeze
      SCREEN_SUPERCLASSES = %w[InstantRecord::Native::Screen Native::Screen Screen].freeze

      private_constant :SERVER_ONLY, :BEGIN_COMMENT, :SCREEN_B, :HASH_B, :LBRACE_B, :LSHIFT_B, :NUL_B,
                       :MAGIC_COMMENTS_RE, :CODING_RE, :ASCII_COMPAT_ENC_RE, :HEREDOC_START_RE,
                       :HWS, :WS_CMT,
                       :INT_RHS, :FAST_GROWTH_RE, :SLOW_GROWTH_RE, :INT_ASSIGN_RE, :INT_LHS_RE,
                       :BEFORE_INT_LHS_RE, :CODE_LINE_RE, :UNFINISHED_LINE_RE,
                       :DIGIT_RE, :BIG_LIT_RE, :MED_LIT_RE, :BYTE_MULT_WORD_RE, :BYTE_MULT_RE,
                       :BEGIN_COMMENT_RE, :SCREEN_INHERIT_RE, :EMPTY_HASH_LIT_RE,
                       :SERVER_ONLY_BLOCK_RE, :ANY_CONST_DEF_RE,
                       :OVERFLOW_OPS, :HASH_MUTATION_OPS, :SCREEN_SUPERCLASSES

      NON_COMPILED_PREFIXES = %w[
        db/
        test/
        spec/
        tmp/
        vendor/
        node_modules/
        lib/tasks/
        lib/generators/
      ].freeze

      NON_COMPILED_FILES = Set.new(%w[
        Gemfile
        Rakefile
      ]).freeze

      # Where compiled code lives in a Rails app.
      RAILS_FOLDERS = %w[app/models app/controllers app/helpers app/screens config/routes].freeze
      RAILS_FILES = %w[config/application.rb config/routes.rb config/importmap.rb].freeze
      private_constant :RAILS_FOLDERS, :RAILS_FILES

      Diagnostic = Struct.new(:rule, :file, :line, :column, :message, keyword_init: true) do
        def to_s
          "#{file}:#{line}:#{column} [#{rule}] #{message}"
        end
      end

      Result = Struct.new(:files_checked, :diagnostics, keyword_init: true) do
        def ok? = diagnostics.empty?

        def to_s
          return "Static AOT lint passed (#{files_checked} files checked)." if ok?

          lines = ["Static AOT lint failed with #{diagnostics.size} issue(s) across #{files_checked} files:"]
          diagnostics.each { |d| lines << "  #{d}" }
          lines.join("\n")
        end
      end

      # Per-run lazy source & parse cache for a single file.
      class SourceEntry
        attr_reader :path, :rel, :bytes, :ascii_compat

        def initialize(path, rel, bytes, ascii_compat)
          @path = path
          @rel = rel
          @bytes = bytes
          @ascii_compat = ascii_compat
          @parsed = nil
        end

        def parsed
          @parsed ||= Prism.parse(@bytes)
        end
      end
      private_constant :SourceEntry

      # Which of these constants the bytes of a file can name or define.
      class NameFilter
        def initialize(names)
          @names = names.map { |name| name.split("::").map(&:b).uniq }
          @words = names.map { |name| Regexp.escape(name.rpartition("::").last.b) }.uniq.join("|")
          @words_re = Regexp.new(@words, Regexp::NOENCODING)
        end

        # A file that names a constant spells each segment of its name.
        def spelled_in?(bytes)
          @words_re.match?(bytes) && @names.any? { |segments| segments.all? { |segment| bytes.include?(segment) } }
        end

        def defined_in?(bytes)
          @def_re ||= Regexp.new(
            "(?<![A-Za-z0-9_\\x80-\\xFF])(?:(?:class|module)(?![A-Za-z0-9_\\x80-\\xFF])#{WS_CMT}(?:::#{WS_CMT})?(?:[A-Z\\x80-\\xFF][A-Za-z0-9_\\x80-\\xFF]*#{WS_CMT}::#{WS_CMT})*(?:#{@words})(?![A-Za-z0-9_\\x80-\\xFF])|(?:#{@words})(?![A-Za-z0-9_\\x80-\\xFF])#{HWS}(?:(?:\\|\\||&&|[+\\-*\\/%&|^]|<<|>>|\\*\\*)=|=(?![=>~])))",
            Regexp::NOENCODING
          )
          @def_re.match?(bytes)
        end
      end
      private_constant :NameFilter

      def self.lint(root, staged: false, server_only_constants: nil, exclude: [], only_files: nil)
        new(root: root, staged: staged, server_only_constants: server_only_constants, exclude: exclude, only_files: only_files).run
      end

      def self.check!(root, staged: true, server_only_constants: nil, exclude: [], only_files: nil)
        result = lint(root, staged: staged, server_only_constants: server_only_constants, exclude: exclude, only_files: only_files)
        raise BuildError, result.to_s unless result.ok?

        result
      end

      # Collects constants defined strictly inside `server_only` blocks across a
      # directory tree before AstLowerer strips those blocks.
      def self.collect_server_only_constants(root, staged: true, exclude: [], only_files: nil)
        linter = new(root: root, staged: staged, exclude: exclude, only_files: only_files)
        files = linter.discover_files
        linter.scan_constant_definitions(files)
      end

      # Collects server-only constants directly from pre-loaded `[rel, source]`
      # pairs (in sorted relative-path order) without re-walking or re-reading disk.
      def self.collect_server_only_constants_from_sources(sources)
        linter = new(root: ".", staged: true)
        linter.scan_constant_definitions_from_sources(sources)
      end

      def initialize(root:, staged: false, server_only_constants: nil, exclude: [], only_files: nil)
        @root = File.expand_path(root.to_s)
        @root_prefix = @root == "/" ? "/" : "#{@root}/"
        @staged = staged
        @precollected_server_only = server_only_constants
        @exclude = Array(exclude).map { |entry| entry.to_s.sub(%r{\A/+}, "").sub(%r{/+\z}, "") }
        @only_files = only_files ? Set.new(Array(only_files).map { |entry| entry.to_s.sub(%r{\A/+}, "") }) : nil
      end

      def run
        files = discover_files
        entries = load_entries(files)

        server_only_defs = @precollected_server_only || collect_server_only_defs(entries)
        client_defs = collect_client_defs(entries, server_only_defs.keys + SERVER_ONLY_GEM_CONSTANTS.to_a)

        # Constant name => where it is defined, nil for a gem constant.
        server_only = {}
        server_only_defs.each do |name, loc|
          server_only[name] = loc unless client_defs.include?(name)
        end
        SERVER_ONLY_GEM_CONSTANTS.each do |name|
          server_only[name] ||= nil unless client_defs.include?(name)
        end

        so_leaf_syms = server_only.to_h { |name, _| [name.split("::").last.to_sym, true] }
        so_names = NameFilter.new(server_only.keys)

        diagnostics = []
        visitor = LintVisitor.new(diagnostics, server_only, so_leaf_syms)

        entries.each do |entry|
          rel = entry.rel
          in_screen_path = rel.start_with?("app/screens/") ||
                           rel == "lib/instant_record/native/screen.rb" ||
                           rel == "lib/instant_record/native/widget_kit.rb" ||
                           rel == "lib/instant_record/native/node.rb"

          need_int = may_overflow_int?(entry)
          need_screen = may_have_untyped_screen_hash?(entry, in_screen_path)
          need_so = may_ref_server_only?(entry, so_names)
          next unless need_int || need_screen || need_so

          parsed = entry.parsed
          next unless parsed.success?

          visitor.lint_file(
            rel,
            parsed.value,
            in_screen_path: in_screen_path,
            need_int: need_int,
            need_screen: need_screen,
            need_so: need_so
          )
        end

        diagnostics.sort_by! { |d| [d.file, d.line, d.column, d.rule.to_s] } if diagnostics.length > 1
        Result.new(files_checked: entries.size, diagnostics: diagnostics)
      end

      def discover_files
        return [] unless File.directory?(@root)

        candidates =
          if @only_files
            @only_files
          elsif !@staged && rails_layout?
            # Raw Rails app root (used by `instant_record:doctor`): scan only
            # what enters compilation.
            rails_files
          else
            # Staged tree or standalone fixture directory.
            Dir.glob("**/*.rb", base: @root).reject { |rel| excluded_staged?(rel) }
          end

        filtered = @exclude.empty? ? candidates.to_a : candidates.reject { |rel| excluded_custom?(rel) }
        filtered.sort!
        paths = filtered.map { |rel| "#{@root_prefix}#{rel}" }
        @only_files ? paths.select { |path| File.file?(path) } : paths
      end

      def scan_constant_definitions(files)
        scan_constant_definitions_entries(load_entries(files))
      end

      def scan_constant_definitions_from_sources(sources)
        entries = sources.map do |rel, raw|
          bytes = raw.encoding == Encoding::BINARY ? raw : raw.b
          SourceEntry.new(rel, rel, bytes, ascii_compatible_source?(bytes))
        end
        scan_constant_definitions_entries(entries)
      end

      private

      def scan_constant_definitions_entries(entries)
        server_only_defs = collect_server_only_defs(entries)
        return server_only_defs if server_only_defs.empty?

        client_defs = collect_client_defs(entries, server_only_defs.keys)
        server_only_defs.reject { |name, _| client_defs.include?(name) }
      end

      def load_entries(files)
        files.map do |path|
          bytes = File.binread(path)
          SourceEntry.new(path, relative_path(path), bytes, ascii_compatible_source?(bytes))
        end
      end

      def ascii_compatible_source?(bytes)
        return false if bytes.include?(NUL_B)

        bytes[MAGIC_COMMENTS_RE].scan(CODING_RE).all? { |(name)| ASCII_COMPAT_ENC_RE.match?(name) }
      end

      def rails_layout?
        RAILS_FOLDERS.any? { |dir| File.directory?(File.join(@root, dir)) } ||
          RAILS_FILES.any? { |file| File.file?(File.join(@root, file)) }
      end

      def rails_files
        in_folders = RAILS_FOLDERS.flat_map do |folder|
          Dir.glob("**/*.rb", base: File.join(@root, folder)).map { |rel| "#{folder}/#{rel}" }
        end
        in_folders + RAILS_FILES.select { |file| File.file?(File.join(@root, file)) }
      end

      def relative_path(path)
        if path.start_with?(@root_prefix)
          rel = path.byteslice(@root_prefix.bytesize, path.bytesize - @root_prefix.bytesize)
          unless rel.start_with?("./", "../") || rel.include?("/./") || rel.include?("/../") || rel.include?("//") || rel == "." || rel == ".."
            return rel
          end
        end
        Pathname(path).relative_path_from(Pathname(@root)).to_s
      end

      def excluded_staged?(rel)
        return true if NON_COMPILED_FILES.include?(rel)

        NON_COMPILED_PREFIXES.any? { |prefix| rel.start_with?(prefix) }
      end

      def excluded_custom?(rel)
        @exclude.any? { |entry| rel == entry || rel.start_with?("#{entry}/") }
      end

      # --- Sound prefilters ---

      def has_begin_comment?(bytes)
        bytes.include?(BEGIN_COMMENT) && BEGIN_COMMENT_RE.match?(bytes)
      end

      def has_heredoc?(bytes)
        bytes.include?(LSHIFT_B) && HEREDOC_START_RE.match?(bytes)
      end

      def may_define_server_only_const?(entry)
        return true unless entry.ascii_compat

        bytes = entry.bytes
        return false unless bytes.include?(SERVER_ONLY)
        return true if has_begin_comment?(bytes) || has_heredoc?(bytes)

        m = SERVER_ONLY_BLOCK_RE.match(bytes)
        return false unless m

        ANY_CONST_DEF_RE.match?(bytes, m.end(0))
      end

      def may_define_any_const?(entry, names)
        return true unless entry.ascii_compat

        bytes = entry.bytes
        return false unless names.spelled_in?(bytes)
        return true if has_begin_comment?(bytes) || has_heredoc?(bytes)

        names.defined_in?(bytes)
      end

      def may_overflow_int?(entry)
        return true unless entry.ascii_compat

        bytes = entry.bytes
        return false unless DIGIT_RE.match?(bytes)
        return true if bytes.bytesize >= 200_000
        return true if has_begin_comment?(bytes) || has_heredoc?(bytes)
        return true if BIG_LIT_RE.match?(bytes)
        return true if BYTE_MULT_WORD_RE.match?(bytes) && BYTE_MULT_RE.match?(bytes)
        return true if int_ops(bytes, FAST_GROWTH_RE, limit: 1) == 1

        # Without `*`, `**`, `<<`, byte multipliers, or `BIG_LIT_RE`, each binary
        # `+`/`-`/`|`/`^`/`&` at most doubles the maximum reachable magnitude even
        # across constant chains (including `-~x == x + 1` bit-extension chains).
        # When every literal is `< 2^15` (no `MED_LIT_RE`) and `bytesize < 200_000`,
        # <= 13 such binary ops cannot exceed `(32_767 + 200_000) * 2^13 < 2^31 - 1`.
        ops = int_ops(bytes, SLOW_GROWTH_RE, limit: 14)
        return false if ops == 0

        # Only constants can carry a value from one step to the next.
        MED_LIT_RE.match?(bytes) || (ops == 14 && int_ops(bytes, INT_ASSIGN_RE, limit: 1) == 1)
      end

      def int_ops(bytes, operator_re, limit:)
        ops = 0
        pos = 0
        while ops < limit && (pos = bytes.byteindex(operator_re, pos))
          ops += 1 if int_operand_before?(bytes, pos)
          pos += 1
        end
        ops
      end

      def int_operand_before?(bytes, pos)
        return false if pos == 0

        start = bytes.byterindex(BEFORE_INT_LHS_RE, pos - 1) || 0
        before = bytes.byteslice(start, pos - start)
        return true if INT_LHS_RE.match?(before)
        return false unless start > 0 && before.strip.empty?

        # The operator starts its line: the line of code before may go on here.
        return true if bytes.byteslice([start - 2, 0].max...start).match?(/\\\r?\z/n)

        line = bytes.byterindex(CODE_LINE_RE, start - 1)
        line && UNFINISHED_LINE_RE.match?(bytes.byteslice(line...bytes.byteindex("\n", line)))
      end

      def may_have_untyped_screen_hash?(entry, in_screen_path)
        return true unless entry.ascii_compat

        bytes = entry.bytes
        return false unless in_screen_path || bytes.include?(SCREEN_B)
        return false unless bytes.include?(LBRACE_B) || bytes.include?(HASH_B)
        return true if has_begin_comment?(bytes) || has_heredoc?(bytes)
        return false unless in_screen_path || SCREEN_INHERIT_RE.match?(bytes)

        EMPTY_HASH_LIT_RE.match?(bytes)
      end

      def may_ref_server_only?(entry, names)
        !entry.ascii_compat || names.spelled_in?(entry.bytes)
      end

      # --- Constant definitions ---

      def collect_server_only_defs(entries)
        defs = {}
        visitor = ServerOnlyDefVisitor.new(defs)

        entries.each do |entry|
          next unless may_define_server_only_const?(entry)

          parsed = entry.parsed
          next unless parsed.success?

          visitor.scan(entry.rel, parsed.value)
        end

        defs
      end

      def collect_client_defs(entries, names)
        defs = Set.new
        return defs if names.empty?

        remaining = Set.new(names)
        visitor = ClientDefVisitor.new(defs, remaining)
        filter = NameFilter.new(remaining)

        entries.each do |entry|
          next unless may_define_any_const?(entry, filter)

          parsed = entry.parsed
          next unless parsed.success?

          visitor.scan(parsed.value)
          next unless remaining.intersect?(defs)

          remaining.subtract(defs)
          break if remaining.empty?

          filter = NameFilter.new(remaining)
        end

        defs
      end

      # Shared helper methods mixed into AST visitors.
      module AstHelpers
        def server_only_call?(node)
          node.name == :server_only &&
            (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)) &&
            node.arguments.nil? &&
            node.block.is_a?(Prism::BlockNode)
        end

        # The innermost full constant name for a definition node.
        def defined_name(node, namespace)
          case node
          when Prism::ClassNode, Prism::ModuleNode
            name = AstLowerer.constant_name(node.constant_path)
          when Prism::ConstantWriteNode, Prism::ConstantOrWriteNode, Prism::ConstantAndWriteNode, Prism::ConstantOperatorWriteNode
            name = node.name.to_s
          when Prism::ConstantPathWriteNode, Prism::ConstantPathOrWriteNode, Prism::ConstantPathAndWriteNode, Prism::ConstantPathOperatorWriteNode
            name = AstLowerer.constant_name(node.target)
          end
          return unless name

          if name.start_with?("::")
            name.delete_prefix("::")
          elsif namespace.empty?
            name
          else
            "#{namespace.join('::')}::#{name}"
          end
        end
      end
      private_constant :AstHelpers

      # Shared Prism::Visitor base with leaf no-ops and direct container dispatch
      # so subclasses override only rule-specific hooks without duplicating AST
      # traversal tables.
      class FastVisitor < Prism::Visitor
        include AstHelpers

        # Leaf no-ops
        def visit_string_node(_); end
        def visit_symbol_node(_); end
        def visit_float_node(_); end
        def visit_true_node(_); end
        def visit_false_node(_); end
        def visit_nil_node(_); end
        def visit_self_node(_); end
        def visit_local_variable_read_node(_); end
        def visit_instance_variable_read_node(_); end
        def visit_class_variable_read_node(_); end
        def visit_global_variable_read_node(_); end
        def visit_required_parameter_node(_); end
        def visit_regular_expression_node(_); end

        # Container hot paths (avoid Prism::Visitor#each_child_node array allocation)
        def visit_program_node(node)
          node.statements.accept(self)
        end

        def visit_statements_node(node)
          node.body.each { |s| s.accept(self) }
        end

        def visit_arguments_node(node)
          node.arguments.each { |a| a.accept(self) }
        end

        def visit_assoc_node(node)
          node.key.accept(self)
          node.value.accept(self)
        end

        def visit_keyword_hash_node(node)
          node.elements.each { |e| e.accept(self) }
        end
        alias visit_hash_node visit_keyword_hash_node
        alias visit_array_node visit_keyword_hash_node

        def visit_local_variable_write_node(node)
          node.value.accept(self)
        end
        alias visit_instance_variable_write_node visit_local_variable_write_node
        alias visit_optional_parameter_node visit_local_variable_write_node
        alias visit_optional_keyword_parameter_node visit_local_variable_write_node

        def visit_interpolated_string_node(node)
          node.parts.each { |p| p.accept(self) }
        end

        def visit_embedded_statements_node(node)
          node.statements&.accept(self)
        end
        alias visit_else_node visit_embedded_statements_node
        alias visit_ensure_node visit_embedded_statements_node

        def visit_parentheses_node(node)
          node.body&.accept(self)
        end

        def visit_return_node(node)
          node.arguments&.accept(self)
        end

        def visit_and_node(node)
          node.left.accept(self)
          node.right.accept(self)
        end
        alias visit_or_node visit_and_node

        def visit_begin_node(node)
          node.statements&.accept(self)
          node.rescue_clause&.accept(self)
          node.else_clause&.accept(self)
          node.ensure_clause&.accept(self)
        end

        def visit_rescue_node(node)
          node.exceptions.each { |e| e.accept(self) }
          node.reference&.accept(self)
          node.statements&.accept(self)
          node.subsequent&.accept(self)
        end

        def visit_block_node(node)
          node.parameters&.accept(self)
          node.body&.accept(self)
        end

        def visit_call_node(node)
          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        def visit_if_node(node)
          node.predicate.accept(self)
          node.statements&.accept(self)
          node.subsequent&.accept(self)
        end

        def visit_unless_node(node)
          node.predicate.accept(self)
          node.statements&.accept(self)
          node.else_clause&.accept(self)
        end

        def visit_block_parameters_node(node)
          node.parameters&.accept(self)
        end

        def visit_parameters_node(node)
          node.optionals.each { |o| o.accept(self) }
          node.keywords.each { |k| k.accept(self) }
        end
      end
      private_constant :FastVisitor

      # Shared constant-definition scanner. Subclasses set @namespace and record.
      class DefVisitor < FastVisitor
        def visit_integer_node(_); end
        def visit_constant_read_node(_); end

        def visit_class_node(node)
          name = defined_name(node, @namespace)
          record(name, node) if name
          outer = @namespace
          @namespace = name.split("::") if name
          node.body&.accept(self)
          @namespace = outer
        end
        alias visit_module_node visit_class_node

        def visit_constant_write_node(node)
          name = defined_name(node, @namespace)
          record(name, node) if name
          visit_child_nodes(node)
        end
        alias visit_constant_or_write_node visit_constant_write_node
        alias visit_constant_and_write_node visit_constant_write_node
        alias visit_constant_operator_write_node visit_constant_write_node
        alias visit_constant_path_write_node visit_constant_write_node
        alias visit_constant_path_or_write_node visit_constant_write_node
        alias visit_constant_path_and_write_node visit_constant_write_node
        alias visit_constant_path_operator_write_node visit_constant_write_node
      end
      private_constant :DefVisitor

      # Collects constant definitions inside `server_only` blocks.
      class ServerOnlyDefVisitor < DefVisitor
        def initialize(defs)
          @defs = defs
        end

        def scan(rel, root)
          @rel = rel
          @namespace = []
          @in_server_only = false
          root.accept(self)
        end

        def visit_call_node(node)
          if server_only_call?(node)
            outer = @in_server_only
            @in_server_only = true
            node.block.body&.accept(self)
            @in_server_only = outer
            return
          end

          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        private

        def record(name, node)
          @defs[name] ||= "#{@rel}:#{node.location.start_line}" if @in_server_only
        end
      end
      private_constant :ServerOnlyDefVisitor

      # Collects client-side definitions of the target constants.
      class ClientDefVisitor < DefVisitor
        def initialize(defs, target_set)
          @defs = defs
          @target_set = target_set
        end

        def scan(root)
          @namespace = []
          root.accept(self)
        end

        def visit_call_node(node)
          return if server_only_call?(node)

          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        private

        def record(name, _node)
          @defs.add(name) if @target_set.include?(name)
        end
      end
      private_constant :ClientDefVisitor

      # Allocation-minimized Prism::Visitor that checks only the rules active for each file.
      class LintVisitor < FastVisitor
        def initialize(diagnostics, server_only, server_only_leaf_syms)
          @diagnostics = diagnostics
          @server_only = server_only
          @server_only_leaf_syms = server_only_leaf_syms
        end

        def lint_file(rel, root, in_screen_path:, need_int:, need_screen:, need_so:)
          @rel = rel
          @namespace = []
          @namespace_so_hit = nil
          @in_screen = in_screen_path && need_screen
          @need_int = need_int
          @need_screen = need_screen
          @need_so = need_so
          @track_namespace = need_int || need_so
          @const_ints = {}
          @empty_hash_helpers = nil
          @empty_hash_locals = nil
          @reported_int_nodes = nil
          root.accept(self)
        end

        def visit_defined_node(_); end

        # Semantic rule visitors
        def visit_call_node(node)
          return if server_only_call?(node)

          if @need_int && OVERFLOW_OPS[node.name] && node.block.nil? && int_receiver_candidate?(node.receiver)
            check_int_call(node)
          end
          check_screen_call(node) if @in_screen

          # Not super: a frame less per call, so a longer chain can be read.
          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.accept(self)
        end

        def visit_integer_node(node)
          return unless @need_int

          val = node.value
          return if int32?(val)
          return if @reported_int_nodes&.include?(node)

          (@reported_int_nodes ||= Set.new.compare_by_identity).add(node)
          report_int_overflow(node, val)
        end

        def visit_if_node(node)
          case browser_predicate(node.predicate)
          when true then node.statements&.accept(self)
          when false then node.subsequent&.accept(self)
          else
            node.predicate.accept(self)
            node.statements&.accept(self)
            node.subsequent&.accept(self)
          end
        end

        def visit_unless_node(node)
          case browser_predicate(node.predicate)
          when true then node.else_clause&.accept(self)
          when false then node.statements&.accept(self)
          else super
          end
        end

        def visit_class_node(node)
          node.superclass&.accept(self)

          if @need_screen
            outer_screen = @in_screen
            outer_helpers = @empty_hash_helpers
            @in_screen ||= screen_superclass?(node.superclass)
            @empty_hash_helpers = @in_screen ? collect_empty_hash_helpers(node) : nil
            walk_namespace(node)
            @in_screen = outer_screen
            @empty_hash_helpers = outer_helpers
          else
            walk_namespace(node)
          end
        end

        def visit_module_node(node)
          walk_namespace(node)
        end

        def visit_def_node(node)
          if @in_screen
            outer_locals = @empty_hash_locals
            @empty_hash_locals = nil
            check_screen_def_params(node.parameters) if node.parameters
            node.parameters&.accept(self)
            node.body&.accept(self)
            @empty_hash_locals = outer_locals
          else
            node.parameters&.accept(self)
            node.body&.accept(self)
          end
        end

        def visit_local_variable_write_node(node)
          track_empty_hash_local(node) if @in_screen
          node.value.accept(self)
        end

        def visit_instance_variable_write_node(node)
          if @in_screen && SCREEN_HASH_IVARS.include?(node.name) && empty_hash_literal?(node.value)
            report_untyped_hash(node, "#{node.name} = {}")
          end
          node.value.accept(self)
        end

        def visit_constant_write_node(node)
          if @need_int
            value = eval_const_int(node.value)
            if int32?(value)
              name = defined_name(node, @namespace)
              @const_ints[name] = value if name
            end
          end
          node.value.accept(self)
        end

        def visit_constant_path_write_node(node)
          node.target.parent&.accept(self)
          node.value.accept(self)
        end
        alias visit_constant_path_or_write_node visit_constant_path_write_node
        alias visit_constant_path_and_write_node visit_constant_path_write_node
        alias visit_constant_path_operator_write_node visit_constant_path_write_node

        def visit_constant_path_node(node)
          if @need_so
            hit = false
            curr = node
            while curr.is_a?(Prism::ConstantPathNode)
              hit ||= @server_only_leaf_syms[curr.name]
              curr = curr.parent
            end
            if curr.is_a?(Prism::ConstantReadNode)
              hit ||= @server_only_leaf_syms[curr.name]
              check_server_only_const_ref(node) if hit || @namespace_so_hit
            elsif curr.nil?
              check_server_only_const_ref(node) if hit || @namespace_so_hit
            else
              node.parent.accept(self)
            end
          else
            node.parent.accept(self) unless static_constant_path?(node)
          end
        end

        def visit_constant_read_node(node)
          return unless @need_so
          return unless @namespace_so_hit || @server_only_leaf_syms[node.name]

          check_server_only_const_ref(node)
        end

        private

        def static_constant_path?(node)
          curr = node.parent
          while curr
            return true if curr.is_a?(Prism::ConstantReadNode)
            return false unless curr.is_a?(Prism::ConstantPathNode)

            curr = curr.parent
          end
          true
        end

        def walk_namespace(node)
          unless @track_namespace
            node.body&.accept(self)
            return
          end

          outer = @namespace
          outer_so_hit = @namespace_so_hit
          name = defined_name(node, outer)
          if name
            @namespace = name.split("::")
            @namespace_so_hit = @need_so ? (outer_so_hit || matching_server_only_constant(name)) : nil
          end
          node.body&.accept(self)
          @namespace = outer
          @namespace_so_hit = outer_so_hit
        end

        # true or false when the condition is `InstantRecord.browser?` or its
        # negation, nil for any other condition.
        def browser_predicate(node)
          case node
          when Prism::ParenthesesNode
            browser_predicate(only_statement(node))
          when Prism::CallNode
            return unless node.arguments.nil? && node.block.nil?

            case node.name
            when :browser?
              recv = AstLowerer.constant_name(node.receiver)
              true if recv == "InstantRecord" || recv == "::InstantRecord"
            when :!
              inner = browser_predicate(node.receiver)
              inner.nil? ? nil : !inner
            end
          end
        end

        def only_statement(node)
          statements = body_statements(node)
          statements.first if statements.length == 1
        end

        def body_statements(node)
          body = node.body
          body = body.statements if body.is_a?(Prism::BeginNode)
          body.is_a?(Prism::StatementsNode) ? body.body : []
        end

        # --- Rule 1: >31-bit integer literals & constant expressions ---

        def int_receiver_candidate?(node)
          case node
          when Prism::IntegerNode, Prism::CallNode, Prism::ParenthesesNode
            true
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            !@const_ints.empty?
          else
            false
          end
        end

        def check_int_call(node)
          return if @reported_int_nodes&.include?(node)

          args = node.arguments&.arguments
          return if args && args.length != 1

          lhs = eval_const_int(node.receiver)
          return unless int32?(lhs)

          if args
            rhs = eval_const_int(args[0])
            return unless int32?(rhs)

            value = eval_binary(node.name, lhs, rhs)
          else
            value = eval_unary(node.name, lhs)
          end

          return unless overflow?(value)

          mark_subtree_reported(node)
          report_int_overflow(node, value)
        end

        def report_int_overflow(node, value)
          detail = value == :overflow ? "exceeds 32-bit signed integer range" : "evaluates to #{value}, outside 32-bit signed integer range (#{INT32_MIN}..#{INT32_MAX})"
          add_diagnostic(
            rule: :integer_overflow,
            node: node,
            message: "Integer #{node.slice.inspect} #{detail}; compiled wasm32/Spinel builds raise RangeError on >31-bit values."
          )
        end

        def mark_subtree_reported(node)
          (@reported_int_nodes ||= Set.new.compare_by_identity).add(node)
          node.compact_child_nodes.each { |child| mark_subtree_reported(child) }
        end

        def int32?(value)
          value.is_a?(Integer) && INT32_RANGE.cover?(value)
        end

        def overflow?(value)
          !value.nil? && !int32?(value)
        end

        def eval_const_int(node)
          case node
          when Prism::IntegerNode
            node.value
          when Prism::ParenthesesNode
            eval_const_int(only_statement(node))
          when Prism::ConstantReadNode, Prism::ConstantPathNode
            return if @const_ints.empty?

            find_const_int(node)
          when Prism::CallNode
            return if node.block

            args_node = node.arguments
            if args_node.nil?
              lhs = eval_const_int(node.receiver)
              return :overflow if lhs == :overflow
              return unless lhs.is_a?(Integer)

              eval_unary(node.name, lhs)
            else
              args = args_node.arguments
              return if args.length != 1

              lhs = eval_const_int(node.receiver)
              rhs = eval_const_int(args[0])
              return :overflow if lhs == :overflow || rhs == :overflow
              return unless lhs.is_a?(Integer) && rhs.is_a?(Integer)

              eval_binary(node.name, lhs, rhs)
            end
          end
        end

        def find_const_int(node)
          name = AstLowerer.constant_name(node)
          lookup(name) { |full_name| @const_ints[full_name] } if name
        end

        # What the block gives for the innermost full name that a constant
        # written as `name` can have here.
        def lookup(name)
          return yield(name.delete_prefix("::")) if name.start_with?("::")

          @namespace.length.downto(1) do |depth|
            found = yield("#{@namespace.first(depth).join('::')}::#{name}")
            return found if found
          end
          yield(name)
        end

        def eval_unary(name, value)
          case name
          when :-@ then -value
          when :+@ then value
          when :~ then ~value
          else
            multiplier = BYTE_MULTIPLIERS[name]
            value * multiplier if multiplier
          end
        end

        def eval_binary(name, lhs, rhs)
          case name
          when :+ then lhs + rhs
          when :- then lhs - rhs
          when :* then lhs * rhs
          when :/ then lhs / rhs unless rhs == 0
          when :% then lhs % rhs unless rhs == 0
          when :& then lhs & rhs
          when :| then lhs | rhs
          when :^ then lhs ^ rhs
          when :**
            return if rhs < 0

            lhs.abs >= 2 && rhs >= 32 ? :overflow : lhs**rhs
          when :<<
            return if rhs < 0

            lhs != 0 && rhs >= 32 ? :overflow : lhs << rhs
          when :>> then lhs >> rhs unless rhs < 0
          end
        end

        # --- Rule 2: Untyped `{}` hashes in Native::Screen params:/args:/props: ---

        def screen_superclass?(superclass)
          return false unless superclass

          name = AstLowerer.constant_name(superclass)
          return false unless name

          SCREEN_SUPERCLASSES.include?(name.delete_prefix("::"))
        end

        def collect_empty_hash_helpers(class_node)
          helpers = nil
          body_statements(class_node).each do |stmt|
            next unless stmt.is_a?(Prism::DefNode) && stmt.receiver.nil? && stmt.parameters.nil?

            if empty_hash_literal?(only_statement(stmt))
              (helpers ||= Set.new).add(stmt.name)
            end
          end
          helpers
        end

        def track_empty_hash_local(write_node)
          if empty_hash_literal?(write_node.value)
            (@empty_hash_locals ||= Set.new).add(write_node.name)
          else
            @empty_hash_locals&.delete(write_node.name)
          end
        end

        def check_screen_def_params(params)
          params.optionals.each { |param| check_screen_default(param, "#{param.name} = {}") }
          params.keywords.each do |param|
            check_screen_default(param, "#{param.name}: {}") if param.is_a?(Prism::OptionalKeywordParameterNode)
          end
        end

        def check_screen_default(param, snippet)
          return unless SCREEN_HASH_KEYS.include?(param.name) && empty_hash_literal?(param.value)

          report_untyped_hash(param, snippet)
        end

        def check_screen_call(call_node)
          if @empty_hash_locals && HASH_MUTATION_OPS.include?(call_node.name) && call_node.receiver.is_a?(Prism::LocalVariableReadNode)
            @empty_hash_locals.delete(call_node.receiver.name)
          end

          args_node = call_node.arguments
          return unless args_node

          args = args_node.arguments
          if SCREEN_HASH_SETTERS.include?(call_node.name)
            report_untyped_hash(args[0], "#{call_node.name} {}") if untyped_hash_expr?(args[0])
            return
          end

          args.each do |arg|
            next unless arg.is_a?(Prism::KeywordHashNode)

            arg.elements.each do |assoc|
              next unless assoc.is_a?(Prism::AssocNode) && assoc.key.is_a?(Prism::SymbolNode)

              key = assoc.key.unescaped.to_sym
              if SCREEN_HASH_KEYS.include?(key) && untyped_hash_expr?(assoc.value)
                report_untyped_hash(assoc.value, "#{key}: #{assoc.value.slice}")
              end
            end
          end
        end

        def empty_hash_literal?(node)
          case node
          when Prism::HashNode
            node.elements.empty?
          when Prism::CallNode
            node.name == :new &&
              node.arguments.nil? &&
              node.block.nil? &&
              ((recv = AstLowerer.constant_name(node.receiver)) == "Hash" || recv == "::Hash")
          when Prism::ParenthesesNode
            empty_hash_literal?(only_statement(node))
          else
            false
          end
        end

        def untyped_hash_expr?(node)
          return true if empty_hash_literal?(node)

          case node
          when Prism::LocalVariableReadNode
            @empty_hash_locals&.include?(node.name)
          when Prism::CallNode
            node.receiver.nil? && node.arguments.nil? && node.block.nil? &&
              @empty_hash_helpers&.include?(node.name)
          when Prism::IfNode
            untyped_hash_expr?(node.statements) || untyped_hash_expr?(node.subsequent)
          when Prism::UnlessNode
            untyped_hash_expr?(node.statements) || untyped_hash_expr?(node.else_clause)
          when Prism::ElseNode
            untyped_hash_expr?(node.statements)
          when Prism::StatementsNode
            untyped_hash_expr?(node.body.last)
          when Prism::ParenthesesNode
            untyped_hash_expr?(only_statement(node))
          else
            false
          end
        end

        def report_untyped_hash(node, snippet)
          add_diagnostic(
            rule: :untyped_screen_hash,
            node: node,
            message: "Untyped empty hash in Native::Screen (#{snippet}); use InstantRecord::Native::Node.strings so Spinel types it as Hash[String, String]."
          )
        end

        # --- Rule 3: server_only constant references from shared code ---

        def check_server_only_const_ref(node)
          name = AstLowerer.constant_name(node)
          return unless name

          matched = lookup(name) { |full_name| matching_server_only_constant(full_name) }
          return unless matched

          defined_at = @server_only[matched]
          origin = defined_at ? " (defined inside server_only at #{defined_at})" : " (server-only gem constant)"
          add_diagnostic(
            rule: :server_only_constant,
            node: node,
            message: "Shared/client code references server_only constant `#{matched}`#{origin}; wrap in `server_only` or define a client counterpart."
          )
        end

        # The name itself or the closest namespace around it that is server_only:
        # `ServerOnlyClass::SUB` matches `ServerOnlyClass`.
        def matching_server_only_constant(full_name)
          until @server_only.key?(full_name)
            idx = full_name.rindex("::")
            return unless idx

            full_name = full_name.byteslice(0, idx)
          end
          full_name
        end

        def add_diagnostic(rule:, node:, message:)
          loc = node.location
          @diagnostics << Diagnostic.new(
            rule: rule,
            file: @rel,
            line: loc.start_line,
            column: loc.start_column + 1,
            message: message
          )
        end
      end
      private_constant :LintVisitor
    end
  end
end
