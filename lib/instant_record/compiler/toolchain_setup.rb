require "fileutils"
require "json"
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

      def run
        if @gem_file
          install(@gem_file)
        elsif @from
          Dir.mktmpdir { |dir| install(ToolchainPackage.new(toolchain: Toolchain.load(env_file(@from)), out_dir: dir, out: @out).build) }
        end

        toolchain = Toolchain.find(files: @files)
        raise Toolchain::Missing, guidance unless toolchain

        toolchain.check!
        toolchain.fetch_downloads
        @out.puts "Ready: #{toolchain.describe}, digest #{toolchain.identity['digest']}"
        toolchain
      end

      private

      # Checked before RubyGems runs: a gem of another name or digest is not installed.
      def install(path)
        raise BuildError, "No gem at #{path}" unless File.file?(path)

        spec = Gem::Package.new(path).spec
        raise BuildError, "#{path} is #{spec.name}, not #{ToolchainGem::NAME}" unless spec.name == ToolchainGem::NAME
        raise BuildError, "#{path} would run code when installed, which a toolchain does not" if spec.extensions.any?

        Dir.mktmpdir do |dir|
          Gem::Package.new(path).extract_files(dir)
          ToolchainGem.open(dir).check!
        end
        output, status = Open3.capture2e({ "RUBYOPT" => nil }, Gem.ruby, "-S", "gem", "install", "--local", "--no-document", "--force", path)
        raise BuildError, "gem install failed:\n#{output}" unless status.success?

        @out.puts output.lines.grep(/Successfully/).join
        Gem::Specification.reset
      rescue Gem::Package::Error => e
        raise BuildError, "#{path} is not a whole gem: #{e.message}"
      end

      def env_file(from)
        File.directory?(from) ? File.join(from, "toolchain.env") : from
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
