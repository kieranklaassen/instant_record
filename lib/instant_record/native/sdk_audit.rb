require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "vocabulary"

module InstantRecord
  module Native
    # What the installed iOS SDK offers, held against native/ios/coverage.yml,
    # where every View type, modifier and framework is given its place by hand:
    #
    #   bundle exec rake native:audit          # says what is missing, writes docs/ios/coverage.md
    #   bundle exec rake "native:audit[check]" # writes nothing, and fails when something is
    #
    # A development tool: the phone never holds this file.
    module SdkAudit
      KINDS = %w[views modifiers frameworks].freeze

      STATUSES = {
        "covered" => "from Ruby or a page now",
        "view" => "write it in SwiftUI and register the view",
        "add" => "a few lines with `capabilities.add`",
        "target" => "needs an extension target of its own",
        "entitlement" => "the app must carry an entitlement, and some Apple grants only when asked",
        "internal" => "plumbing, nothing to reach",
        "wont" => "left out, for the reason given"
      }.freeze

      # The names a coverage file may claim, each read from its source.
      PARTS = {
        "styled" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/Modifiers.swift",
        "motion" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/Motion.swift",
        "generated" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/GeneratedModifiers.swift",
        "capability" => "native/ios/InstantRecordNative/Sources/InstantRecordNative/StandardCapabilities.swift",
        "page" => "app/helpers/instant_record/native_helper.rb"
      }.freeze

      VIEW = "s:7SwiftUI4ViewP".freeze
      TYPES = %w[swift.struct swift.class swift.enum swift.protocol].freeze

      # The symbols of one SDK, by what they are.
      Symbols = Struct.new(:views, :modifiers, :frameworks, :version, keyword_init: true)

      COVERAGE = "native/ios/coverage.yml".freeze
      PAGE = "docs/ios/coverage.md".freeze
      STYLES_PAGE = "docs/ios/elements.md".freeze
      STYLES_FROM = "<!-- styles: written by rake native:audit from lib/instant_record/native/vocabulary.rb -->".freeze
      STYLES_TO = "<!-- /styles -->".freeze

      module_function

      # Whether nothing is unclassified or untrue. `symbols` is nil where
      # there is no Xcode, and then the file is held to the sources alone.
      def run(root:, check: false, symbols: Extraction.call, out: $stdout)
        coverage = Coverage.load(File.join(root, COVERAGE))
        bad = coverage.problems(root)
        if symbols
          out.puts "iOS #{symbols.version}: #{KINDS.map { |kind| "#{symbols[kind].size} #{kind}" }.join(", ")}"
          out.puts "#{COVERAGE} says iOS #{coverage.sdk}. Set `sdk` once every symbol has its place." if coverage.sdk != symbols.version
          coverage.missing(symbols).each { |kind, names| bad += names.map { |name| "#{kind}: #{name} is not classified" } }
          coverage.stale(symbols).each { |kind, names| names.each { |name| out.puts "note: #{kind}: #{name} is not in this SDK" } }
        else
          out.puts "No Xcode with an iOS SDK here, so the SDK was not read. Checking #{COVERAGE} against the sources only."
        end
        page = File.join(root, PAGE)
        text = Page.write(coverage)
        if !check
          FileUtils.mkdir_p(File.dirname(page))
          File.write(page, text)
        elsif !File.exist?(page) || File.read(page, encoding: "UTF-8") != text
          bad << "#{PAGE} is out of date: run rake native:audit"
        end
        bad += styles(root, check)
        bad.each { |line| out.puts line }
        out.puts bad.empty? ? "Everything has its place." : "#{bad.size} to settle in #{COVERAGE}."
        bad.empty?
      end

      # Holds Vocabulary to the Swift, and the table of styles to it.
      def styles(root, check)
        page = File.join(root, STYLES_PAGE)
        return [] unless File.exist?(page)

        was = File.read(page, encoding: "UTF-8")
        now = was.sub(/#{Regexp.escape(STYLES_FROM)}.*#{Regexp.escape(STYLES_TO)}/m) { styles_table }
        File.write(page, now) unless check
        found = Sources.new(root).vocabulary
        found << "#{STYLES_PAGE} has lost the marks its table stands between" unless was.include?(STYLES_FROM) && was.include?(STYLES_TO)
        found << "#{STYLES_PAGE} is out of date: run rake native:audit" if check && was != now
        found
      end

      def styles_table = "#{STYLES_FROM}\n\n#{Vocabulary.table}\n#{STYLES_TO}"
    end
  end
end

require_relative "sdk_audit/extraction"
require_relative "sdk_audit/coverage"
require_relative "sdk_audit/page"
