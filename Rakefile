require "bundler/gem_tasks"
require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/**/*_test.rb"]
end

desc "Compile the demo app to a static browser site in compiled/web/dist"
task :compile do
  require_relative "lib/instant_record/compiler"
  InstantRecord::Compiler.build_demo
end

namespace :compile do
  desc "Compile the demo app as a native library (optional target: iphonesimulator or iphoneos)"
  task :native, [:target] do |_task, args|
    require_relative "lib/instant_record/compiler"
    InstantRecord::Compiler.build_demo_native(target: args[:target])
  end

  desc "Verify compiled/toolchain.env for a target (wasm, native, iphonesimulator, iphoneos)"
  task :doctor, [:target] do |_task, args|
    require_relative "lib/instant_record/compiler"
    report = InstantRecord::Compiler.doctor(
      toolchain: InstantRecord::Compiler.demo_toolchain,
      target: args[:target] || :wasm,
      web_dir: File.expand_path("compiled/web", __dir__)
    )
    puts report
    abort "Toolchain check failed." unless report.ok?
  rescue InstantRecord::Compiler::BuildError => e
    abort e.message
  end
end

namespace :toolchain do
  tools = lambda do
    require_relative "lib/instant_record/compiler"
    require_relative "lib/instant_record/compiler/toolchain_package"
    require_relative "lib/instant_record/compiler/toolchain_setup"
    from = ENV["FROM"].to_s
    from = File.join(from, "toolchain.env") if File.directory?(from)
    from.empty? ? InstantRecord::Compiler.demo_toolchain : InstantRecord::Compiler::Toolchain.load(from)
  end

  desc "Build the instant_record-toolchain gem in pkg/ from a toolchain.env (FROM=, or the one this repository builds with). Pin it with toolchain:pin"
  task :gem do
    toolchain = tools.call
    InstantRecord::Compiler::ToolchainPackage.new(toolchain: toolchain, out_dir: "pkg/toolchain").build
  rescue InstantRecord::Compiler::BuildError, ArgumentError => e
    abort e.message
  end

  desc "Build the gem of no platform, which holds no tools and lets a lockfile with other platforms resolve"
  task :empty_gem do
    require_relative "lib/instant_record/compiler"
    require_relative "lib/instant_record/compiler/toolchain_package"
    InstantRecord::Compiler::ToolchainPackage.new(toolchain: nil, out_dir: "pkg/toolchain").build
  end

  desc "Pin instant_record to the gem toolchain:gem built last"
  task :pin do
    require_relative "lib/instant_record/compiler"
    require_relative "lib/instant_record/compiler/toolchain_package"
    built = JSON.parse(File.read("pkg/toolchain/stage-#{InstantRecord::Compiler::ToolchainGem.platform}/toolchain.json"))
    lock = InstantRecord::Compiler::ToolchainGem.lock
    # The other platforms' digests are of another version.
    lock = { "version" => built["version"], "platforms" => {} } unless lock["version"] == built["version"]
    lock["platforms"][built["platform"]] = built["digest"]
    File.write(InstantRecord::Compiler::ToolchainGem::LOCK, "#{JSON.pretty_generate(lock)}\n")
    puts "Pinned #{built['platform']} to #{built['digest']}"
  end

  desc "Make the toolchain ready: install GEM=file.gem, or build it FROM=toolchain.env, and fetch what is fetched once"
  task :setup do
    require_relative "lib/instant_record/compiler"
    require_relative "lib/instant_record/compiler/toolchain_setup"
    InstantRecord::Compiler::ToolchainSetup.new(files: [File.expand_path("compiled/toolchain.env", __dir__)], gem_file: ENV["GEM"], from: ENV["FROM"]).run
  rescue InstantRecord::Compiler::BuildError, ArgumentError => e
    abort e.message
  end
end

desc "Open a prebuilt demo in a browser, offline (SITE=folder or ARCHIVE=file; by default compiled/web/dist)"
task :try do
  require_relative "lib/instant_record/try"
  built = File.expand_path("compiled/web/dist", __dir__)
  InstantRecord::Try.run(site: ENV["SITE"] || (built if !ENV["ARCHIVE"] && File.directory?(built)))
rescue InstantRecord::Try::Error, InstantRecord::Compiler::BuildError => e
  abort e.message
end

desc "Pack compiled/web/dist (or SITE=) as the archive instant_record:try opens, in pkg/"
task "try:archive" do
  require_relative "lib/instant_record/try"
  path = InstantRecord::Try.pack(site: ENV["SITE"] || File.expand_path("compiled/web/dist", __dir__), out: "pkg/#{InstantRecord::Try::ARCHIVE_NAME}")
  puts "#{path} (#{File.size(path)} bytes, SHA-256 #{Digest::SHA256.file(path).hexdigest})"
rescue InstantRecord::Try::Error => e
  abort e.message
end

namespace :native do
  desc "Hold the installed iOS SDK against native/ios/coverage.yml and write docs/ios/coverage.md (native:audit[check] writes nothing and fails on what is not classified)"
  task :audit, [:mode] do |_task, args|
    abort "native:audit takes check, or nothing." unless [nil, "check"].include?(args[:mode])
    require_relative "lib/instant_record/native/sdk_audit"
    check = args[:mode] == "check"
    settled = InstantRecord::Native::SdkAudit.run(root: __dir__, check: check)
    abort "iOS SDK audit failed." if check && !settled
  end
end

namespace :instant_record do
  desc "Run headless dual-runtime parity checks across CRuby, compiled app.wasm (Node AppHost), and Native C ABI (Fiddle)"
  task :verify_parity do
    $LOAD_PATH.unshift(File.expand_path("lib", __dir__))
    require "active_record"
    require "instant_record"
    require "instant_record/testing"
    InstantRecord::Testing.verify_parity(root: __dir__)
  rescue StandardError => e
    raise unless defined?(InstantRecord::Testing::Error) && e.is_a?(InstantRecord::Testing::Error)

    abort e.message
  end

  desc "Run deterministic seeded multi-client chaos simulation across CRuby, compiled app.wasm, and Native C ABI"
  task :chaos do
    $LOAD_PATH.unshift(File.expand_path("lib", __dir__))
    require "active_record"
    require "instant_record"
    require "instant_record/testing"
    InstantRecord::Testing.run_chaos(root: __dir__)
  rescue StandardError => e
    raise unless defined?(InstantRecord::Testing::Error) && e.is_a?(InstantRecord::Testing::Error)

    abort e.message
  end
end

task default: :test
