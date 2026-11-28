require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"
require_relative "toolchain"
require_relative "toolchain_gem"
require_relative "toolchain_package"

module InstantRecord
  class Compiler
    # instant_record:setup. Makes the toolchain ready to compile: installs a gem
    # file it is given, or builds one from tools it is given, and fetches what
    # is fetched once. With neither it says what to do.
    class ToolchainSetup
      def initialize(files: [], gem_file: nil, from: nil, out: $stdout)
        @files = files
        @gem_file = presence(gem_file)
        @from = presence(from)
        @out = out
      end

      # The tools a folder, or a toolchain.env in it, names.
      def self.tools(from)
        Toolchain.load(File.directory?(from) ? File.join(from, "toolchain.env") : from)
      end

      def run
        if @gem_file
          install(@gem_file)
        elsif @from
          Dir.mktmpdir { |dir| install(ToolchainPackage.new(toolchain: self.class.tools(@from), out_dir: dir, out: @out).build) }
        end

        toolchain = find
        toolchain.check!
        missing = toolchain.doctor(target: :native).checks.reject(&:ok?)
        raise BuildError, missing.map { |check| "#{check.name}: #{check.detail}" }.join("\n") if missing.any?

        toolchain.fetch_downloads
        @out.puts "The gem is installed, and not used while #{toolchain.path} is there." if (@gem_file || @from) && !toolchain.is_a?(ToolchainGem)
        browser = toolchain.doctor(target: :wasm).checks.reject(&:ok?)
        @out.puts "A browser build also needs:", browser.map { |check| "  #{check.name}: #{check.detail}" } if browser.any?
        @out.puts "Ready#{' for native builds' if browser.any?}: #{toolchain.describe}, digest #{toolchain.identity['digest']}"
        toolchain
      end

      private

      def find
        Toolchain.find(files: @files) || raise(Toolchain::Missing, guidance)
      rescue ToolchainGem::Refused => e
        raise ToolchainGem::Refused, "#{e.message}\n\n#{guidance}"
      end

      # A copy is checked and that copy installed. RubyGems runs nothing of a gem
      # whose every file is in the pinned list and that names nothing to run.
      def install(path)
        raise BuildError, "No gem at #{path}" unless File.file?(path)

        Dir.mktmpdir do |dir|
          copy = File.join(dir, File.basename(path))
          FileUtils.cp(path, copy)
          inspect_gem(copy, File.join(dir, "files"), path)
          output, status = Open3.capture2e({ "RUBYOPT" => nil }, Gem.ruby, "-S", "gem", "install", "--local", "--no-document", "--force", copy)
          raise BuildError, "gem install failed:\n#{output}" unless status.success?

          @out.puts output.lines.grep(/Successfully/).join
        end
        Gem::Specification.reset
      rescue Gem::Package::Error => e
        raise BuildError, "#{path} is not a whole gem: #{e.message}"
      end

      def inspect_gem(copy, files, path)
        spec = Gem::Package.new(copy).spec
        raise BuildError, "#{path} is #{spec.name}, not #{ToolchainGem::NAME}" unless spec.name == ToolchainGem::NAME

        Gem::Package.new(copy).extract_files(files)
        toolchain = ToolchainGem.open(files)
        data = toolchain.data
        runs = spec.extensions + spec.executables + spec.dependencies.map(&:name)
        runs += spec.require_paths - ["licenses"]
        raise BuildError, "#{path} names #{runs.first}, which a toolchain does not: it is not installed" if runs.any?
        unless spec.version.to_s == data["version"] && spec.platform.to_s == Gem::Platform.new(data["platform"]).to_s
          raise BuildError, "#{path} says #{spec.version} #{spec.platform}, and holds #{data['version']} #{data['platform']}"
        end

        wrong = toolchain.altered + unlisted(files, data)
        raise BuildError, "#{path} is not as it was built: #{wrong.first(3).join('; ')}. It is not installed." if wrong.any?
      end

      def unlisted(dir, data)
        present = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).reject { |rel| File.directory?(File.join(dir, rel)) && !File.symlink?(File.join(dir, rel)) }
        (present - data["files"].map(&:first) - [ToolchainGem::FILE]).map { |rel| "#{rel} is not listed" }
      end

      def guidance
        command = Toolchain.setup_command
        <<~TEXT
          No compiler toolchain, and no gem or tools to make one from were given.

            #{command} GEM=path/to/#{ToolchainGem::NAME}-#{ToolchainPackage::VERSION}-#{ToolchainGem.platform}.gem
            #{command} FROM=path/to/toolchain.env    (packs tools you built: compiled/README.md)

          #{ToolchainGem::NAME} is not on rubygems.org yet. Once it is, this is all of it:

            gem "#{ToolchainGem::NAME}", "#{ToolchainPackage::VERSION}", require: false, group: :development
        TEXT
      end

      def presence(value)
        value.to_s.empty? ? nil : File.expand_path(value.to_s)
      end
    end
  end
end
