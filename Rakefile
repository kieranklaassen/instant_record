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
  end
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
