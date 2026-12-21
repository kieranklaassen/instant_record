module InstantRecord
  module Native
    module SdkAudit
      # native/ios/coverage.yml.
      class Coverage
        Entry = Struct.new(:name, :status, :note)

        attr_reader :sdk

        def self.load(path)
          data = YAML.safe_load_file(path)
          raise ArgumentError, "#{path} must be a YAML mapping" unless data.is_a?(Hash)

          new(data)
        end

        def initialize(data)
          raise ArgumentError, "Coverage data must be a Hash, got #{data.class}" unless data.is_a?(Hash)

          @sdk = data["sdk"].to_s
          @entries = KINDS.to_h do |kind|
            section = data[kind]
            unless section.nil? || section.is_a?(Hash)
              raise ArgumentError, "Coverage section #{kind.inspect} must be a Hash, got #{section.class}"
            end
            [kind, read(section || {})]
          end
        end

        def entries(kind) = @entries.fetch(kind)
        def names(kind) = entries(kind).map(&:name)
        def of(kind, status) = entries(kind).select { |entry| entry.status == status }

        # What the SDK has and the file does not.
        def missing(symbols) = KINDS.to_h { |kind| [kind, symbols[kind] - names(kind)] }

        # What the file has and the SDK does not, or no longer.
        def stale(symbols) = KINDS.to_h { |kind| [kind, names(kind) - symbols[kind]] }

        # What is wrong with the file itself, held to the sources at `root`.
        def problems(root)
          sources = Sources.new(root)
          KINDS.flat_map do |kind|
            twice = names(kind).tally.select { |_, times| times > 1 }.keys
            twice.map { |name| "#{kind}: #{name} is classified twice" } + entries(kind).flat_map { |entry| wrong(kind, entry, sources) }
          end
        end

        private

        # A status holds names alone, or names each with a note.
        def read(statuses)
          statuses.flat_map do |status, held|
            pairs = held.is_a?(Hash) ? held.to_a : Array(held).map { |name| [name, nil] }
            pairs.map { |name, note| Entry.new(name.to_s, status, note.to_s.strip) }
          end
        end

        def wrong(kind, entry, sources)
          at = "#{kind}: #{entry.name}"
          return ["#{at} has the unknown status #{entry.status}"] unless STATUSES.key?(entry.status)
          return entry.note.empty? ? ["#{at} needs a reason"] : [] if entry.status == "wont"
          return [] unless entry.status == "covered"
          return ["#{at} does not say what covers it"] if entry.note.empty?

          out = entry.note.split(",").map(&:strip).reject { |claim| sources.include?(claim) }.map { |claim| "#{at} is covered by #{claim}, which is not in the sources" }
          out << "#{at} is called covered, and no Swift source of the renderer uses it" unless sources.uses?(kind, entry.name)
          out
        end
      end

      # What the gem's own Ruby and Swift really hold.
      class Sources
        def initialize(root)
          @root = root
        end

        # "list" is a method of Screen, "styled glass" a name of Vocabulary,
        # "gesture on_drag" a method of Node, "capability audio.play" a capability and "page native_bar" a helper.
        def include?(claim)
          part, name = claim.split(" ", 2)
          name ? names(part).include?(name) : names("screen").include?(part)
        end

        def names(part)
          @names ||= {}
          @names[part] ||= case part
          when "screen"
            (["lib/instant_record/native/screen.rb"] + Dir.glob("lib/instant_record/native/screen/*.rb", base: @root).sort)
              .flat_map { |path| ruby_methods(path) }
          when "page" then ruby_methods(PARTS.fetch(part))
          when "capability" then read(PARTS.fetch(part)).scan(/\badd\("([^"]+)"\)/).flatten
          when "styled" then Vocabulary.names
          when "gesture" then ruby_methods("lib/instant_record/native/node.rb").grep(/\Aon_/)
          else []
          end
        end

        # Whether the renderer draws with it, which a claim must come down to.
        def uses?(kind, name)
          word = Regexp.escape(name)
          swift.match?(case kind
          when "modifiers" then /\.#{word}\s*[({]/
          when "frameworks" then /^import #{word}\b/
          else /\b#{word}\b/
          end)
        end

        # Where Vocabulary and the Swift differ, as sentences.
        def vocabulary
          drawn = (styled + listed("motion") + listed("generated")).uniq
          (Vocabulary.names - drawn).map { |name| "styled #{name} is in vocabulary.rb, and no Swift draws it" } +
            (drawn - Vocabulary.names).map { |name| "styled #{name} is drawn, and is not in vocabulary.rb" }
        end

        private

        # The names a Swift file lists as its own.
        def listed(part) = read(PARTS.fetch(part))[/static let names: Set<String> = \[(.*?)\]/m, 1].to_s.scan(/"([^"]+)"/).flatten

        def read(path) = File.read(File.join(@root, path), encoding: "UTF-8")

        def ruby_methods(path)
          read(path).split(/^\s*private[ \t]*(?:#[^\n]*)?\r?$/, 2).first.to_s.scan(/^\s+def ([a-z]\w*[?]?)/).flatten
        end

        # The names `apply` sorts and `behave` answers to, and not the values
        # the other switches in the file read.
        def styled
          bodies = read(PARTS.fetch("styled")).split(/(?=^    (?:@ViewBuilder )?(?:private )?(?:static )?func )/)
          bodies.grep(/\A.*func (?:apply|behave)\(/).flat_map { |body| body.scan(/^\s+case ((?:"[^"]+"(?:, )?)+):/) }.flatten.flat_map { |list| list.scan(/"([^"]+)"/).flatten }
        end

        def swift
          @swift ||= Dir[File.join(@root, "native/ios/InstantRecordNative/Sources/InstantRecordNative/*.swift")].sort.map { |file| File.read(file, encoding: "UTF-8").gsub(%r{^\s*//.*$}, "") }.join("\n")
        end
      end
    end
  end
end
