require "digest"
require "fileutils"
require "openssl"
require "base64"
require_relative "tools"

module Proof
  # A working copy of one of the kept Rails apps, outside git: its bundle, its
  # database, the Xcode projects the generator writes, and what is compiled.
  class Workspace
    REPO = File.expand_path("../../..", ROOT)
    LOCK = ENV.fetch("PROOF_LOCK", "/tmp/ir-compile.lock")
    attr_reader :path, :log, :name

    # What a compile here would use, when it is there: it is not fetched for this.
    def self.toolchain
      return @toolchain if defined?(@toolchain)

      require File.join(REPO, "lib/instant_record/compiler")
      @toolchain = InstantRecord::Compiler::Toolchain.find(files: [File.join(REPO, "compiled/toolchain.env")])
    rescue InstantRecord::Compiler::BuildError
      @toolchain = nil
    end

    # `edition` is another copy of the same app, with another word on its page.
    def initialize(name, out: $stdout, edition: nil)
      @name, @out, @edition = name, out, edition
      @base = File.join(REPO, "tmp/proof")
      @path = File.join(@base, [name, edition].compact.join("-"))
      @log = File.join(@base, "logs", "#{File.basename(@path)}.log")
      @generated = {}
      FileUtils.mkdir_p(File.dirname(@log))
    end

    def env
      { "INSTANT_RECORD_PATH" => REPO, "BUNDLE_GEMFILE" => File.join(@path, "Gemfile"), "RAILS_ENV" => "development", "RBENV_VERSION" => RUBY_VERSION }
    end

    def prepare
      return if @ready

      FileUtils.mkdir_p(@path)
      # What was compiled stays. All else is as it is kept.
      Dir.children(@path).reject { |entry| entry == "tmp" }.each { |entry| FileUtils.rm_rf(File.join(@path, entry)) }
      FileUtils.cp_r(File.join(ROOT, "apps", @name, "."), @path)
      Dir[File.join(@path, "native/ios/*/*UITests")].each { |tests| FileUtils.cp(File.join(ROOT, "support/Support.swift"), tests) }
      if @edition
        page = File.join(@path, "app/views/products/_edition.html.erb")
        File.write(page, File.read(page).sub("Edition one", "Edition #{@edition}"))
      end
      FileUtils.mkdir_p([File.join(@path, "storage"), File.join(@path, "log"), File.join(@path, "public")])
      tell "Preparing #{@name}"
      Sh.run!("bundle", "check", log: @log, env: env, chdir: @path) rescue Sh.run!("bundle", "install", log: @log, env: env, chdir: @path)
      rails("db:migrate")
      @ready = true
    end

    # The database as it begins.
    def seed
      FileUtils.rm_f(Dir[File.join(@path, "storage/proof.sqlite3*")])
      # A shell is built from a database, and is wrong for the next.
      FileUtils.rm_rf([File.join(@path, "storage/instant_record"), File.join(@path, "public/native_release")])
      rails("db:migrate")
      rails("db:seed") if File.file?(File.join(@path, "db/seeds.rb"))
    end

    def rails(*arguments, env: {}) = Sh.run!("bin/rails", *arguments, log: @log, env: self.env.merge(env), chdir: @path)

    # The app's Xcode project, by the generator. The kept Swift files and UI
    # tests lie in its folder already, since the project lists what it finds.
    def generate(arguments)
      prepare
      @generated[arguments] ||= begin
        tell "Generating #{arguments.join(" ")}"
        rails("generate", "instant_record:ios", *arguments, "--force", "--bundle-id", bundle(arguments.first))
        true
      end
    end

    def bundle(app) = "#{ENV.fetch("BUNDLE_PREFIX", "com.example.proof")}.#{app}"
    def project(app) = File.join(@path, "native/ios/#{app}/#{app}.xcodeproj")
    def derived = File.join(@base, "derived")
    def site = File.join(@path, "tmp/instant_record/compiled/web/dist")

    # Compiled once for what is in the app and the gem, one build at a time on
    # this Mac.
    def compile(target)
      prepare
      done = File.join(@path, "tmp/compiled-#{target}")
      digest = sources
      return if File.file?(done) && File.read(done) == digest && compiled?(target)

      FileUtils.rm_f(done)
      FileUtils.mkdir_p(File.dirname(done))
      tell "Compiling #{File.basename(@path)} for #{target}, when the lock is free"
      task = target == "wasm" ? ["instant_record:compile"] : ["instant_record:native[#{target}]"]
      Sh.run!("lockf", "-k", LOCK, "bin/rails", *task, log: @log, env: env.merge("INSTANT_RECORD_TOOLCHAIN" => env_file), chdir: @path, seconds: 4 * 3600)
      raise Trouble, "The compiler left nothing for #{target}" unless compiled?(target)

      File.write(done, digest)
    end

    # A release of this copy's site, published where `server`'s app serves it.
    # With `broken`, its WebAssembly is damaged before it is signed.
    def release(number:, key:, into:, broken: false)
      require File.join(REPO, "lib/instant_record/native/release")
      from = site
      if broken
        from = File.join(@path, "tmp/broken")
        FileUtils.rm_rf(from)
        FileUtils.cp_r(site, from)
        wasms = Dir[File.join(from, "**/*.wasm")]
        raise Trouble, "The compiled site has no WebAssembly" if wasms.empty?

        wasms.each { |file| File.binwrite(file, "this is not WebAssembly") }
      end
      InstantRecord::Native::Release.new(site: from, out: File.join(into, "public/native_release"), key: key, number: number).write
    end

    def tell(words) = @out.puts("  #{words}")

    private

    def compiled?(target)
      target == "wasm" ? File.file?(File.join(site, "index.html")) : Dir[File.join(@path, "tmp/instant_record/compiled/.build-native/#{target}/*.a")].any?
    end

    def sources
      files = Dir[File.join(ROOT, "apps", @name, "{app,config,db}/**/*")] + Dir[File.join(REPO, "{lib,app,compiled/pipeline,compiled/web/src,sig}/**/*")] + Dir[File.join(REPO, "compiled/web/*.{html,js,json}")]
      files.select { |file| File.file?(file) }.sort.reduce(Digest::SHA256.new) { |all, file| all << file << Digest::SHA256.file(file).hexdigest }.hexdigest + @edition.to_s + tools
    end

    # The compilers themselves, by what is in them.
    def tools = self.class.toolchain.identity.to_s

    # A file of one's own. Packed tools are found by each build.
    def env_file
      path = self.class.toolchain.path
      path if path.end_with?(".env")
    end
  end
end
