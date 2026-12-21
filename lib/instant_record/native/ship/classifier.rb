require "pathname"

module InstantRecord
  module Native
    class Ship
      # How a changed file reaches a phone, by its path (docs/ios/updates.md):
      # not at all, by a deploy, a signed release or an App Store build. One
      # that is not known is a build, which is the slowest and carries all.
      class Classifier
        ROUTES = %i[none deploy release build].freeze
        Place = Struct.new(:path, :route, :why)

        NONE = [
          [%r{\A(test|spec|docs|doc|tmp|log|coverage|features|\.github|\.vscode|\.idea|\.claude)/}, "reaches no phone"],
          [%r{\A[^/]+\.(md|txt)\z|\A(LICENSE|CHANGELOG|README)[^/]*\z|\A\.(gitignore|gitattributes|rubocop.*|editorconfig|dockerignore)\z}, "reaches no phone"],
          [%r{\Alib/tasks/|\Adb/seeds(\.rb|/)}, "run by hand, and on no phone"],
          [%r{\Aconfig/instant_record_shipped\.json\z}, "the record of what was shipped"],
          [%r{\Aconfig/native_samples\.yml\z}, "read in development alone"]
        ].freeze

        DEPLOY = [
          [%r{\Apublic/native_release/}, "releases, and who is offered them"],
          [%r{\Aconfig/native\.yml\z}, "the phone reads it from the server"],
          [%r{\A(bin|script)/|\ARakefile\z|\A(Dockerfile|Procfile[^/]*|config\.ru|render\.yaml|fly\.toml|app\.json)\z|\A\.kamal/|\Aconfig/(deploy[^/]*\.yml|puma\.rb|database\.yml|cable\.yml|storage\.yml|queue\.yml|cache\.yml|recurring\.yml|master\.key|credentials.*)\z|\Aconfig/(credentials|deploy)/}, "the server's alone"],
          [%r{\Aapp/(jobs|mailers|channels|mailboxes)/|\Aapp/views/[^/]+_mailer/|\Aapp/views/layouts/mailer\.}, "the server's alone"]
        ].freeze

        BUILD = [
          [%r{\A(native|ios)/|\.(swift|xcconfig|plist|entitlements|xcstrings)\z|\.(xcodeproj|xcassets)/}, "in the app itself"],
          [%r{\Aapp/screens/}, "a Ruby screen is compiled into the app"],
          [%r{\Asig/}, "types the compiled library is built with"],
          [%r{\AGemfile(\.lock)?\z|\A\.ruby-version\z|\A\.tool-versions\z|\Aconfig/instant_record_toolchain\.env\z|\A(vendor)/}, "what the compiled library is made of or with"]
        ].freeze

        # Both the browser site and the phone's library are made of it.
        COMPILED = %r{\Aapp/|\Aconfig/(routes(\.rb|/)|initializers/|application\.rb|locales/|instant_record\.yml|importmap\.rb|environment)|\Adb/(migrate|browser_migrate)/|\Adb/(schema\.rb|instant_record_lock\.json)\z}
        # Of a page on the device too: the site holds them.
        ASSETS = %r{\Aapp/(assets|javascript|frontend)/|\Afrontend/|\Apublic/|\A(package(-lock)?\.json|yarn\.lock|pnpm-lock\.yaml|vite\.config\.[a-z.]+)\z}

        # - staged: the app's files the device's pages are made of, or nil for
        #   an app compiled whole, or one that could not be read.
        # - compiles: whether any of the app is compiled.
        # - screens: whether Ruby screens are.
        # - releases: whether the app takes releases.
        # - rules: the app's own, by glob.
        def initialize(staged:, compiles: true, screens: true, releases: true, rules: nil)
          @staged = staged&.to_h { |path| [normalize(path), true] }
          @compiles = compiles
          @screens = screens
          @releases = releases
          @rules = (rules || {}).to_a
          bad = @rules.find { |_, route| !(route.is_a?(String) || route.is_a?(Symbol)) || !ROUTES.include?(route.to_sym) }
          raise ArgumentError, "config.instant_record.ship sends #{bad.first} by #{bad.last.inspect}: choose of #{ROUTES.join(", ")}" if bad
        end

        # `gone` when the file is no more. What it was part of is not known.
        def place(path, gone: false)
          route, why = route(normalize(path), gone)
          route, why = :build, "#{why}, and the app takes no releases" if route == :release && !@releases
          Place.new(path, route, why)
        end

        private

        def normalize(path) = Pathname.new(path.to_s).cleanpath.to_s

        def route(path, gone)
          rule = @rules.find { |glob, _| File.fnmatch?(glob, path, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
          return [rule.last.to_sym, "this app's rule for #{rule.first}"] if rule
          return [:build, "outside the app, so what uses it is not known"] if path == ".." || path.start_with?("../")

          # What is compiled is compiled wherever it lies.
          return compiled(path, gone) if @staged&.key?(path) && BUILD.none? { |pattern, _| pattern.match?(path) }

          { build: BUILD, none: NONE, deploy: DEPLOY }.each do |found, patterns|
            _, why = patterns.find { |pattern, _| pattern.match?(path) }
            return [found, why] if why
          end
          return assets if ASSETS.match?(path)
          return compiled(path, gone) if COMPILED.match?(path)

          [:build, "not known how it reaches a phone"]
        end

        def assets
          return [:deploy, "no page is drawn on the device"] unless @compiles

          [:release, "a style, script or picture of a page drawn on the device"]
        end

        def compiled(path, gone)
          return [:deploy, "nothing of the app is compiled"] unless @compiles

          mine = path.start_with?("app/") || path.start_with?("db/migrate/")
          return [:deploy, "a server page's: no page on the device uses it"] if mine && @staged && !@staged[path] && !gone
          return [:release, "a page drawn on the device"] if path.match?(%r{\Aapp/(views|controllers)/}) && !gone
          return [:build, gone ? "it is gone, and a Ruby screen may have used it" : "compiled into the app, whose Ruby screens use it or may"] if @screens

          [:release, gone ? "it is gone, and a page on the device may have used it" : "compiled into the pages drawn on the device"]
        end
      end
    end
  end
end
