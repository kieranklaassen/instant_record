module InstantRecord
  class Compiler
    class StaticLinter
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

      private_constant :SERVER_ONLY, :BEGIN_COMMENT, :SCREEN_B, :HASH_B, :LBRACE_B, :LSHIFT_B, :NUL_B,
                       :MAGIC_COMMENTS_RE, :CODING_RE, :ASCII_COMPAT_ENC_RE, :HEREDOC_START_RE,
                       :HWS, :WS_CMT,
                       :INT_RHS, :FAST_GROWTH_RE, :SLOW_GROWTH_RE, :INT_ASSIGN_RE, :INT_LHS_RE,
                       :BEFORE_INT_LHS_RE, :CODE_LINE_RE, :UNFINISHED_LINE_RE,
                       :DIGIT_RE, :BIG_LIT_RE, :MED_LIT_RE, :BYTE_MULT_WORD_RE, :BYTE_MULT_RE,
                       :BEGIN_COMMENT_RE, :SCREEN_INHERIT_RE, :EMPTY_HASH_LIT_RE,
                       :SERVER_ONLY_BLOCK_RE, :ANY_CONST_DEF_RE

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

      private

      def ascii_compatible_source?(bytes)
        return false if bytes.include?(NUL_B)

        bytes[MAGIC_COMMENTS_RE].scan(CODING_RE).all? { |(name)| ASCII_COMPAT_ENC_RE.match?(name) }
      end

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
    end
  end
end
