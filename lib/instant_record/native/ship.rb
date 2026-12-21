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
      # Where Swift makes a Releases, and the number it gives as built.
      RELEASES = /\bReleases\b(?:\.init|[?!]?\s*=\s*\.init)?\s*\(/
      BUILT = /(?:\A|,)\s*built:\s*(\d[\d_]*)\s*[,)]/
      # A Releases got some other way is still one.
      NAMED = /\bReleases\b(?![?!]?\s*=\s*nil\b)/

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
      def swift
        Dir[File.join(@root, "{native/ios,ios,native}/**/*.swift")].uniq.sort
          .reject { |path| path.include?("/.build/") }
          .reject { |path| path.include?("/InstantRecordNative/") || path.match?(/Tests?\//) }
          .select { |path| NAMED.match?(uncommented(File.read(path))) }
      end

      def built = swift.flat_map { |path| numbers(text = File.read(path)).compact.map { |range| text[range].delete("_").to_i } }.max

      # The number the app's library matches, in its Swift, so that no older
      # release replaces what it was built with. Gives what undoes it.
      def fill_built(number)
        files = swift
        missing = files.select { |path| (found = numbers(File.read(path))).empty? ? made_here?(files, path) : found.any?(&:nil?) }
        raise Refused, "Give Releases in #{missing.map { |path| inside_root(path) }.join(", ")} `built: 0`, and it is filled in: without it an older release would replace the library" if missing.any?
        raise Refused, "The app has built #{built}, and a number only rises" if files.any? && built.to_i >= number

        before = files.to_h { |path| [path, File.read(path)] }
        undo = -> { before.each { |path, text| File.write(path, text) } }
        begin
          before.each { |path, text| File.write(path, fill(text, number)) }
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
        fill(before, 0) == fill(now, 0)
      end

      def fill(text, number)
        # A comment is kept as it is, and its length too.
        numbers(text).compact.sort_by(&:begin).reverse_each.with_object(text.dup) { |range, out| out[range] = number.to_s }
      end

      # For each Releases that is made: where its built number is, or nil when
      # it has none that is written out.
      def numbers(text)
        blank = uncommented(text)
        chars = blank.chars
        found = []
        at = 0
        while (match = RELEASES.match(blank, at))
          at = match.end(0)
          built = BUILT.match(top_level_arguments(chars, at))
          found << (built && ((at + built.begin(1))...(at + built.end(1))))
        end
        found
      end

      # Mask nested `(...)`, `[...]`, and `{...}` in place so `BUILT` only
      # matches top-level labels at their original character indices.
      def top_level_arguments(chars, start)
        paren = 1
        bracket = 0
        brace = 0
        to = start
        len = chars.length
        out = +""
        while paren.positive? && to < len
          ch = chars[to]
          case ch
          when "("
            paren += 1
            out << "!"
          when ")"
            paren -= 1
            out << (paren.zero? && bracket.zero? && brace.zero? ? ")" : "!")
          when "["
            bracket += 1
            out << "!"
          when "]"
            bracket -= 1 if bracket.positive?
            out << "!"
          when "{"
            brace += 1
            out << "!"
          when "}"
            brace -= 1 if brace.positive?
            out << "!"
          else
            out << (paren == 1 && bracket.zero? && brace.zero? ? ch : "!")
          end
          to += 1
        end
        out
      end

      # A file that only names Releases may be given one by another.
      def made_here?(files, path) = files.none? { |other| other != path && numbers(File.read(other)).any? }

      # With each comment and string blanked, so that places in it are places
      # in the text. A URL in a string has slashes too.
      def uncommented(text)
        chars = text.chars
        out = chars.dup
        len = chars.length
        i = 0
        interpolations = []
        string = nil

        while i < len
          if string
            i, string = scan_string_char(chars, out, i, string, interpolations)
          else
            ch = chars[i]
            if ch == "/" && chars[i + 1] == "/"
              while i < len && chars[i] != "\n"
                out[i] = " "
                i += 1
              end
            elsif ch == "/" && chars[i + 1] == "*"
              i = scan_block_comment(chars, out, i)
            elsif ch == "#" || ch == '"'
              hashes, multiline, open_len = opening_string(chars, i)
              if open_len
                blank_range(out, i, i + open_len)
                string = [hashes, multiline]
                i += open_len
              else
                i += hashes.positive? ? hashes : 1
              end
            elsif !interpolations.empty? && ch == "("
              interpolations[-1][2] += 1
              i += 1
            elsif !interpolations.empty? && ch == ")"
              interpolations[-1][2] -= 1
              if interpolations[-1][2].zero?
                hashes, multiline, = interpolations.pop
                string = [hashes, multiline]
              end
              i += 1
            else
              i += 1
            end
          end
        end

        out.join
      end

      def scan_string_char(chars, out, i, string, interpolations)
        hashes, multiline = string
        ch = chars[i]
        return [i + 1, nil] if !multiline && ch == "\n"

        if ch == "\\" && hashes_at?(chars, i + 1, hashes)
          esc_end = i + 1 + hashes
          if chars[esc_end] == "("
            blank_range(out, i, esc_end)
            interpolations << [hashes, multiline, 1]
            return [esc_end + 1, nil]
          elsif !multiline && chars[esc_end] == "\n"
            blank_range(out, i, esc_end)
            return [esc_end + 1, nil]
          else
            stop = [esc_end + 1, chars.length].min
            blank_range(out, i, stop)
            return [stop, string]
          end
        end

        if closing_quote_at?(chars, i, hashes, multiline)
          close_len = (multiline ? 3 : 1) + hashes
          blank_range(out, i, i + close_len)
          return [i + close_len, nil]
        end

        out[i] = " " if ch != "\n"
        [i + 1, string]
      end

      def scan_block_comment(chars, out, i)
        len = chars.length
        depth = 1
        blank_range(out, i, i + 2)
        i += 2
        while i < len && depth.positive?
          if chars[i] == "/" && chars[i + 1] == "*"
            depth += 1
            blank_range(out, i, i + 2)
            i += 2
          elsif chars[i] == "*" && chars[i + 1] == "/"
            depth -= 1
            blank_range(out, i, i + 2)
            i += 2
          else
            out[i] = " " if chars[i] != "\n"
            i += 1
          end
        end
        i
      end

      def opening_string(chars, i)
        hashes = 0
        hashes += 1 while chars[i + hashes] == "#"
        return [hashes, false, nil] unless chars[i + hashes] == '"'

        quote = i + hashes
        multiline = chars[quote + 1] == '"' && chars[quote + 2] == '"' && (chars[quote + 3] == "\n" || chars[quote + 3] == "\r")
        [hashes, multiline, hashes + (multiline ? 3 : 1)]
      end

      def blank_range(out, from, to)
        k = from
        while k < to
          out[k] = " " if out[k] != "\n"
          k += 1
        end
      end

      def hashes_at?(chars, index, count)
        k = 0
        while k < count
          return false unless chars[index + k] == "#"

          k += 1
        end
        true
      end

      def closing_quote_at?(chars, index, hashes, multiline)
        if multiline
          chars[index] == '"' && chars[index + 1] == '"' && chars[index + 2] == '"' && hashes_at?(chars, index + 3, hashes)
        else
          chars[index] == '"' && hashes_at?(chars, index + 1, hashes)
        end
      end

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
