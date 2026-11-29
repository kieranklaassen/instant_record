require_relative "packed_toolchain"

module InstantRecord
  class Compiler
    # instant_record:setup. Fetches what a compile would, ahead of it: for CI,
    # for an image, or before a journey.
    class ToolchainSetup
      # archive: a copy of the toolchain's archive, held to the pinned SHA-256.
      def initialize(files: [], archive: nil, out: $stdout)
        @files = files
        @archive = archive.to_s.empty? ? nil : File.expand_path(archive.to_s)
        @out = out
      end

      def run
        packed = PackedToolchain.fetch(file: @archive) if @archive
        toolchain = Toolchain.resolve(files: @files)
        toolchain.check!
        missing = toolchain.doctor(target: :native).checks.reject(&:ok?)
        raise BuildError, missing.map { |check| "#{check.name}: #{check.detail}" }.join("\n") if missing.any?

        toolchain.fetch_downloads
        @out.puts "It was unpacked, and is not used while #{toolchain.path} is there." if packed && !toolchain.is_a?(PackedToolchain)
        browser = toolchain.doctor(target: :wasm).checks.reject(&:ok?)
        @out.puts "A browser build also needs:", browser.map { |check| "  #{check.name}: #{check.detail}" } if browser.any?
        @out.puts "Ready#{' for native builds' if browser.any?}: #{toolchain.describe}, digest #{toolchain.identity['digest']}"
        toolchain
      end
    end
  end
end
