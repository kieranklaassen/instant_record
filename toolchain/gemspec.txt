# Built by `bundle exec rake toolchain:gem`, which puts the tools beside a copy
# of this file. Nothing in the gem is Ruby that runs.
Gem::Specification.new do |spec|
  spec.name     = "instant_record-toolchain"
  spec.version  = "0.1.0"
  spec.authors  = ["Kieran Klaassen"]
  spec.email    = ["kieranklaassen@gmail.com"]
  spec.summary  = "The compilers InstantRecord builds Rails apps with"
  spec.description = "Spinel, Roundhouse, SQLite's amalgamation and the web build's packages, for one platform. instant_record checks their digest."
  spec.homepage = "https://github.com/kieranklaassen/instant_record"
  spec.licenses = ["MIT", "Apache-2.0", "MPL-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "blessing"]
  spec.metadata = { "source_code_uri" => spec.homepage, "rubygems_mfa_required" => "true" }
  spec.required_ruby_version = ">= 3.3"
  spec.platform = ENV.fetch("INSTANT_RECORD_TOOLCHAIN_PLATFORM", "ruby")
  # Holds no Ruby: nothing of the gem is ever loaded.
  spec.require_paths = ["licenses"]
  spec.files = Dir.glob("**/*", File::FNM_DOTMATCH, base: __dir__).select { |path| File.file?(File.join(__dir__, path)) }
                  .reject { |path| path.end_with?(".gemspec", ".gem") }.sort
end
