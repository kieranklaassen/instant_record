require "open3"
require "pathname"
require "shellwords"
require_relative "release_stages"
require_relative "ship/classifier"
require_relative "ship/marker"

module InstantRecord
  module Native
    # How what changed since it was last shipped reaches a phone, and the steps
    # to it that this machine can take. It deploys nothing and uploads nothing:
    # it says how.
    #
    #   ship = Ship.new(root: Rails.root, staged: […], …)
    #   ship.decide           # a Decision: its route, reasons and commands
    #   ship.fill_built(n)    # `built:` in the app's Swift
    class Ship
      class Refused < ArgumentError; end

      Decision = Struct.new(:route, :places, :first, keyword_init: true) do
        def to_s
          lines = []
          if first
            lines << "Nothing was shipped before that #{Marker::FILE} knows of, so this is an App Store build."
          elsif places.empty?
            lines << "Nothing changed since it was last shipped."
          end
          places.group_by(&:route).sort_by { |route, _| -Classifier::ROUTES.index(route) }.each do |route, group|
            lines << "#{NAMES[route]}:"
            group.sort_by(&:path).first(40).each { |place| lines << "  #{place.path}: #{place.why}" }
            lines << "  and #{group.size - 40} more" if group.size > 40
          end
          lines << "Decision: #{NAMES[route].downcase}." if route
          lines.join("\n")
        end
      end

      NAMES = { none: "Nothing to ship", deploy: "A deploy", release: "A signed release", build: "An App Store build" }.freeze
      # Where `built:` is given to Releases, in Swift that is no comment.
      BUILT = /(\bReleases\((?:[^()]|\([^()]*\))*?\bbuilt:\s*)(\d[\d_]*)/
      RELEASES = /=\s*(?:InstantRecordNative\.)?Releases\(/

      attr_reader :root, :marker

      # - staged: the app's files its pages on the device are made of, or nil
      #   when that is all of them, or is not known.
      def initialize(root:, staged: nil, screens: nil, rules: nil)
        @root = File.realpath(root.to_s)
        @marker = Marker.new(@root)
        screens = Dir[File.join(@root, "app/screens/**/*.rb")].any? if screens.nil?
        @classifier = Classifier.new(staged: staged, compiles: compiles?, screens: screens, releases: takes_releases?, rules: rules)
      end

      def decide
        return Decision.new(route: :build, places: [], first: true) unless marker[:build]

        # What a build alone carries has waited since the last build, what a
        # release does since the last release, and so on.
        places = { build: %i[build], release: %i[release], deploy: %i[deploy none] }.flat_map do |route, kinds|
          commit = marker.since(route)
          commit ? changed(commit).select { |place| kinds.include?(place.route) } : []
        end
        route = Classifier::ROUTES.reverse.find { |kind| places.any? { |place| place.route == kind } } || :none
        Decision.new(route: route, places: places, first: false)
      end

      # Nothing that is shipped may differ from the commit it is recorded as.
      def require_clean
        dirty = git("status", "--porcelain", "-z", "--untracked-files=all", "--", ":/").split("\0").map { |line| line[3..] }.compact
        dirty = dirty.map { |path| inside(path) }.reject { |path| path == Marker::FILE || path.start_with?("public/native_release/") }
        raise Refused, "Commit these first: what is shipped is recorded by its commit.\n  #{dirty.first(10).join("\n  ")}" if dirty.any?
      end

      def head = git("rev-parse", "HEAD").strip

      # The app's Swift files that make a Releases.
      def swift
        Dir[File.join(@root, "{native/ios,ios,native}/**/*.swift")].uniq.reject { |path| path.include?("/.build/") }
          .select { |path| RELEASES.match?(uncommented(File.read(path))) }
      end

      def built = swift.filter_map { |path| uncommented(File.read(path))[BUILT, 2]&.delete("_")&.to_i }.max

      # The number the app's library matches, in its Swift, so that no older
      # release replaces what it was built with. Gives what undoes it.
      def fill_built(number)
        files = swift
        missing = files.reject { |path| BUILT.match?(uncommented(File.read(path))) }
        raise Refused, "Give Releases in #{missing.map { |path| inside_root(path) }.join(", ")} `built: 0`, and it is filled in: without it an older release would replace the library" if missing.any?
        raise Refused, "The app has built #{built}, and a number only rises" if files.any? && built.to_i >= number

        before = files.to_h { |path| [path, File.read(path)] }
        before.each { |path, text| File.write(path, fill(text, number)) }
        -> { before.each { |path, text| File.write(path, text) } }
      end

      # Whether the app links a library of compiled Ruby.
      def library? = Dir[File.join(@root, "{native/ios,ios}/**/LibraryEngine.swift")].any?

      def projects = Dir[File.join(@root, "{native/ios,ios}/*.xcodeproj")] + Dir[File.join(@root, "native/ios/*/*.xcodeproj")]

      def project(name = nil)
        found = projects
        found = found.select { |path| File.basename(path, ".xcodeproj") == name } if name
        raise Refused, "No Xcode project#{" #{name}" if name} in native/ios" if found.empty?
        raise Refused, "Say which app: APP=#{found.map { |path| File.basename(path, ".xcodeproj") }.join(" or APP=")}" if found.size > 1

        found.first
      end

      def archive_command(project, number)
        name = File.basename(project, ".xcodeproj")
        ["xcodebuild", "-project", project, "-scheme", name, "-configuration", "Release", "-destination", "generic/platform=iOS",
          "-archivePath", archive_path(name, number), "CURRENT_PROJECT_VERSION=#{number}", "archive"]
      end

      def archive_path(name, number) = File.join(@root, "tmp/instant_record/archives/#{name}-#{number}.xcarchive")

      def upload_command(project, number)
        name = File.basename(project, ".xcodeproj")
        ["xcodebuild", "-exportArchive", "-archivePath", archive_path(name, number), "-exportOptionsPlist", "ExportOptions.plist", "-exportPath", "tmp/instant_record/archives/export"].shelljoin
      end

      # As this app is likely deployed.
      def deploy_command
        return "bin/kamal deploy" if file?("config/deploy.yml")
        return "fly deploy" if file?("fly.toml")
        return "git push (Render deploys what is pushed)" if file?("render.yaml")
        return "git push heroku HEAD:main" if file?("Procfile") && file?("app.json")

        "the way this app is deployed"
      end

      # Files changed since a commit, with what is not committed, as placed.
      def changed(commit)
        raise Refused, "#{Marker::FILE} names a commit that is not here: #{commit}" unless commit.match?(/\A\h{7,64}\z/) && git?("cat-file", "-e", "#{commit}^{commit}")

        (@changed ||= {})[commit] ||= begin
          lines = git("diff", "--name-status", "--no-renames", "-z", commit, "--", ":/").split("\0").each_slice(2).to_a
          lines += git("ls-files", "--others", "--exclude-standard", "--full-name", "-z", "--", ":/").split("\0").map { |path| ["A", path] }
          lines.uniq(&:last).filter_map do |status, full|
            path = inside(full)
            @classifier.place(path, gone: status == "D") unless only_built?(commit, full, status)
          end
        end
      end

      private

      # An app with no project here is not known, and is taken for one with
      # compiled Ruby that takes no releases.
      def compiles? = projects.empty? || takes_releases? || library?
      def takes_releases? = swift.any?

      def file?(path) = File.file?(File.join(@root, path))

      # `built:` is filled after the commit a build is recorded as, and is no
      # change of the app's.
      def only_built?(commit, full, status)
        return false unless status == "M" && full.end_with?(".swift")

        before = git("show", "#{commit}:#{full}")
        now = File.read(File.join(top, full))
        fill(before, 0) == fill(now, 0)
      end

      def fill(text, number)
        # A comment is kept as it is, and its length too.
        blank = uncommented(text)
        out = +""
        at = 0
        while (match = BUILT.match(blank, at))
          out << text[at...match.begin(2)] << number.to_s
          at = match.end(2)
        end
        out << text[at..]
      end

      # With each comment and string blanked, so that places in it are places
      # in the text. A URL in a string has slashes too.
      def uncommented(text)
        text.gsub(%r{"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/}m) { |found| found.gsub(/[^\n]/, " ") }
      end

      def top = @top ||= git("rev-parse", "--show-toplevel").strip

      # A path from the repository's top as one from the app, with .. for what
      # is outside it.
      def inside(full) = Pathname(File.join(top, full)).relative_path_from(Pathname(@root)).to_s

      def inside_root(path) = path.delete_prefix("#{@root}/")

      def git(*arguments)
        out, error, status = Open3.capture3("git", "-c", "core.quotepath=off", *arguments, chdir: @root)
        raise Refused, "git #{arguments.first}: #{error.strip}" unless status.success?

        out.force_encoding(Encoding::UTF_8)
      end

      def git?(*arguments) = Open3.capture3("git", *arguments, chdir: @root).last.success?
    end
  end
end
