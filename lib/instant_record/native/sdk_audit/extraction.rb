require "set"

module InstantRecord
  module Native
    module SdkAudit
      # Reads the JSON `swift-symbolgraph-extract` wrote. Takes parsed graphs,
      # and starts nothing.
      module Graph
        module_function

        # Every public type that is a View and is not deprecated on iOS. One
        # inside another is named with it: "ButtonStyleConfiguration.Label".
        def views(graphs)
          conforming = Set.new
          graphs.each do |graph|
            graph.fetch("relationships", []).each do |one|
              conforming << one["source"] if one["kind"] == "conformsTo" && one["target"] == VIEW
            end
          end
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
    end
  end
end
