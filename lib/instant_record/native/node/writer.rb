# frozen_string_literal: true

module InstantRecord
  module Native
    class Node
      HEX = "0123456789abcdef".freeze

      # What JSON does not take as it is.
      ESCAPED = /["\\\x00-\x1f]/

      ESCAPE_MAP = {
        "\"" => "\\\"",
        "\\" => "\\\\",
        "\n" => "\\n",
        "\r" => "\\r",
        "\t" => "\\t",
        "\x00" => "\\u0000", "\x01" => "\\u0001", "\x02" => "\\u0002", "\x03" => "\\u0003",
        "\x04" => "\\u0004", "\x05" => "\\u0005", "\x06" => "\\u0006", "\x07" => "\\u0007",
        "\x08" => "\\u0008", "\x0b" => "\\u000b", "\x0c" => "\\u000c", "\x0e" => "\\u000e",
        "\x0f" => "\\u000f", "\x10" => "\\u0010", "\x11" => "\\u0011", "\x12" => "\\u0012",
        "\x13" => "\\u0013", "\x14" => "\\u0014", "\x15" => "\\u0015", "\x16" => "\\u0016",
        "\x17" => "\\u0017", "\x18" => "\\u0018", "\x19" => "\\u0019", "\x1a" => "\\u001a",
        "\x1b" => "\\u001b", "\x1c" => "\\u001c", "\x1d" => "\\u001d", "\x1e" => "\\u001e",
        "\x1f" => "\\u001f"
      }.freeze
      private_constant :ESCAPE_MAP

      # Written by hand so the compiled app and CRuby produce the same bytes.
      # Not `to_json`: JSON.generate calls that with an argument, and the
      # compiled app's runtime gives every object one of its own.
      def json
        out = +""
        write_fast(out)
        out
      rescue ArgumentError
        out.clear
        write_safe(out)
        out
      end

      def write(out)
        mark = out.bytesize
        write_fast(out)
        out
      rescue ArgumentError
        out.replace(out.byteslice(0, mark))
        write_safe(out)
        out
      end

      # Fast recursive writer assuming valid UTF-8 strings (the universal case).
      # Any invalid byte sequence raises ArgumentError from ESCAPED.match? and is
      # caught once at the top-level #json / #write to replay through #write_safe.
      def write_fast(out)
        out << '{"kind":"'
        if (@safe & SAFE_KIND) != 0
          out << @kind
        elsif !@kind.empty?
          out << (ESCAPED.match?(@kind) ? @kind.gsub(ESCAPED, ESCAPE_MAP) : @kind)
        end

        if @id.empty? && @action.empty? && @link_params.empty? && @args.empty?
          if @text.empty?
            if !@p1k.empty?
              out << '","id":"","text":"","action":"","params":{},"args":{},"props":{"'
            elsif @props.empty?
              if @children.empty?
                out << '","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":[]}'
                return out
              end
              out << '","id":"","text":"","action":"","params":{},"args":{},"props":{},"children":['
              i = 0
              len = @children.length
              while i < len
                out << "," if i > 0
                @children[i].write_fast(out)
                i += 1
              end
              out << "]}"
              return out
            else
              out << '","id":"","text":"","action":"","params":{},"args":{},"props":'
              write_fast_hash_props(out)
              return write_fast_children(out)
            end
          else
            out << '","id":"","text":"'
            out << (ESCAPED.match?(@text) ? @text.gsub(ESCAPED, ESCAPE_MAP) : @text)
            if !@p1k.empty?
              out << '","action":"","params":{},"args":{},"props":{"'
            elsif @props.empty?
              if @children.empty?
                out << '","action":"","params":{},"args":{},"props":{},"children":[]}'
                return out
              end
              out << '","action":"","params":{},"args":{},"props":{},"children":['
              i = 0
              len = @children.length
              while i < len
                out << "," if i > 0
                @children[i].write_fast(out)
                i += 1
              end
              out << "]}"
              return out
            else
              out << '","action":"","params":{},"args":{},"props":'
              write_fast_hash_props(out)
              return write_fast_children(out)
            end
          end
        else
          if @id.empty?
            if @text.empty?
              out << '","id":"","text":""'
            else
              out << '","id":"","text":"'
              out << (ESCAPED.match?(@text) ? @text.gsub(ESCAPED, ESCAPE_MAP) : @text) << '"'
            end
          else
            out << '","id":"'
            out << (ESCAPED.match?(@id) ? @id.gsub(ESCAPED, ESCAPE_MAP) : @id)
            if @text.empty?
              out << '","text":""'
            else
              out << '","text":"'
              out << (ESCAPED.match?(@text) ? @text.gsub(ESCAPED, ESCAPE_MAP) : @text) << '"'
            end
          end

          write_fast_action_params_args(out)

          if !@p1k.empty?
            out << ',"props":{"'
          elsif @props.empty?
            if @children.empty?
              out << ',"props":{},"children":[]}'
              return out
            end
            out << ',"props":{},"children":['
            i = 0
            len = @children.length
            while i < len
              out << "," if i > 0
              @children[i].write_fast(out)
              i += 1
            end
            out << "]}"
            return out
          else
            out << ',"props":'
            write_fast_hash_props(out)
            return write_fast_children(out)
          end
        end

        if (@safe & SAFE_P1K) != 0
          out << @p1k << '":"'
        else
          out << (ESCAPED.match?(@p1k) ? @p1k.gsub(ESCAPED, ESCAPE_MAP) : @p1k) << '":"'
        end
        if (@safe & SAFE_P1V) != 0
          out << @p1v
        else
          out << (ESCAPED.match?(@p1v) ? @p1v.gsub(ESCAPED, ESCAPE_MAP) : @p1v)
        end

        unless @p2k.empty?
          out << '","'
          if (@safe & SAFE_P2K) != 0
            out << @p2k << '":"'
          else
            out << (ESCAPED.match?(@p2k) ? @p2k.gsub(ESCAPED, ESCAPE_MAP) : @p2k) << '":"'
          end
          if (@safe & SAFE_P2V) != 0
            out << @p2v
          else
            out << (ESCAPED.match?(@p2v) ? @p2v.gsub(ESCAPED, ESCAPE_MAP) : @p2v)
          end

          unless @p3k.empty?
            out << '","'
            if (@safe & SAFE_P3K) != 0
              out << @p3k << '":"'
            else
              out << (ESCAPED.match?(@p3k) ? @p3k.gsub(ESCAPED, ESCAPE_MAP) : @p3k) << '":"'
            end
            if (@safe & SAFE_P3V) != 0
              out << @p3v
            else
              out << (ESCAPED.match?(@p3v) ? @p3v.gsub(ESCAPED, ESCAPE_MAP) : @p3v)
            end
          end
        end

        if @children.empty?
          out << '"},"children":[]}'
          return out
        end
        out << '"},"children":['
        i = 0
        len = @children.length
        while i < len
          out << "," if i > 0
          @children[i].write_fast(out)
          i += 1
        end
        out << "]}"
      end

      def write_fast_hash_props(out)
        out << "{"
        sep = '"'
        @props.each do |name, value|
          out << sep
          sep = '","'
          k = name.is_a?(String) ? name : name.to_s
          out << (ESCAPED.match?(k) ? k.gsub(ESCAPED, ESCAPE_MAP) : k) unless k.empty?
          out << '":"'
          v = value.is_a?(String) ? value : value.to_s
          out << (ESCAPED.match?(v) ? v.gsub(ESCAPED, ESCAPE_MAP) : v) unless v.empty?
        end
        out << '"}'
      end

      def write_fast_children(out)
        if @children.empty?
          out << ',"children":[]}'
          return out
        end
        out << ',"children":['
        i = 0
        len = @children.length
        while i < len
          out << "," if i > 0
          @children[i].write_fast(out)
          i += 1
        end
        out << "]}"
      end

      # Cold-ish helper for nodes that carry action, link_params, or args.
      # Keeps #write_fast small and avoids extra frames on the majority leaf nodes.
      def write_fast_action_params_args(out)
        # Three loops and not one method called three times: the phone's
        # compiler gives each hash the type of what it was handed, and a
        # shared method would have to convert between them.
        if @action.empty?
          out << ',"action":""'
        else
          out << ',"action":"'
          out << (ESCAPED.match?(@action) ? @action.gsub(ESCAPED, ESCAPE_MAP) : @action)
          out << '"'
        end

        if @link_params.empty?
          out << ',"params":{}'
        else
          out << ',"params":{'
          sep = '"'
          @link_params.each do |name, value|
            out << sep
            sep = '","'
            k = name.is_a?(String) ? name : name.to_s
            out << (ESCAPED.match?(k) ? k.gsub(ESCAPED, ESCAPE_MAP) : k) unless k.empty?
            out << '":"'
            v = value.is_a?(String) ? value : value.to_s
            out << (ESCAPED.match?(v) ? v.gsub(ESCAPED, ESCAPE_MAP) : v) unless v.empty?
          end
          out << '"}'
        end

        if @args.empty?
          out << ',"args":{}'
        else
          out << ',"args":{'
          sep = '"'
          @args.each do |name, value|
            out << sep
            sep = '","'
            k = name.is_a?(String) ? name : name.to_s
            out << (ESCAPED.match?(k) ? k.gsub(ESCAPED, ESCAPE_MAP) : k) unless k.empty?
            out << '":"'
            v = value.is_a?(String) ? value : value.to_s
            out << (ESCAPED.match?(v) ? v.gsub(ESCAPED, ESCAPE_MAP) : v) unless v.empty?
          end
          out << '"}'
        end
      end

      # Slow fallback writer used only when a string in the tree has invalid UTF-8.
      def write_safe(out)
        out << '{"kind":"'
        Node.write_escaped(out, @kind)
        out << '","id":"'
        Node.write_escaped(out, @id)
        out << '","text":"'
        Node.write_escaped(out, @text)
        out << '","action":"'
        Node.write_escaped(out, @action)

        if @link_params.empty?
          out << '","params":{}'
        else
          out << '","params":{'
          sep = '"'
          @link_params.each do |name, value|
            out << sep
            sep = '","'
            Node.write_escaped(out, name.to_s)
            out << '":"'
            Node.write_escaped(out, value.to_s)
          end
          out << '"}'
        end

        if @args.empty?
          out << ',"args":{}'
        else
          out << ',"args":{'
          sep = '"'
          @args.each do |name, value|
            out << sep
            sep = '","'
            Node.write_escaped(out, name.to_s)
            out << '":"'
            Node.write_escaped(out, value.to_s)
          end
          out << '"}'
        end

        if !@p1k.empty?
          out << ',"props":{"'
          Node.write_escaped(out, @p1k)
          out << '":"'
          Node.write_escaped(out, @p1v)
          unless @p2k.empty?
            out << '","'
            Node.write_escaped(out, @p2k)
            out << '":"'
            Node.write_escaped(out, @p2v)
            unless @p3k.empty?
              out << '","'
              Node.write_escaped(out, @p3k)
              out << '":"'
              Node.write_escaped(out, @p3v)
            end
          end
          out << '"}'
        elsif @props.empty?
          out << ',"props":{}'
        else
          out << ',"props":{'
          sep = '"'
          @props.each do |name, value|
            out << sep
            sep = '","'
            Node.write_escaped(out, name.to_s)
            out << '":"'
            Node.write_escaped(out, value.to_s)
          end
          out << '"}'
        end

        if @children.empty?
          out << ',"children":[]}'
        else
          out << ',"children":['
          first = true
          @children.each do |child|
            out << "," unless first
            first = false
            child.write_safe(out)
          end
          out << "]}"
        end
      end

      # Appends the escaped JSON body of `value` (without outer quotes) directly
      # into `out`, avoiding temporary string allocations on clean strings.
      def self.write_escaped(out, value)
        return out if value.empty?

        if value.valid_encoding? && !ESCAPED.match?(value)
          out << value
        else
          write_escaped_slow(out, value)
        end
      end

      def self.write_escaped_slow(out, value)
        if value.valid_encoding?
          out << value.gsub(ESCAPED, ESCAPE_MAP)
        else
          value.each_char { |char| out << escape(char) }
          out
        end
      end

      # Broken UTF-8 goes through character by character: the compiled app
      # writes it as it is, and a regular expression refuses it.
      def self.quote(value)
        if value.valid_encoding?
          return "\"" + value + "\"" if value.empty? || !ESCAPED.match?(value)

          return "\"" + value.gsub(ESCAPED, ESCAPE_MAP) + "\""
        end

        out = +"\""
        value.each_char { |char| out << escape(char) }
        out << "\""
        out
      end

      def self.escape(char)
        case char
        when "\"" then "\\\""
        when "\\" then "\\\\"
        when "\n" then "\\n"
        when "\r" then "\\r"
        when "\t" then "\\t"
        else
          code = char.ord
          code < 32 ? "\\u00" + HEX[code / 16] + HEX[code % 16] : char
        end
      end
    end
  end
end
