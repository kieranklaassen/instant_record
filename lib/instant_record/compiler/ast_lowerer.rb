require "prism"
require_relative "fast_visitor"
require_relative "runner"

module InstantRecord
  class Compiler
    # Prism AST lowering pass for ahead-of-time compilation. Replaces fragile
    # indentation regexes and literal string patches with syntax-aware byte-range
    # rewrites:
    #
    # - Strips `server_only` blocks and unwraps `browser_only` / `client_only`
    #   blocks (both `do ... end` and `{ ... }`, including nested blocks).
    # - Folds compile-time `InstantRecord.browser?` checks, boolean combinations,
    #   ternaries, and `if`/`unless`/`elsif` branches (statement & modifier forms).
    # - Rewrites `include InstantRecord::Syncable` -> `include Syncable` in models.
    # - Unnests `module InstantRecord; module Syncable ... end; end` cleanly via AST.
    class AstLowerer
      Edit = Struct.new(:start_offset, :end_offset, :replacement, keyword_init: true)

      # Byte-level token boundary regexes (ASCII-8BIT /n) used only after fast
      # String#include? checks match. Every byte class is derived from Ruby's
      # lexer rules so valid lowerable constructs cannot be skipped.
      SCOPED_BLOCK_RE = /(?<![A-Za-z0-9_\x80-\xFF])(?:server|browser|client)_only(?:[ \t\r\f\v]|\\\r?\n)*(?:\{|do(?![A-Za-z0-9_\x80-\xFF])|\((?=[ \t\r\n\f\v#)=\\]))/n
      BROWSER_CALL_RE = /(?:\.|::)(?:[ \t\r\n\f\v\\]|#[^\n]*\n)*browser\?/n
      INCLUDE_IR_RE = /(?<![A-Za-z0-9_.\x80-\xFF])include(?=[ \t\r\f\v\\(])(?:[ \t\r\n\f\v\\(:]|#[^\n]*\n)*InstantRecord(?![A-Za-z0-9_\x80-\xFF])/n
      INCLUDE_CALL_RE = /(?<![A-Za-z0-9_.\x80-\xFF])include(?![A-Za-z0-9_?!=\x80-\xFF])/n
      HEREDOC_START_RE = /<<[~\-'"`A-Za-z0-9_\x80-\xFF\\]/n

      LEADING_INDENT_RE = /\A[ \t]*/
      BLANK_LINE_UTF8_RE = /\A[ \t\r\f\v\0]*\z/
      ONLY_WHITESPACE_RE = /\A[ \t]*\z/n
      TAIL_WHITESPACE_OR_COMMENT_RE = /\A[ \t]*(?:#[^\n]*)?\r?\n?\z/n
      FIRST_NON_NL_RE = /[^\n]/
      FIRST_NON_SP_RE = /[^ ]/
      NEWLINE_B = "\n".b.freeze

      MAX_CACHED_INDENT = 32
      SHALLOW_LINE_RES = Array.new(MAX_CACHED_INDENT + 1) { |indent| indent > 0 ? /\n {0,#{indent - 1}}[^ \n]/ : nil }.freeze
      SPACE_PREFIXES = Array.new(MAX_CACHED_INDENT + 1) { |indent| (" " * indent).freeze }.freeze

      def self.lower(source, runtime: :client, rewrite_syncable_include: false)
        instance_for(runtime: runtime, rewrite_syncable_include: rewrite_syncable_include).lower(source)
      end

      def self.instance_for(runtime:, rewrite_syncable_include:)
        case runtime
        when :client
          rewrite_syncable_include ? CLIENT_REWRITE : CLIENT_PLAIN
        when :server
          rewrite_syncable_include ? SERVER_REWRITE : SERVER_PLAIN
        else
          raise ArgumentError, "Unknown lowering runtime: #{runtime.inspect}"
        end
      end
      private_class_method :instance_for

      def self.lower_file(path, runtime: :client, rewrite_syncable_include: false)
        source = File.read(path, encoding: Encoding::UTF_8)
        lowered = lower(source, runtime: runtime, rewrite_syncable_include: rewrite_syncable_include)
        if !lowered.equal?(source) && lowered != source
          File.write(path, lowered)
          true
        else
          false
        end
      end

      # Unnests `module InstantRecord; module Syncable ... end; end` to a top-level
      # `module Syncable` concern file using Prism's AST rather than line indexing.
      def self.unnest_syncable(source)
        parsed = Prism.parse(source)
        unless parsed.success?
          raise BuildError, "Cannot parse syncable.rb: #{parsed.errors.map(&:message).join('; ')}"
        end

        outer = Array(parsed.value.statements&.body).find do |node|
          node.is_a?(Prism::ModuleNode) && constant_name(node.constant_path) == "InstantRecord"
        end
        unless outer
          raise BuildError, "Unexpected structure in syncable.rb: missing module InstantRecord"
        end

        inner_nodes = Array(outer.body&.body)
        syncable = inner_nodes.find do |node|
          node.is_a?(Prism::ModuleNode) && constant_name(node.constant_path) == "Syncable"
        end
        unless syncable
          raise BuildError, "Unexpected structure in syncable.rb: missing module Syncable inside InstantRecord"
        end

        bytes = binary_view(source)
        open_end = line_end_after(bytes, outer.constant_path.location.end_offset)
        close_start = line_start_of(bytes, outer.end_keyword_loc.start_offset)
        inner_raw = byteslice(source, open_end, close_start - open_end)
        dedented = reindent_block(inner_raw, target_indent: "")

        outer_start = line_start_of(bytes, outer.location.start_offset)
        outer_end = line_end_after(bytes, outer.location.end_offset)

        apply_edits(source, [Edit.new(start_offset: outer_start, end_offset: outer_end, replacement: dedented)], source_bytes: bytes)
      end

      def initialize(runtime: :client, rewrite_syncable_include: false)
        unless %i[client server].include?(runtime)
          raise ArgumentError, "Unknown lowering runtime: #{runtime.inspect}"
        end

        @runtime = runtime
        @is_client = runtime == :client
        @rewrite_syncable_include = !!rewrite_syncable_include
      end

      def lower(source)
        has_browser = true
        has_scoped = true
        has_syncable = @rewrite_syncable_include
        source_bytes = nil

        if source.encoding.ascii_compatible?
          has_ir = source.include?("InstantRecord")
          has_browser = has_ir && source.include?("browser?")
          has_syncable &&= has_ir && source.include?("Syncable") && source.include?("include")
          has_scoped = source.include?("_only")
          return source unless has_browser || has_scoped || has_syncable

          # A `=begin` comment may stand between any two tokens.
          source_bytes = self.class.binary_view(source)
          has_begin = source_bytes.include?("=begin")
          has_browser &&= has_begin || BROWSER_CALL_RE.match?(source_bytes)
          has_syncable &&= (has_begin ? INCLUDE_CALL_RE : INCLUDE_IR_RE).match?(source_bytes)
          has_scoped &&= has_begin || SCOPED_BLOCK_RE.match?(source_bytes)
          return source unless has_browser || has_scoped || has_syncable
        end

        parsed = Prism.parse(source)
        return source unless parsed.success?

        # When there are no heredocs, every Prism node's children lie strictly
        # inside [node.location.start_offset, node.location.end_offset), so we
        # can skip large subtrees (methods, classes, blocks) containing no
        # candidate keyword offset.
        candidate_offsets = nil
        if source_bytes && source_bytes.bytesize >= 1024 && !HEREDOC_START_RE.match?(source_bytes)
          keywords = []
          keywords << "browser?" if has_browser
          keywords << "Syncable" if has_syncable
          keywords << "_only" if has_scoped
          candidate_offsets = collect_candidate_offsets(source_bytes, keywords)
        end
        source_bytes ||= self.class.binary_view(source)

        edits = []
        collector = Collector.new(
          self,
          source,
          edits,
          is_client: @is_client,
          has_browser: has_browser,
          has_scoped: has_scoped,
          has_syncable: has_syncable,
          source_bytes: source_bytes,
          candidate_offsets: candidate_offsets
        )
        collector.visit(parsed.value)
        return source if edits.empty?

        result = self.class.apply_edits(source, edits, source_bytes: source_bytes)
        unless Prism.parse_success?(result)
          verify = Prism.parse(result)
          raise BuildError, "AST lowering produced invalid Ruby: #{verify.errors.map(&:message).join('; ')}"
        end
        result
      end

      private

      def collect_candidate_offsets(bytes, keywords)
        offsets = []
        keywords.each do |keyword|
          pos = 0
          while (idx = bytes.index(keyword, pos))
            offsets << idx
            pos = idx + keyword.bytesize
          end
        end
        offsets.sort! if keywords.length > 1
        offsets
      end

      CLIENT_PLAIN = new(runtime: :client, rewrite_syncable_include: false).freeze
      CLIENT_REWRITE = new(runtime: :client, rewrite_syncable_include: true).freeze
      SERVER_PLAIN = new(runtime: :server, rewrite_syncable_include: false).freeze
      SERVER_REWRITE = new(runtime: :server, rewrite_syncable_include: true).freeze
      private_constant :CLIENT_PLAIN, :CLIENT_REWRITE, :SERVER_PLAIN, :SERVER_REWRITE
    end
  end
end

require_relative "ast_lowerer/text_edits"
require_relative "ast_lowerer/collector"
