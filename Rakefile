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
      toolchain: InstantRecord::Compiler.demo_toolchain(fetch: false),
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
  desc "Pack the tools of a toolchain.env (FROM=, or the one this repository builds with) as this platform's archive in pkg/. Pin it with toolchain:pin"
  task :pack do
    require_relative "lib/instant_record/compiler"
    require_relative "lib/instant_record/compiler/toolchain_package"
    from = ENV["FROM"].to_s
    toolchain = from.empty? ? InstantRecord::Compiler.demo_toolchain(fetch: false) : InstantRecord::Compiler::Toolchain.load(File.directory?(from) ? File.join(from, "toolchain.env") : from)
    abort "Name your own tools: FROM=path/to/toolchain.env" if toolchain.is_a?(InstantRecord::Compiler::PackedToolchain)
    InstantRecord::Compiler::ToolchainPackage.new(toolchain: toolchain, out_dir: "pkg/toolchain").build
  rescue InstantRecord::Compiler::BuildError, ArgumentError => e
    abort e.message
  end

  desc "Pin instant_record to the archive toolchain:pack made last"
  task :pin do
    require "json"
    require_relative "lib/instant_record/compiler"
    packed = InstantRecord::Compiler::PackedToolchain
    built = JSON.parse(File.read(Dir["pkg/toolchain/*-#{packed.platform}.tar.gz.json"].max_by { |path| File.mtime(path) } || abort("Run toolchain:pack first.")))
    lock = packed.lock
    # The other platforms' digests are of another version.
    lock = { "version" => built["version"], "platforms" => {} } unless lock["version"] == built["version"]
    lock["platforms"][built["platform"]] = { **built.slice("archive", "digest"), "published" => false }
    File.write(packed::LOCK, "#{JSON.pretty_generate(lock)}\n")
    puts "Pinned #{built['platform']} to #{built['archive']}"
  end

  desc "Fetch the toolchain now, which the first compile does otherwise (FILE=a copy of its archive)"
  task :setup do
    require_relative "lib/instant_record/compiler"
    require_relative "lib/instant_record/compiler/toolchain_setup"
    InstantRecord::Compiler::ToolchainSetup.new(files: [File.expand_path("compiled/toolchain.env", __dir__)], archive: ENV["FILE"]).run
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

  desc "Write the plain-value SwiftUI modifiers from the installed iOS SDK (or from a folder of symbol graphs, with SDK=its version), then audit"
  task :generate, [:graphs] do |_task, args|
    require_relative "lib/instant_record/native/node"
    require_relative "lib/instant_record/native/sdk_generate"
    extraction = InstantRecord::Native::SdkAudit::Extraction
    graphs = extraction.graphs(args[:graphs]) or abort "No Xcode with an iOS SDK here."
    sdk = ENV["SDK"] || extraction.xcrun("--sdk", "iphonesimulator", "--show-sdk-version") or abort "Say which iOS the graphs are of: SDK=27.2"
    InstantRecord::Native::SdkGenerate.run(root: __dir__, graphs: graphs, sdk: sdk)
    ruby "-S", "rake", "native:audit"
  end

  desc "Prove the iOS apps in the simulator and write docs/ios/proof.md: all scenarios, or native:prove[hybrid mac] (native/ios/proof)"
  task :prove, [:scenarios] do |_task, args|
    require_relative "native/ios/proof/lib/runner"
    begin
      passed = Proof::Runner.new(Proof.choose([args[:scenarios], *args.extras].join(" ").split)).run
    rescue Proof::Refused => e
      abort e.message
    end
    abort "Something failed." unless passed
  end

  namespace :prove do
    desc "Write docs/ios/proof.md again from what was recorded, running nothing"
    task :table do
      require_relative "native/ios/proof/lib/runner"
      File.write(Proof::Runner::TABLE, Proof::Results.new(Proof::Runner::RESULTS).markdown)
    end

    desc "Name the scenarios native:prove runs"
    task :list do
      require_relative "native/ios/proof/lib/scenarios"
      Proof::SCENARIOS.each { |one| puts format("%-16s %s%s", one.key, one.title, (" (needs the toolchain)" if one.compiled?)) }
    end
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
