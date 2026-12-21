module InstantRecord
  module Native
    module SdkGenerate
      SWIFT = "native/ios/InstantRecordNative/Sources/InstantRecordNative/GeneratedModifiers.swift".freeze
      RUBY = "lib/instant_record/native/vocabulary_generated.rb".freeze
      HEAD = "Written by `bundle exec rake native:generate` from the iOS %s SDK. Do not edit it.".freeze

      # GeneratedModifiers.swift: a function a modifier, so that the compiler
      # types each on its own and not one switch of hundreds.
      module Swift
        module_function

        def write(modifiers, sdk)
          <<~SWIFT
            // #{format(HEAD, sdk)}
            import SwiftUI

            /// The modifiers no one wrote by hand. `Modified` hands on the names it
            /// does not know, and a value that cannot be read changes nothing.
            @MainActor enum GeneratedModifiers {
                static let names: Set<String> = [
            #{modifiers.map { |one| "        #{one.style.inspect}," }.join("\n")}
                ]

                static func apply(_ name: String, _ value: String, to view: AnyView, theme: Theme) -> AnyView {
                    #if os(iOS)
                    switch name {
            #{modifiers.map { |one| "        case #{one.style.inspect}: return #{one.name}(view, value, theme)" }.join("\n")}
                    default: return view
                    }
                    #else
                    return view
                    #endif
                }

                #if os(iOS)
                // The words of a value, the last one taking what is left. "-" is no word.
                private static func words(_ value: String, _ count: Int) -> [String?] {
                    let found = value.split(separator: " ", maxSplits: max(count - 1, 0)).map(String.init)
                    return (0..<count).map { $0 < found.count && found[$0] != "-" ? found[$0] : nil }
                }

                private static func number(_ word: String) -> Double? { Double(word).flatMap { $0.isFinite ? $0 : nil } }

                private static func flag(_ word: String) -> Bool? { word == "true" ? true : word == "false" ? false : nil }

            #{modifiers.map { |one| function(one) }.join("\n")}    #endif
            }
          SWIFT
        end

        def function(modifier)
          out = +"    // #{modifier.declaration.delete_prefix("@export(implementation) ").delete_prefix("nonisolated ").delete_prefix("func ").sub(/ -> some View\b/, "")}\n"
          out << "    private static func #{modifier.name}(_ view: AnyView, _ value: String, _ theme: Theme) -> AnyView {\n"
          out << "        guard #available(iOS #{modifier.since}, *) else { return view }\n" if modifier.since > FLOOR
          out << "        let word = words(value, #{modifier.params.size})\n" unless modifier.params.empty?
          modifier.params.each_with_index { |param, at| out << read(modifier, param, at) unless param.protocol }
          out << call(modifier)
          out << "    }\n"
        end

        # `let a0: T`, from the word at `at` or else from Swift's default.
        def read(modifier, param, at)
          absent = param.default || (param.kind == :flag && modifier.params.size == 1 ? "true" : nil)
          type = { flag: "Bool", whole: "Int", text: (param.type == "Text" ? "Text" : "String"), color: "Color", degrees: "Angle" }.fetch(param.kind) { param.type }
          type += "?" if absent == "nil"
          none = absent ? "a#{at} = #{absent}" : "return view"
          out = +"        let a#{at}: #{type}\n        switch word[#{at}] {\n        case nil: #{none}\n"
          if param.kind == :choice
            param.members.each do |name, since|
              set = "a#{at} = .#{escape(name)}"
              set = "if #available(iOS #{since}, *) { #{set} } else { return view }" if since > [modifier.since, FLOOR].max
              out << "        case #{name.inspect}: #{set}\n"
            end
            out << "        default: return view\n"
          else
            out << "        case let given?: #{parsed(param, at)}\n"
          end
          out << "        }\n"
        end

        def parsed(param, at)
          case param.kind
          when :flag then "guard let read = flag(given) else { return view }; a#{at} = read"
          when :whole then "guard let read = Int(given) else { return view }; a#{at} = read"
          when :number then "guard let read = number(given) else { return view }; a#{at} = #{%w[Double TimeInterval].include?(param.type) ? "read" : "#{param.type}(read)"}"
          when :degrees then "guard let read = number(given) else { return view }; a#{at} = .degrees(read)"
          when :color then "guard let read = Modified.color(given, theme: theme) else { return view }; a#{at} = read"
          when :text then param.type == "Text" ? "a#{at} = Text(verbatim: given)" : "a#{at} = given"
          end
        end

        # A style is a type of its own for each name, so each name has its call.
        def call(modifier)
          chosen = modifier.params.index(&:protocol)
          return "        return AnyView(view.#{modifier.name}(#{arguments(modifier)}))\n" unless chosen

          param = modifier.params[chosen]
          out = +"        switch word[#{chosen}] {\n"
          out << "        case nil: return AnyView(view.#{modifier.name}(#{arguments(modifier, chosen => nil)}))\n" unless param.required?
          param.members.each do |name, since|
            made = "return AnyView(view.#{modifier.name}(#{arguments(modifier, chosen => ".#{escape(name)}")}))"
            made = "if #available(iOS #{since}, *) { #{made} } else { return view }" if since > [modifier.since, FLOOR].max
            out << "        case #{name.inspect}: #{made}\n"
          end
          out << "        default: return view\n        }\n"
        end

        def arguments(modifier, given = {})
          modifier.params.each_with_index.filter_map do |param, at|
            value = given.fetch(at) { "a#{at}" } or next
            param.label ? "#{param.label}: #{value}" : value
          end.join(", ")
        end

        # A member Swift also reads as a keyword.
        def escape(name) = %w[default repeat continue switch case for in is as do operator].include?(name) ? "`#{name}`" : name
      end

      # vocabulary_generated.rb, which Vocabulary reads its names from.
      module Ruby
        KINDS = { flag: :flag, whole: :whole, number: :number, degrees: :number, color: :color, text: :text, choice: :words }.freeze

        module_function

        def write(modifiers, sdk)
          <<~RUBY
            # #{format(HEAD, sdk)}
            #
            # Each style's values in order: the kind, the words of a choice, and
            # whether it may be left to Swift's default. The first line of each is
            # the modifier it is.
            module InstantRecord
              module Native
                module Vocabulary
                  GENERATED = {
            #{modifiers.map { |one| entry(one) }.join(",\n")}
                  }.freeze
                end
              end
            end
          RUBY
        end

        def entry(modifier)
          params = modifier.params.map do |param|
            optional = !param.required? || (param.kind == :flag && modifier.params.size == 1)
            "[#{KINDS.fetch(param.kind).inspect}, #{param.members&.keys.to_a.join(" ").inspect}, #{optional}]"
          end
          "        # #{modifier.name}(#{modifier.params.map { |one| "#{one.label || "_"}:" }.join})\n        #{modifier.style.inspect} => [#{params.join(", ")}]"
        end
      end

      # Moves names between `view` and `covered` in coverage.yml, a line at a
      # time, so that what was written there by hand stays as it was.
      module Ledger
        module_function

        def write(text, written, withdrawn)
          head, rest = text.to_s.split(/^modifiers:\n/, 2)
          raise ArgumentError, "Coverage ledger is missing a modifiers: section" unless rest

          body, tail = rest.split(/^(?=\S)/, 2)
          body ||= ""
          blocks = body.split(/^(?=  \S)/).to_h { |block| [block[/\A  (\w+):/, 1], block.lines.drop(1).reject { |line| line.strip.empty? }] }
          gap = body[/\n+\z/].to_s.delete_prefix("\n")
          names = written.map(&:name) + withdrawn
          %w[covered view].each { |status| (blocks[status] ||= []).reject! { |line| names.include?(line[/\A    (\w+):/, 1]) } }
          blocks["covered"] += written.map { |one| "    #{one.name}: styled #{one.style}\n" }
          blocks["view"] += withdrawn.map { |name| "    #{name}:\n" }
          %w[covered view].each { |status| blocks[status] = blocks[status].sort_by { |line| line[/\A    (\w+)/, 1].to_s.downcase } }
          "#{head}modifiers:\n#{blocks.map { |status, lines| "  #{status}:\n#{lines.join}" }.join}#{gap}#{tail}"
        end
      end

      module_function

      # Writes the Swift, the Ruby and coverage.yml from `graphs`.
      def run(root:, graphs:, sdk:, out: $stdout)
        reader = Reader.new(graphs)
        coverage = SdkAudit::Coverage.load(File.join(root, SdkAudit::COVERAGE))
        before = generated(root)
        by_hand = Vocabulary.names - Vocabulary::GENERATED.keys
        # What is not reached yet, and what an earlier run of this wrote.
        open = coverage.entries("modifiers").select do |entry|
          entry.status == "view" || (entry.status == "covered" && before.include?(entry.note.delete_prefix("styled ")))
        end
        written, taken, left = [], [], []
        open.map(&:name).sort.each do |name|
          found = modifier(reader, name, reader.forms.fetch(name, []))
          if found.nil? then left << name
          elsif by_hand.include?(found.style) then taken << name
          else written << found
          end
        end

        File.write(File.join(root, SWIFT), Swift.write(written, sdk))
        File.write(File.join(root, RUBY), Ruby.write(written, sdk))
        ledger = File.join(root, SdkAudit::COVERAGE)
        withdrawn = open.select { |entry| entry.status == "covered" }.map(&:name) - written.map(&:name)
        File.write(ledger, Ledger.write(File.read(ledger, encoding: "UTF-8"), written, withdrawn))
        out.puts "#{written.size} modifiers written, #{left.size} need a Ruby shape designed."
        out.puts "Their style name is taken by hand: #{taken.join(", ")}" unless taken.empty?
        written
      end

      def generated(root)
        path = File.join(root, SWIFT)
        File.exist?(path) ? File.read(path, encoding: "UTF-8")[/static let names: Set<String> = \[(.*?)\]/m, 1].to_s.scan(/"([^"]+)"/).flatten : []
      end
    end
  end
end
