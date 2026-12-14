require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "vocabulary"

module InstantRecord
  module Native
    # What the installed iOS SDK offers, held against native/ios/coverage.yml,
    # where every View type, modifier and framework is given its place by hand:
    #
    #   bundle exec rake native:audit          # says what is missing, writes docs/ios/coverage.md
    #   bundle exec rake "native:audit[check]" # writes nothing, and fails when something is
    #
    # A development tool: the phone never holds this file.
    module SdkAudit
      KINDS = %w[views modifiers frameworks].freeze

      STATUSES = {
        "covered" => "from Ruby or a page now",
        "view" => "write it in SwiftUI and register the view",
        "add" => "a few lines with `capabilities.add`",
        "target" => "needs an extension target of its own",
        "entitlement" => "the app must carry an entitlement, and some Apple grants only when asked",
        "internal" => "plumbing, nothing to reach",
        "wont" => "left out, for the reason given"
      }.freeze

      # The names a coverage file may claim, each read from its source.
      PARTS = {
        "styled" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/Modifiers.swift",
        "motion" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/Motion.swift",
        "generated" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/GeneratedModifiers.swift",
        "capability" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/StandardCapabilities.swift",
        "page" => "app/helpers/instant_record/native_helper.rb"
      }.freeze

      VIEW = "s:7SwiftUI4ViewP".freeze
      TYPES = %w[swift.struct swift.class swift.enum swift.protocol].freeze

      # The symbols of one SDK, by what they are.
      Symbols = Struct.new(:views, :modifiers, :frameworks, :version, keyword_init: true)

      # Reads the JSON `swift-symbolgraph-extract` wrote. Takes parsed graphs,
      # and starts nothing.
      module Graph
        module_function

        # Every public type that is a View and is not deprecated on iOS. One
        # inside another is named with it: "ButtonStyleConfiguration.Label".
        def views(graphs)
          conforming = graphs.flat_map { |graph| graph.fetch("relationships", []) }
            .select { |one| one["kind"] == "conformsTo" && one["target"] == VIEW }.map { |one| one["source"] }
          named(symbols(graphs).select { |one| TYPES.include?(one.dig("kind", "identifier")) && conforming.include?(one.dig("identifier", "precise")) }) { |path| path.join(".") }
        end

        # The names of View's methods, each once however many forms it has.
        # A name stays while one form of it is not deprecated.
        def modifiers(graphs)
          named(symbols(graphs).select { |one| one.dig("kind", "identifier") == "swift.method" && one["pathComponents"].first == "View" && one["pathComponents"].size == 2 }) { |path| path.last[/\A[^(]+/] }
        end

        def symbols(graphs)
          graphs.flat_map { |graph| graph.fetch("symbols", []) }
        end

        def named(found)
          found.select { |one| %w[public open].include?(one["accessLevel"]) && !gone?(one) }
            .map { |one| yield one["pathComponents"] }.reject { |name| name.split(".").any? { |part| part.start_with?("_") } }.uniq.sort
        end

        # Apple marks what is on its way out as deprecated in version 100000,
        # and that counts as well.
        def gone?(symbol)
          symbol.fetch("availability", []).any? do |one|
            [nil, "*", "iOS"].include?(one["domain"]) &&
              (one["deprecated"] || one["obsoleted"] || one["isUnconditionallyDeprecated"] || one["isUnconditionallyUnavailable"])
          end
        end
      end

      # The SDK of the Xcode that is selected.
      module Extraction
        module_function

        # The graphs of SwiftUI as an SDK's `swift-symbolgraph-extract` left them
        # in `dir`, or those of the Xcode that is selected. nil with neither.
        def graphs(dir = nil)
          return read(dir) if dir

          simulator = xcrun("--sdk", "iphonesimulator", "--show-sdk-path") or return
          Dir.mktmpdir do |out|
            %w[SwiftUI SwiftUICore].each { |name| extract(name, simulator, out) }
            read(out)
          end
        end

        # Apple writes them in UTF-8, whatever the shell's language is.
        def read(dir) = Dir[File.join(dir, "*.symbols.json")].sort.map { |file| JSON.parse(File.read(file, encoding: "UTF-8")) }

        # nil where there is no Xcode.
        def call
          simulator = xcrun("--sdk", "iphonesimulator", "--show-sdk-path") or return
          # The device's SDK holds frameworks the simulator's lacks.
          sdks = [simulator, xcrun("--sdk", "iphoneos", "--show-sdk-path")].compact
          graphs = self.graphs
          found = Symbols.new(
            views: Graph.views(graphs), modifiers: Graph.modifiers(graphs),
            frameworks: sdks.flat_map { |sdk| frameworks(sdk) }.uniq.sort,
            version: xcrun("--sdk", "iphonesimulator", "--show-sdk-version")
          )
          # A changed format must not read as a clean audit.
          KINDS.each { |kind| raise "Found no #{kind} in #{simulator}" if found[kind].empty? }
          found
        end

        def frameworks(sdk)
          Dir[File.join(sdk, "System/Library/Frameworks/*.framework")].map { |path| File.basename(path, ".framework") }
        end

        # Without what every View inherits: the same names in 27 MB and not 560.
        def extract(name, sdk, dir)
          log, status = Open3.capture2e("xcrun", "swift-symbolgraph-extract", "-module-name", name, "-target", "arm64-apple-ios17.0-simulator",
                                        "-sdk", sdk, "-output-dir", dir, "-skip-synthesized-members")
          raise "Could not read #{name} from #{sdk}:\n#{log}" unless status.success?
        end

        def xcrun(*arguments)
          out, _, status = Open3.capture3("xcrun", *arguments)
          status.success? && !out.strip.empty? ? out.strip : nil
        rescue Errno::ENOENT
          nil
        end
      end

      # native/ios/coverage.yml.
      class Coverage
        Entry = Struct.new(:name, :status, :note)

        attr_reader :sdk

        def self.load(path) = new(YAML.safe_load_file(path))

        def initialize(data)
          @sdk = data["sdk"].to_s
          @entries = KINDS.to_h { |kind| [kind, read(data[kind] || {})] }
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
          read(path).split(/^\s+private$/).first.scan(/^\s+def ([a-z]\w*[?]?)/).flatten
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

      # docs/ios/coverage.md.
      module Page
        TITLES = { "views" => "Views", "modifiers" => "Modifiers", "frameworks" => "Frameworks" }.freeze

        module_function

        def write(coverage)
          out = +"# What of iOS #{coverage.sdk} is covered\n\n"
          out << "Written by `bundle exec rake native:audit` from `native/ios/coverage.yml`. Change that file and not this one. [The audit](audit.md) has the patterns and the reasons.\n\n"
          out << "Deprecated names are left out. A modifier is listed once, however many forms it has, and one that is covered may not be so in every form.\n\n"
          out << "| | #{KINDS.map { |kind| TITLES[kind] }.join(" | ")} | |\n|---|#{"---:|" * KINDS.size}---|\n"
          STATUSES.each { |status, means| out << "| #{status} | #{KINDS.map { |kind| coverage.of(kind, status).size }.join(" | ")} | #{means} |\n" }
          out << "| all | #{KINDS.map { |kind| coverage.entries(kind).size }.join(" | ")} | |\n"
          out << "\nA bare name is a method of a [Ruby screen](ruby-screens.md). `styled` names go to `.styled(name, value)` on any element, `gesture` names are called on one, `capability` is [the device's](capabilities.md), and `page` is a helper of a [Rails page](rails-pages.md).\n"
          KINDS.each { |kind| out << section(coverage, kind) }
          out
        end

        def section(coverage, kind)
          out = +"\n## #{TITLES[kind]}\n"
          STATUSES.each_key do |status|
            entries = coverage.of(kind, status).sort_by { |entry| entry.name.downcase }
            next if entries.empty?

            out << "\n### #{TITLES[kind]}: #{status}\n\n"
            noted, bare = entries.partition { |entry| !entry.note.empty? }
            unless noted.empty?
              out << "| | #{status == "covered" ? "By" : "Why"} |\n|---|---|\n"
              noted.each { |entry| out << "| `#{entry.name}` | #{status == "covered" ? entry.note.split(",").map { |claim| "`#{claim.strip}`" }.join(", ") : entry.note} |\n" }
            end
            next if bare.empty?

            out << "\n" unless noted.empty?
            out << bare.map { |entry| "`#{entry.name}`" }.join(", ") << "\n"
          end
          out
        end
      end

      COVERAGE = "native/ios/coverage.yml".freeze
      PAGE = "docs/ios/coverage.md".freeze
      STYLES_PAGE = "docs/ios/elements.md".freeze
      STYLES_FROM = "<!-- styles: written by rake native:audit from lib/instant_record/native/vocabulary.rb -->".freeze
      STYLES_TO = "<!-- /styles -->".freeze

      module_function

      # Whether nothing is unclassified or untrue. `symbols` is nil where
      # there is no Xcode, and then the file is held to the sources alone.
      def run(root:, check: false, symbols: Extraction.call, out: $stdout)
        coverage = Coverage.load(File.join(root, COVERAGE))
        bad = coverage.problems(root)
        if symbols
          out.puts "iOS #{symbols.version}: #{KINDS.map { |kind| "#{symbols[kind].size} #{kind}" }.join(", ")}"
          out.puts "#{COVERAGE} says iOS #{coverage.sdk}. Set `sdk` once every symbol has its place." if coverage.sdk != symbols.version
          coverage.missing(symbols).each { |kind, names| bad += names.map { |name| "#{kind}: #{name} is not classified" } }
          coverage.stale(symbols).each { |kind, names| names.each { |name| out.puts "note: #{kind}: #{name} is not in this SDK" } }
        else
          out.puts "No Xcode with an iOS SDK here, so the SDK was not read. Checking #{COVERAGE} against the sources only."
        end
        page = File.join(root, PAGE)
        text = Page.write(coverage)
        if !check
          FileUtils.mkdir_p(File.dirname(page))
          File.write(page, text)
        elsif !File.exist?(page) || File.read(page, encoding: "UTF-8") != text
          bad << "#{PAGE} is out of date: run rake native:audit"
        end
        bad += styles(root, check)
        bad.each { |line| out.puts line }
        out.puts bad.empty? ? "Everything has its place." : "#{bad.size} to settle in #{COVERAGE}."
        bad.empty?
      end

      # Holds Vocabulary to the Swift, and the table of styles to it.
      def styles(root, check)
        page = File.join(root, STYLES_PAGE)
        return [] unless File.exist?(page)

        was = File.read(page, encoding: "UTF-8")
        now = was.sub(/#{Regexp.escape(STYLES_FROM)}.*#{Regexp.escape(STYLES_TO)}/m) { styles_table }
        File.write(page, now) unless check
        found = Sources.new(root).vocabulary
        found << "#{STYLES_PAGE} has lost the marks its table stands between" unless was.include?(STYLES_FROM) && was.include?(STYLES_TO)
        found << "#{STYLES_PAGE} is out of date: run rake native:audit" if check && was != now
        found
      end

      def styles_table = "#{STYLES_FROM}\n\n#{Vocabulary.table}\n#{STYLES_TO}"
    end
  end
end
