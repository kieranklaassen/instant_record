require "test_helper"
require "open3"
require "tmpdir"

class ToolchainTasksTest < ActiveSupport::TestCase
  ROOT = File.expand_path("..", __dir__)

  test "instant_record:setup with nothing aborts with what to give it" do
    out, status = task("instant_record:setup", { "INSTANT_RECORD_TOOLCHAIN_OFFLINE" => "1" })
    refute status.success?
    assert_match(/toolchain.env|could not be fetched/, out)
    refute_includes out, ".rake:"
  end

  test "instant_record:try with nothing aborts and says the archive is not published" do
    out, status = task("instant_record:try")
    refute status.success?
    assert_includes out, "not published yet"
    refute_includes out, ".rake:"
  end

  test "the command needs no Rails and no bundle" do
    out, status = Open3.capture2e(clean, RbConfig.ruby, "-I#{ROOT}/lib", "#{ROOT}/exe/instant_record_try")
    refute status.success?
    assert_includes out, "not published yet"
  end

  test "instant_record:doctor reports version, source and digest" do
    Dir.mktmpdir do |dir|
      env = File.join(dir, "toolchain.env")
      File.write(env, "SPINEL_HOME=#{dir}\n")
      out, status = task("instant_record:doctor", { "INSTANT_RECORD_TOOLCHAIN" => env }, file: "instant_record.rake")
      refute status.success?
      assert_match(/version own tools, source env: #{Regexp.escape(env)}, digest \h{64}/, out)
    end
  end

  private

  # Of this process: no Bundler, and no gem that may be installed here.
  def clean
    %w[INSTANT_RECORD_TOOLCHAIN INSTANT_RECORD_TOOLCHAIN_MIRROR SITE ARCHIVE FILE RUBYOPT RAKEOPT].to_h { |name| [name, nil] }
  end

  def task(name, env = {}, file: "instant_record_toolchain.rake")
    Dir.mktmpdir do |dir|
      script = <<~RUBY
        $LOAD_PATH.unshift("#{ROOT}/lib")
        require "rake"
        require "pathname"
        require "active_support"
        require "active_support/core_ext/object/blank"
        require "active_support/ordered_options"
        require "instant_record"
        require "instant_record/compiler"
        ENV["XDG_CACHE_HOME"] = "#{dir}/cache"
        InstantRecord.define_singleton_method(:syncable_models) { [] }
        module Rails
          def self.root = Pathname(#{dir.inspect})
          def self.application
            config = Struct.new(:instant_record, :paths).new(ActiveSupport::OrderedOptions.new, { "db/migrate" => Struct.new(:existent).new([]) })
            Struct.new(:config) { def eager_load! = nil }.new(config)
          end
        end
        Dir.mkdir("#{dir}/config")
        File.write("#{dir}/config/routes.rb", "")
        Rake::Task.define_task(:environment)
        load "#{ROOT}/lib/tasks/#{file}"
        Rake::Task[#{name.inspect}].invoke
      RUBY
      Open3.capture2e(clean.except("RUBYOPT").merge(env), RbConfig.ruby, "-W0", "-e", script)
    end
  end
end
