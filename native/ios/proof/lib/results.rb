require "json"
require "time"

module Proof
  # What happened the last time each check ran, kept in results.json, and the
  # table written from it. Nobody edits either by hand.
  class Results
    STATES = %w[pass fail not_run].freeze

    def initialize(file)
      @file = file
      @rows = File.file?(file) ? JSON.parse(File.read(file)) : []
    end

    attr_reader :rows

    # A check that did not run says so in place of what it said before: the
    # last pass was another commit's.
    def record(scenario:, check:, device:, os:, state:, commit:, note: nil, at: Time.now.utc)
      raise ArgumentError, "#{state} is no result" unless STATES.include?(state)

      row = { "scenario" => scenario, "check" => check, "device" => device, "os" => os, "date" => at.strftime("%Y-%m-%d"), "commit" => commit, "state" => state }
      row["note"] = note.to_s.gsub(/\s+/, " ").strip[0, 240] if note && !note.to_s.strip.empty?
      @rows.reject! { |old| same?(old, row) }
      @rows << row
      row
    end

    # Keep rows for unlisted scenarios. For listed scenarios, keep only current checks.
    def save(scenarios = SCENARIOS)
      @rows.select! do |row|
        scenario = scenarios.find { |one| one.key == row["scenario"] }
        scenario.nil? || scenario.checks.include?(row["check"])
      end
      @rows.sort_by! { |row| row.values_at("scenario", "device", "check").map(&:to_s) }
      File.write(@file, JSON.pretty_generate(@rows) + "\n")
    end

    # Every check there is, with what is known of it.
    def table(scenarios = SCENARIOS)
      scenarios.flat_map do |scenario|
        known = @rows.select { |row| row["scenario"] == scenario.key }
        devices = scenario.devices | known.map { |row| row["device"] }
        devices.flat_map do |device|
          scenario.checks.map do |check|
            row = known.find { |one| one["device"] == device && one["check"] == check }
            [scenario, row || { "check" => check, "device" => device, "state" => "not_run", "note" => "never run" }]
          end
        end
      end
    end

    def markdown(scenarios = SCENARIOS)
      lines = table(scenarios)
      counts = STATES.map { |state| [state, lines.count { |_, row| row["state"] == state }] }.to_h
      out = +"# What was proven, and where\n\n"
      out << "Written by `bundle exec rake native:prove` from `native/ios/proof/results.json`. Do not edit it. Each line is the last run of one check, and a check that has not run says so. [How to run them](../../native/ios/proof/README.md).\n\n"
      out << "#{counts["pass"]} passed, #{counts["fail"]} failed, #{counts["not_run"]} did not run. A commit with a `+` had changes that were not committed.\n\n"
      commits = lines.filter_map { |_, row| row["commit"] }.uniq
      out << "The checks are of #{commits.size} commits: #{commits.join(", ")}. What came after a line's commit was not seen by it.\n\n" if commits.size > 1
      out << "Nothing here ran on a real iPhone unless a line names one. A check that passed was seen in that place, on that commit, and no more than that.\n"
      scenarios.each do |scenario|
        out << "\n## #{scenario.title}\n\n`#{scenario.key}`. "
        out << (scenario.compiled? ? "Needs the compiler toolchain." : "Needs no toolchain: its Ruby screens are asked of the server.")
        out << "\n\n| Check | Device | OS | Date | Commit | Result |\n|---|---|---|---|---|---|\n"
        lines.select { |one, _| one.key == scenario.key }.each do |_, row|
          said = { "pass" => "pass", "fail" => "**fail**", "not_run" => "not run" }.fetch(row["state"])
          said += ": #{row["note"].gsub("|", "\\|").gsub("<", "&lt;")}" if row["note"]
          out << "| #{Results.words(row["check"])} | #{row["device"]} | #{row["os"] || ""} | #{row["date"] || ""} | #{row["commit"] || ""} | #{said} |\n"
        end
      end
      out
    end

    # testARowIsWritten => "A row is written"
    def self.words(check)
      check.delete_prefix("test").gsub(/(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])/, " ").capitalize
        .gsub(/\bswift ui\b/i, "SwiftUI").gsub(/\bruby\b/, "Ruby").gsub(/\bmac\b/, "Mac")
    end

    private

    def same?(one, other) = %w[scenario check device].all? { |key| one[key] == other[key] }
  end
end
