require_relative "release"

module InstantRecord
  module Native
    # Who is offered which release: one signed list for each channel, beside
    # the releases themselves. Nothing here knows the phones. Each works out
    # from its own random install id whether it is among the first.
    #
    #   stages = ReleaseStages.new(out: "public/native_release", key: File.read(…))
    #   stages.offer(number, percent: 10)              # to some phones of "stable"
    #   stages.offer(number, percent: 100)             # to all of them
    #   stages.recall(number)                          # from every channel
    #
    # A list has a sequence that only rises, and a date it is good until. A
    # phone takes no list older than one it has seen, and none after its date.
    class ReleaseStages
      CHANNEL = /\A[a-z0-9][a-z0-9-]{0,31}\z/
      # What an app must know to read one (Releases.version).
      REQUIRES = 2
      DAYS = 90
      # A phone at the first of these still finds the one before.
      KEPT = 5

      # Whether a phone with this install id is among the first `percent`. The
      # number is part of it, so that the same phones are not always first, and
      # a phone that was in stays in as the share grows.
      def self.among?(install, number, percent)
        Digest::SHA256.digest("#{install}:#{number}").unpack1("N") % 100 < percent
      end

      def initialize(out:, key:, now: Time.now)
        @out = File.expand_path(out)
        @key = OpenSSL::PKey.read(key)
        @now = now.to_i
      end

      def channels
        Dir.children(File.join(@out, "channels")).grep(/\.json\z/).map { |name| name.delete_suffix(".json") }.grep(CHANNEL).sort
      rescue Errno::ENOENT
        []
      end

      # A channel's list as it stands. One that is there and was signed by
      # another key, or is damaged, is not written over: what it recalls would
      # be forgotten.
      def list(channel)
        raise ArgumentError, "A channel's name has small letters, digits and dashes: #{channel}" unless channel.match?(CHANNEL)
        return unless File.file?(path(channel))

        list = Release.read(path(channel), @key)
        raise ArgumentError, "#{path(channel)} was not signed by this key" unless list && list["kind"] == "stages" && list["channel"] == channel

        list
      end

      # The newest release a channel offers and has not recalled.
      def latest(channel)
        list(channel)&.fetch("releases")&.map { |entry| entry["number"] }&.max
      end

      # A release by its number, as it was signed.
      def release(number) = Release.read(File.join(@out, "lists", "#{Integer(number)}.json"), @key)

      # Whether a number could be one that is on phones. One from before there
      # were channels has no list here, and is older than all that have.
      def known?(number)
        first = Dir.children(File.join(@out, "lists")).filter_map { |name| name[/\A(\d+)\.json\z/, 1]&.to_i }.min
        !release(number).nil? || (number.positive? && first && number < first)
      rescue Errno::ENOENT
        false
      end

      def offer(number, channel: "stable", percent: 100)
        number = Integer(number)
        percent = Integer(percent)
        raise ArgumentError, "A percentage is from 1 to 100: #{percent}" unless (1..100).cover?(percent)

        release = release(number) or raise ArgumentError, "There is no release #{number} signed by this key in #{@out}/lists"
        raise ArgumentError, "Release #{number} was recalled. A number only rises: sign it again for a new one" if recalled.include?(number)

        entries = (list(channel)&.fetch("releases") || []).reject { |entry| entry["number"] == number }
        entries << { "number" => number, "percent" => percent, "requires" => release["requires"] }
        entries = entries.sort_by { |entry| -entry["number"] }
        # What all phones are offered stays, however many are tried after it.
        write(channel, entries.first(KEPT) | [entries.find { |entry| entry["percent"] == 100 }].compact)
        # The list for apps that name no channel has no shares.
        everyone if channel == "stable"
        list(channel)
      end

      # Phones that have it leave it at the next check. It is never offered
      # again, in any channel.
      def recall(number)
        number = Integer(number)
        raise ArgumentError, "No channel is published in #{@out}, so no phone could read of it" if channels.empty?
        raise ArgumentError, "There is no release #{number} signed by this key in #{@out}/lists" unless known?(number)

        all = recalled | [number]
        channels.each { |channel| write(channel, list(channel)["releases"].reject { |entry| entry["number"] == number }, all) }
        everyone
      end

      # Sign each again as it stands, so that it is good for longer.
      def renew = channels.each { |channel| write(channel, list(channel)["releases"]) }

      # In every channel, what any of them recalls.
      def recalled = channels.flat_map { |channel| list(channel)["recalled"] }.uniq.sort

      private

      def path(channel) = File.join(@out, "channels", "#{channel}.json")

      def write(channel, releases, recalled = self.recalled)
        before = list(channel)
        # A list signed once by a clock that was ahead is not gone back from: a
        # phone that read it takes none that ends before it was signed.
        issued = [@now, before&.fetch("issued") || 0].max
        list = {
          "kind" => "stages", "requires" => REQUIRES, "channel" => channel,
          "sequence" => [(before&.fetch("sequence") || 0) + 1, @now].max,
          "issued" => issued, "until" => issued + DAYS * 86_400,
          "releases" => releases, "recalled" => recalled
        }
        Release.replace(path(channel), Release.sign(JSON.generate(list), @key))
      end

      # `release.json`: the newest that all phones of "stable" are offered. Once
      # none is, there is none, and an app that has it keeps it.
      def everyone
        # With no stable list none is offered to all, and a recall still counts.
        return if channels.empty?

        file = File.join(@out, Release::LIST)
        number = (list("stable")&.fetch("releases") || []).select { |entry| entry["percent"] == 100 }.map { |entry| entry["number"] }.max
        if number
          FileUtils.cp(File.join(@out, "lists", "#{number}.json"), "#{file}.tmp")
          File.rename("#{file}.tmp", file)
        elsif File.file?(file) && (now = Release.read(file, @key)) && recalled.include?(now["number"])
          FileUtils.rm_f(file)
        end
      end
    end
  end
end
