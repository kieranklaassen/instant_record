require "open3"
require "pathname"
require "shellwords"
require_relative "release_stages"
require_relative "ship/classifier"
require_relative "ship/marker"
require_relative "ship/swift_scanner"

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
      RELEASES = SwiftScanner::RELEASES
      BUILT = SwiftScanner::BUILT
      NAMED = SwiftScanner::NAMED

      attr_reader :root, :marker

      # - staged: the app's files its pages on the device are made of, or nil
      #   when that is all of them, or is not known.
      def initialize(root:, staged: nil, screens: nil, rules: nil)
        @root = File.realpath(root.to_s)
        @marker = Marker.new(@root)
        screens = Dir[File.join(@root, "app/screens/**/*.rb")].any? if screens.nil?
        @classifier = Classifier.new(staged: staged, compiles: screens || compiles?, screens: screens, releases: takes_releases?, rules: rules)
      end

      def decide
        return Decision.new(route: :build, places: [], first: true) unless marker[:build]
        raise Refused, "#{Marker::FILE} has a build entry without a commit" unless marker.since(:build)

        # What a build alone carries has waited since the last build, what a
        # release does since the last release, and so on.
        places = { build: %i[build], release: %i[release], deploy: %i[deploy none] }.flat_map do |route, kinds|
          commit = marker.since(route)
          commit ? changed(commit).select { |place| kinds.include?(place.route) } : []
        end
        route = Classifier::ROUTES.reverse.find { |kind| places.any? { |place| place.route == kind } } || :none
        Decision.new(route: route, places: places, first: false)
      end

      # Whoever has the key can change the app's pages, so it is in no commit
      # and not about to be.
      def require_secret(key)
        prefix = top.end_with?("/") ? top : "#{top}/"
        secret_paths(key).each do |path|
          next unless path.start_with?(prefix)

          inside = path.delete_prefix(prefix)
          tracked = git("ls-files", "-z", "--", ":(literal,top)#{inside}") != ""
          raise Refused, "#{inside} is in git. Whoever has read it can sign releases: make another key, and take this one out of the history" if tracked

          _, ignored = Open3.capture2e("git", "-C", top, "check-ignore", "-q", "--", inside)
          raise Refused, "Add #{inside} to .gitignore, and to .dockerignore: it signs releases and is in no commit" unless ignored.success?
        end
        nil
      end

      # Nothing that is shipped may differ from the commit it is recorded as.
      def require_clean
        fields = git("status", "--porcelain", "-z", "--untracked-files=all", "--ignore-submodules=none", "--", ":/").split("\0")
        dirty = []
        index = 0
        while index < fields.length
          entry = fields[index]
          xy = entry[0, 2]
          dirty << entry[3..] if entry.length > 3
          if xy && (xy.include?("R") || xy.include?("C"))
            orig = fields[index + 1]
            dirty << orig if orig && !orig.empty?
            index += 2
          else
            index += 1
          end
        end
        dirty = dirty.uniq.map { |path| inside(path) }.reject { |path| path == Marker::FILE || path.start_with?("public/native_release/") }
        raise Refused, "Commit these first: what is shipped is recorded by its commit.\n  #{dirty.first(10).join("\n  ")}" if dirty.any?
      end

      def head = git("rev-parse", "HEAD").strip

      # The app's Swift files that make a Releases.
      def swift = swift_sources.keys

      def built = swift_sources.flat_map { |_, text| built_numbers(text, SwiftScanner.numbers(text)) }.max

      # The number the app's library matches, in its Swift, so that no older
      # release replaces what it was built with. Gives what undoes it.
      def fill_built(number)
        before = swift_sources
        numbers = before.transform_values { |text| SwiftScanner.numbers(text) }
        missing = before.keys.select { |path| (found = numbers[path]).empty? ? made_here?(numbers, path) : found.any?(&:nil?) }
        raise Refused, "Give Releases in #{missing.map { |path| inside_root(path) }.join(", ")} `built: 0`, and it is filled in: without it an older release would replace the library" if missing.any?

        current = numbers.flat_map { |path, found| built_numbers(before[path], found) }.max
        raise Refused, "The app has built #{current}, and a number only rises" if before.any? && current.to_i >= number

        targets = before.reject { |path, _| numbers[path].empty? }
        undo = -> { targets.each { |path, text| File.write(path, text) } }
        begin
          targets.each { |path, text| File.write(path, SwiftScanner.fill(text, number)) }
        rescue StandardError
          undo.call
          raise
        end
        undo
      end

      # Whether the app links a library of compiled Ruby.
      def library? = Dir[File.join(@root, "{native/ios,ios}/**/LibraryEngine.swift")].any?

      def projects = (Dir[File.join(@root, "{native/ios,ios}/*.xcodeproj")] + Dir[File.join(@root, "native/ios/*/*.xcodeproj")]).uniq.sort

      def project
        raise Refused, "No Xcode project in native/ios" if projects.empty?

        projects.first
      end

      # One record cannot say what two apps have.
      def require_one_app
        return if projects.size < 2

        raise Refused, "#{Marker::FILE} is for one app, and there are #{projects.map { |path| File.basename(path, ".xcodeproj") }.join(" and ")}. Ship them by hand"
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
          lines = git("diff", "--name-status", "--no-renames", "--no-relative", "--no-ext-diff", "--ignore-submodules=none", "-z", commit, "--", ":/").split("\0").each_slice(2).to_a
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
        SwiftScanner.fill(before, 0) == SwiftScanner.fill(now, 0)
      end

      def swift_sources
        Dir[File.join(@root, "{native/ios,ios,native}/**/*.swift")].uniq.sort
          .reject { |path| path.include?("/.build/") }
          .reject { |path| path.include?("/InstantRecordNative/") || path.match?(/Tests?\//) }
          .each_with_object({}) do |path, sources|
            text = File.read(path)
            sources[path] = text if SwiftScanner.named?(text)
          end
      end

      def built_numbers(text, found) = found.compact.map { |range| text[range].delete("_").to_i }

      # A file that only names Releases may be given one by another.
      def made_here?(numbers, path) = numbers.none? { |other, found| other != path && !found.empty? }

      def top = @top ||= File.realpath(git("rev-parse", "--show-toplevel").strip)

      # Every symlink hop (parent canonicalized, final entry not dereferenced)
      # and the final realpath target, resolved against @root and Dir.pwd when
      # relative. Literal '~' relative paths are checked alongside tilde
      # expansion because File.read does not expand '~'.
      def secret_paths(key)
        raw = File.path(key)
        bases = if Pathname(raw).absolute?
          [raw]
        elsif raw.start_with?("~")
          first, rest = raw.split("/", 2)
          expanded = begin
            home = File.expand_path(first)
            [rest ? File.join(home, rest) : home]
          rescue ArgumentError
            []
          end
          (expanded + [File.join(@root, raw), File.join(Dir.pwd, raw)]).uniq
        else
          [File.join(@root, raw), File.join(Dir.pwd, raw)].uniq
        end

        paths = []
        bases.each do |candidate|
          next unless File.file?(candidate) || (File.symlink?(candidate) && !File.directory?(candidate))

          current = candidate
          seen = {}
          40.times do
            base = File.basename(current)
            if base != "." && base != ".." && !base.empty?
              begin
                link_path = File.join(File.realpath(File.dirname(current)), base)
                break if seen[link_path]
                seen[link_path] = true
                paths << link_path
                current = link_path
              rescue Errno::ENOENT, Errno::ELOOP, Errno::ENOTDIR, Errno::EACCES
                break
              end
            end

            break unless File.symlink?(current)

            target = begin
              File.readlink(current)
            rescue SystemCallError
              break
            end
            current = Pathname(target).absolute? ? target : File.join(File.dirname(current), target)
          end

          begin
            real = File.realpath(candidate)
            paths << real if File.file?(real)
          rescue Errno::ENOENT, Errno::ELOOP, Errno::ENOTDIR, Errno::EACCES
          end
        end
        paths.uniq
      end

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
