require "json"
require_relative "sdk_audit"

module InstantRecord
  module Native
    # Writes the plain-value half of the SwiftUI mapping from the SDK's symbol
    # graphs, so that no one types it twice:
    #
    #   bundle exec rake native:generate
    #
    # A modifier is written when one form of it needs nothing but numbers,
    # words, colours, yes or no, and names Apple already gave (`.automatic`).
    # What takes a closure, a binding or a view needs a Ruby shape somebody
    # designs, and stays where coverage.yml put it.
    #
    # A development tool: the phone never holds this file.
    module SdkGenerate
      # One parameter of a form. `label` is nil for `_`, and `members` are the
      # names a :choice takes, each with the iOS it arrived in.
      Param = Struct.new(:label, :type, :kind, :default, :members, :protocol, keyword_init: true) do
        def required? = default.nil?
      end

      # One modifier as it will be written: the parameters Ruby may give, in order.
      Modifier = Struct.new(:name, :style, :params, :since, :declaration, keyword_init: true)

      NUMBERS = %w[CGFloat Double Float TimeInterval].freeze
      WORDS = %w[String Text StringProtocol].freeze

      # The package's own iOS. What is newer than this is asked for at run time.
      FLOOR = Gem::Version.new("17.0").freeze
      ZERO = Gem::Version.new("0.0").freeze

      # Reads signatures and static members out of parsed graphs.
      class Reader
        def initialize(graphs)
          @symbols = SdkAudit::Graph.symbols(graphs).select { |one| %w[public open].include?(one["accessLevel"]) && !SdkAudit::Graph.gone?(one) }
        end

        # View's methods by name, every form that is not on its way out.
        def forms
          @forms ||= @symbols.select { |one| one.dig("kind", "identifier") == "swift.method" && one["pathComponents"].size == 2 && one["pathComponents"].first == "View" }
            .reject { |one| one["pathComponents"].last.start_with?("_") }
            .group_by { |one| one["pathComponents"].last[/\A[^(]+/] }
        end

        # What `.name` can mean where `type` is wanted: an enum's cases and the
        # static properties that are of the type itself.
        def members(type)
          @members ||= statics
          @members.fetch(type, {})
        end

        def since(symbol)
          found = Array(symbol["availability"]).find { |one| one.is_a?(Hash) && one["domain"] == "iOS" }
          introduced = found && found["introduced"]
          return ZERO unless introduced.is_a?(Hash) && introduced["major"]

          parts = [introduced["major"].to_i, (introduced["minor"] || 0).to_i]
          patch = introduced["patch"].to_i
          parts << patch if patch.positive?
          Gem::Version.new(parts.join("."))
        end

        def declaration(symbol) = symbol.fetch("declarationFragments").map { |one| one["spelling"] }.join.gsub(/\s+/, " ").strip

        private

        def statics
          @symbols.each_with_object(Hash.new { |all, type| all[type] = {} }) do |one, found|
            kind = one.dig("kind", "identifier")
            next unless %w[swift.enum.case swift.type.property].include?(kind)

            *owner, name = one["pathComponents"]
            type = owner.join(".")
            next if name.start_with?("_") || name.include?("(") || type.empty?

            if kind == "swift.type.property"
              # `static var glass: GlassButtonStyle` on a protocol is that
              # protocol's `.glass`; on a type it counts when it is the type.
              of = declaration(one)[/\b#{Regexp.escape(name)}: ([\w.]+)/, 1]
              bound = one.dig("swiftExtension", "constraints").to_a.any? { |rule| rule["lhs"] == "Self" }
              next unless bound || [type, owner.last, "Self"].include?(of)
            end
            found[type][name] = since(one)
          end
        end
      end

      # One signature, as parameters Ruby can or cannot give.
      class Signature
        def initialize(reader, symbol)
          @reader = reader
          @symbol = symbol
          @text = reader.declaration(symbol)
          @generics = generics
        end

        def params
          func_match = @text.match(/\bfunc (?:`\w+`|\w+)/)
          return nil unless func_match

          after_name = func_match.end(0)
          after_name += 1 while @text[after_name] == " "
          if @text[after_name] == "<"
            close_generic = closing_index(after_name, "<", ">")
            return nil unless close_generic

            after_name = close_generic + 1
            after_name += 1 while @text[after_name] == " "
          end

          return nil unless @text[after_name] == "("

          inside = between(after_name, "(", ")")
          return nil unless inside

          split(inside).map { |one| param(one) }
        end

        private

        def param(text)
          names, rest = text.split(":", 2)
          label = names.to_s.split.reject { |word| word.start_with?("@") }.first
          label = nil if label == "_"
          type, default = rest ? split(rest, "=") : []
          return Param.new(label: label, type: "", kind: :designed) if type.nil? || type.empty?

          kind_of(Param.new(label: label, type: type, default: default))
        end

        def kind_of(param)
          bare = param.type.sub(/\A(@\w+(\([^)]*\))? )+/, "").delete_suffix("...").delete_suffix("?")
          return param.tap { |p| p.kind = :closure } if bare.include?("->")

          wanted = bare.delete_prefix("some ").delete_prefix("any ")
          constraint = @generics[wanted] || (wanted if bare.start_with?("some ", "any "))
          param.kind, param.members, param.protocol =
            if constraint then constrained(constraint)
            elsif wanted == "Bool" then :flag
            elsif wanted == "Int" then :whole
            elsif NUMBERS.include?(wanted) then :number
            elsif WORDS.include?(wanted) then :text
            elsif wanted == "Color" then :color
            elsif wanted == "Angle" then :degrees
            elsif !@reader.members(wanted).empty? then [:choice, @reader.members(wanted)]
            else :designed
            end
          param.type = bare
          param
        end

        # A generic or `some` parameter, by what it must be.
        def constrained(protocol)
          return :text if protocol == "StringProtocol"
          return :color if protocol == "ShapeStyle"

          members = @reader.members(protocol)
          members.empty? ? :designed : [:choice, members, true]
        end

        def generics
          bounds = generic_bounds
          list = bounds ? @text[(bounds.first + 1)...bounds.last] : ""
          found = split(list).to_h { |one| one.split(":", 2).map(&:strip).then { |name, rule| [name, rule] } }
          split(@text[/ where (.*)\z/, 1]).each do |rule|
            name, protocol = rule.split(":", 2).map(&:strip)
            found[name] = protocol if protocol && found.key?(name)
          end
          found
        end

        def generic_bounds
          match = @text.match(/\bfunc (?:`\w+`|\w+)\s*</)
          return nil unless match

          from = match.end(0) - 1
          close = closing_index(from, "<", ">")
          close ? [from, close] : nil
        end

        # The text between the bracket at `from` and the one that closes it.
        def between(from, open, shut)
          close = closing_index(from, open, shut)
          close ? @text[(from + 1)...close] : nil
        end

        def closing_index(from, open, shut)
          return nil unless from && @text[from] == open

          depth = 0
          (from...@text.length).each do |at|
            depth += 1 if @text[at] == open
            depth -= 1 if @text[at] == shut && !(shut == ">" && at.positive? && @text[at - 1] == "-")
            return at if depth.zero?
          end
          nil
        end

        # At the commas (or `by`) that no bracket holds. "->" closes nothing.
        def split(text, by = ",")
          source = text.to_s
          depth = 0
          parts = [+""]
          source.each_char.with_index do |char, at|
            if "([<".include?(char)
              depth += 1
            elsif ")]".include?(char) || (char == ">" && (at.zero? || source[at - 1] != "-"))
              depth -= 1 if depth.positive?
            end
            depth.zero? && char == by ? parts << +"" : parts.last << char
          end
          parts.map(&:strip).reject(&:empty?)
        end
      end

      module_function

      # "scrollEdgeEffectStyle" is `styled("scroll-edge-effect-style")`.
      def style(name) = name.gsub(/([a-z\d])([A-Z])/, '\1-\2').downcase

      # The richest form Ruby can give, or nil. Parameters it cannot give must
      # have a default of Swift's, and are left to it.
      def modifier(reader, name, forms)
        usable = forms.filter_map do |symbol|
          raw_params = Signature.new(reader, symbol).params or next
          params = whole_words(raw_params) or next
          given, left = params.partition { |one| !%i[closure designed].include?(one.kind) }
          next if left.any?(&:required?) || (given.empty? && !left.empty?) || given.count(&:protocol) > 1

          Modifier.new(name: name, style: style(name), params: given, since: reader.since(symbol), declaration: reader.declaration(symbol))
        end
        # The oldest iOS wins a tie, so that a modifier works on the most phones.
        usable.min_by { |one| [-one.params.size, one.since, one.declaration.length] }
      end

      # Words with spaces can only come last. What follows one is left to its
      # default, and a form that has none for it is not written.
      def whole_words(params)
        at = params.index { |one| one.kind == :text }
        return params unless at

        params[(at + 1)..].all? { |one| !one.required? } ? params[..at] : nil
      end
    end
  end
end

require_relative "sdk_generate/writer"
