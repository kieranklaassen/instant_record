namespace :instant_record do
  desc "Fetch the compiler toolchain now, which the first compile does otherwise (FILE=a copy of its archive)"
  task :setup do
    require "instant_record/compiler"
    require "instant_record/compiler/toolchain_setup"
    InstantRecord::Compiler::ToolchainSetup.new(
      files: [Rails.root.join("config/instant_record_toolchain.env").to_s], archive: ENV["FILE"]
    ).run
  rescue InstantRecord::Compiler::BuildError, ArgumentError => e
    abort e.message
  end

  desc "Open a prebuilt demo in a browser, offline and with no toolchain (SITE=folder or ARCHIVE=file, PORT=, OPEN=0)"
  task :try do
    require "instant_record/try"
    InstantRecord::Try.run
  rescue InstantRecord::Try::Error, InstantRecord::Compiler::BuildError => e
    abort e.message
  end
end
