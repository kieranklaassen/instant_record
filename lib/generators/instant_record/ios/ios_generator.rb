require "ipaddr"
require "rails/generators"
require "uri"
require "instant_record/native"
require "instant_record/native/xcode_project"

module InstantRecord
  module Generators
    # Writes an iPhone app for this Rails app's screens (app/screens):
    #
    #   bin/rails generate instant_record:ios Shop --screen catalog
    #   bin/rails generate instant_record:ios Shop --hybrid
    #   bin/rails generate instant_record:ios Shop --hybrid --screen catalog
    #
    # With --hybrid the app's tabs and pages come from Rails, through
    # config/native.yml and the native helpers, and a --screen beside it lets
    # Ruby screens be tabs and the places links open.
    #
    # With --widgets the app carries home screen widgets, each drawn by the
    # screen app/screens/<name>_widget_screen.rb. Sizes follow a colon:
    #
    #   bin/rails generate instant_record:ios Shop --screen catalog --widgets stock,orders:small+accessoryCircular
    #
    # The app is a thin Xcode project in native/ios/<Name>. It links the
    # libraries `bin/rails instant_record:native[iphonesimulator]` builds and
    # the renderer package that ships with the gem.
    class IosGenerator < Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)

      argument :app_name, type: :string, banner: "Name"
      class_option :screen, type: :string, desc: "The first screen, as app/screens names it (catalog for CatalogScreen)"
      class_option :hybrid, type: :boolean, default: false, desc: "Tabs and pages that Rails serves, with native bars"
      class_option :standalone, type: :boolean, default: false, desc: "An app with no server: its data is the phone's alone (with --screen)"
      class_option :server, type: :string, default: "http://localhost:3000", desc: "Where the Rails app answers"
      class_option :bundle_id, type: :string, desc: "The app's bundle identifier (com.example.<Name>)"
      class_option :widgets, type: :string, desc: "Home screen widgets, as app/screens names them (stock,orders for StockWidgetScreen and OrdersWidgetScreen)"

      WIDGET_SIZES = %w[small medium large extraLarge accessoryCircular accessoryRectangular accessoryInline].freeze
      DEFAULT_WIDGET_SIZES = %w[small medium large].freeze

      def check_name
        raise Thor::Error, "Name the app with letters and digits, starting with a capital: Shop" unless app_name.match?(/\A[A-Z][A-Za-z0-9]*\z/)
        raise Thor::Error, "A --standalone app is drawn by its own Ruby: give --screen NAME" if standalone? && !compiled?
        raise Thor::Error, "A --standalone app has no server, and a --hybrid one asks one for its tabs. Choose one" if standalone? && hybrid?
        raise Thor::Error, "Give --screen NAME for an app of Ruby screens, --hybrid for one of Rails pages, or both" unless compiled? || hybrid?
        check_screen if compiled?
        check_server
        check_mount_path
        check_bundle_id
        check_widgets if widgets?
      end

      # The app's own file is the developer's once written: it holds their
      # views and their token. The rest is written again.
      def write_app
        template(hybrid? ? "HybridApp.swift.tt" : "App.swift.tt", app_file) unless mine?(app_file)
        template "Info.plist.tt", "#{app_folder}/Info.plist"
        return unless compiled?

        create_file "#{app_folder}/RubyScreens.swift", <<~SWIFT if hybrid? || widgets?
          /// The Ruby screens a route may open: those in app/screens when the
          /// generator last ran. Written by instant_record:ios.
          let rubyScreens: Set<String> = #{screen_names.inspect}
        SWIFT
        copy_file "LibraryEngine.swift", "#{app_folder}/LibraryEngine.swift"
        create_file "#{app_folder}/#{app_name}-Bridging-Header.h", %(#include "instant_record_native.h"\n)
      end

      # The widgets' files follow from the options, and are written again.
      def write_widgets
        return unless widgets?

        template "AppWidgets.swift.tt", "#{app_folder}/AppWidgets.swift"
        template "Widgets.swift.tt", "#{folder}/#{extension}/#{extension}.swift"
        copy_file "Widgets.plist", "#{folder}/#{extension}/Info.plist"
        # Xcode writes the app's other capabilities in the first, and the
        # developer what links may open in the last.
        [app_name, extension].each do |target|
          entitlements = "#{folder}/#{target}/#{target}.entitlements"
          template "entitlements.tt", entitlements unless mine?(entitlements)
        end
        links = "#{app_folder}/WidgetLinks.swift"
        return if mine?(links)

        create_file links, <<~SWIFT
          /// What a widget's tap, or anyone's link to this app, may open beside its
          /// first screen: a Ruby screen ("product"), a view ("swift:MapView"), or a
          /// page and those under it ("page:/orders"). Yours to edit.
          let widgetLinks: Set<String> = []
        SWIFT
      end

      def write_config
        return if !hybrid? || mine?("config/native.yml")

        create_file "config/native.yml", <<~YAML
          # The app's tabs. A deploy changes them, with no new build.
          tint: "#2F6CA3"
          tabs:
            - { title: Home, path: /, icon: house }
            - { title: Account, path: /account, icon: person }
        YAML
      end

      # The project is written from the files now in the folder. Run this
      # generator again, with --force, after adding a Swift file.
      def write_project
        return if options[:pretend]

        xcode = project
        create_file "#{xcodeproj}/project.pbxproj", xcode.pbxproj
        create_file "#{xcodeproj}/xcshareddata/xcschemes/#{app_name}.xcscheme", xcode.scheme
      end

      def show_next_steps
        commands = [
          (%(bin/rails "instant_record:native[iphonesimulator]") if compiled?),
          "xcodebuild -project #{xcodeproj} -scheme #{app_name} -destination 'platform=iOS Simulator,name=iPhone 17' build"
        ]
        say <<~MSG
          #{"List your tabs in config/native.yml.\n" if hybrid?}
          Build the #{"libraries, then the " if compiled?}app:

            #{commands.compact.join("\n  ")}

          #{widget_steps if widgets?}See the guides in docs/ios: https://github.com/kieranklaassen/instant_record/tree/main/docs/ios
        MSG
      end

      private

      def folder = "native/ios/#{app_name}"
      def app_folder = "#{folder}/#{app_name}"
      def app_file = "#{app_folder}/#{app_name}App.swift"
      def xcodeproj = "#{folder}/#{app_name}.xcodeproj"

      def root_path = Pathname(destination_root)
      def mine?(path) = root_path.join(path).exist?
      def standalone? = options[:standalone]
      def hybrid? = options[:hybrid]
      def compiled? = !options[:screen].nil?
      def widgets? = !options[:widgets].nil?

      def extension = "#{app_name}Widgets"
      def bundle_id = options[:bundle_id] || "com.example.#{app_name}"
      def widget_group = "group.#{bundle_id}"

      # A bundle identifier is nobody else's, so neither is the scheme.
      def widget_scheme = bundle_id.downcase

      # Each widget's name with its sizes, in the order given.
      def widgets
        @widgets ||= options[:widgets].to_s.split(",", -1).map do |given|
          name, sizes = given.strip.split(":", 2)
          parsed_sizes = if sizes.nil?
            DEFAULT_WIDGET_SIZES
          elsif sizes.strip.empty?
            []
          else
            sizes.split("+", -1).map(&:strip)
          end
          [name.to_s, parsed_sizes]
        end
      end

      def check_screen
        return if valid_screen_name?(options[:screen])

        raise Thor::Error, "Name --screen as its file in app/screens, without _screen.rb, in lower case with single underscores between words that start with a letter: #{options[:screen].inspect}"
      end

      def check_server
        server = options[:server].to_s
        return if valid_server_url?(server)

        raise Thor::Error, "Give --server as an http or https URL without credentials, query, fragment, or unsafe path: #{server.inspect}"
      end

      def valid_server_url?(server)
        return false if server.empty? || server.match?(/[[:space:]]/) || server.match?(/["\\\x00-\x1f\x7f\u0080-\u009f]/)

        match = server.match(%r{\Ahttps?://([^/?#]+)}i)
        return false unless match

        authority = match[1]
        return false if authority.include?("@")

        raw_host, explicit_port = split_server_authority(authority)
        return false unless raw_host

        return false unless valid_server_host?(raw_host)
        if !explicit_port.nil?
          return false unless explicit_port.match?(/\A\d+\z/) && (1..65_535).cover?(explicit_port.to_i)
        end

        uri = begin
          URI.parse(server)
        rescue URI::InvalidURIError
          nil
        end
        return false unless uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil? &&
          (1..65_535).cover?(uri.port)

        valid_server_path?(uri.path)
      end

      def split_server_authority(authority)
        if authority.start_with?("[")
          parts = authority.match(/\A(\[[^\]]+\])(?::(.*))?\z/)
          return nil unless parts

          parts.captures
        else
          authority.split(":", 2)
        end
      end

      def valid_server_host?(host)
        return false if host.nil? || host.empty? || !host.ascii_only?
        return false if host.match?(/[[:space:]]/) || host.match?(%r{[/\\?#@%\x00-\x1f\x7f\u0080-\u009f]})
        return true unless host.match?(/[:\[\]]/)
        return false unless host.start_with?("[") && host.end_with?("]")

        inner = host[1..-2]
        return false if inner.empty? || !inner.match?(/\A[0-9A-Fa-f:.]+\z/)

        IPAddr.new(inner).ipv6?
      rescue IPAddr::InvalidAddressError
        false
      end

      def valid_server_path?(path)
        stripped = path.to_s.sub(%r{/+\z}, "")
        return true if stripped.empty?
        return false unless stripped.start_with?("/")
        return false if stripped.match?(%r{[\\?#]})

        stripped.delete_prefix("/").split("/", -1).all? do |segment|
          next false if segment.empty? || segment == "." || segment == ".."

          decoded = decode_validated_percent_encoding(segment)
          next false if decoded.nil? || decoded == "." || decoded == ".."

          !decoded.match?(%r{[/\\?#]})
        end
      end

      def decode_validated_percent_encoding(segment)
        decoded = URI.decode_uri_component(segment)
        return nil unless decoded.valid_encoding?
        return nil if decoded.each_codepoint.any? { |cp| cp < 0x20 || cp == 0x7F || (0x80..0x9F).cover?(cp) }

        decoded
      rescue ArgumentError
        nil
      end

      def server_url
        raw = options[:server].to_s.sub(%r{/+\z}, "")
        raw.sub(%r{\A(https?)://([^/?#]+)}i) do
          scheme = Regexp.last_match(1).downcase
          authority = Regexp.last_match(2)
          host, port = split_server_authority(authority)
          next "#{scheme}://#{authority}" unless host && (port.nil? || port.match?(/\A\d+\z/))

          "#{scheme}://#{host.downcase}#{":#{port.to_i}" if port}"
        end
      end

      def check_mount_path
        mount_path
      end

      def check_bundle_id
        unless bundle_id.match?(/\A[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)*\z/)
          raise Thor::Error, "A bundle identifier has letters, digits, dots and dashes: #{bundle_id}"
        end
      end

      def check_widgets
        names = widgets.map(&:first)
        unless names.any? && names.all? { |name| name.match?(/\A[a-z][a-z0-9]*(_[a-z][a-z0-9]*)*\z/) && name.length <= 64 }
          raise Thor::Error, "Name each widget as its file in app/screens, without _widget_screen.rb: --widgets stock,orders"
        end
        raise Thor::Error, "An app can have 80 widgets" if names.size > 80
        raise Thor::Error, "Name each widget once" if names.uniq.size != names.size
        widgets.each do |name, sizes|
          odd = sizes - WIDGET_SIZES
          raise Thor::Error, "No widget is #{odd.first.inspect} (#{name}). The sizes are #{WIDGET_SIZES.join(", ")}" if odd.any?
          raise Thor::Error, "Give #{name} a size: #{name}:small" if sizes.empty?
          raise Thor::Error, "Name each size once (#{name})" if sizes.uniq.size != sizes.size
        end
      end

      def swift_sizes(sizes) = "[#{sizes.map { |size| ".#{size}" }.join(", ")}]"

      def widget_steps
        missing = widgets.map { |name, _| "app/screens/#{name}_widget_screen.rb" }.reject { |file| root_path.join(file).file? }
        steps = +""
        steps << "Write #{missing.join(", ")}: a class under InstantRecord::Native::Widget.\n" if missing.any?
        steps << "Nothing draws the widgets of an app with no Ruby screens: give --screen too.\n" unless compiled?
        steps << "#{app_name}App.swift is yours and has no widgets yet: give its host `widgets = appWidgets` before it starts.\n" unless app_names_widgets?
        steps << "On a device, choose a team for both targets: it makes the App Group #{widget_group}.\n"
        steps
      end

      def app_names_widgets?
        app = root_path.join(app_file)
        app.file? && app.read.include?("appWidgets")
      end

      # The screens a route may open: those in app/screens now. A widget is
      # no place to go.
      def screen_names
        screens_dir = root_path.join("app/screens")
        found = begin
          Dir.children(screens_dir).filter_map do |file|
            next unless file.end_with?("_screen.rb") && !file.end_with?("_widget_screen.rb")

            name = file.delete_suffix("_screen.rb")
            name if valid_screen_name?(name) && screens_dir.join(file).file?
          end
        rescue Errno::ENOENT, Errno::ENOTDIR
          []
        end
        (found | [options[:screen]].compact).sort
      end

      def valid_screen_name?(name)
        InstantRecord::Native.class_name(name)
        true
      rescue ArgumentError
        false
      end

      def mount_path
        app = Rails.application if defined?(Rails) && Rails.respond_to?(:application)
        config = app&.config
        ir = config.instant_record if config.respond_to?(:instant_record)
        configured = ir.mount_path if ir.respond_to?(:mount_path)
        return InstantRecord::DEFAULT_MOUNT_PATH unless configured.is_a?(String)
        if !configured.valid_encoding? || !configured.ascii_only?
          raise Thor::Error, "Invalid config.instant_record.mount_path: #{configured.inspect}"
        end
        return InstantRecord::DEFAULT_MOUNT_PATH if configured.match?(/\A[[:space:]]*\z/)

        if configured.match?(/[[:space:]]/) || configured.match?(/["\\?#\x00-\x1f\x7f]/)
          raise Thor::Error, "Invalid config.instant_record.mount_path: #{configured.inspect}"
        end

        normalized = configured.sub(%r{/+\z}, "")
        if normalized.empty?
          raise Thor::Error, "Invalid config.instant_record.mount_path (must not be root '/'): #{configured.inspect}"
        end
        normalized = "/#{normalized}" unless normalized.start_with?("/")

        unless valid_mount_path?(normalized)
          raise Thor::Error, "Invalid config.instant_record.mount_path: #{configured.inspect}"
        end

        normalized
      end

      def valid_mount_path?(path)
        return false unless path.start_with?("/") && !path.end_with?("/") && path.ascii_only?

        uri = begin
          URI.parse("http://localhost#{path}")
        rescue URI::InvalidURIError
          nil
        end
        return false unless uri.is_a?(URI::HTTP) && uri.host == "localhost" && uri.userinfo.nil? &&
          uri.query.nil? && uri.fragment.nil? && uri.path == path

        valid_server_path?(path)
      end

      def project
        gem_root = Pathname(__dir__).join("../../../..").realpath
        here = root_path.join(folder)
        here.mkpath
        from = ->(path) { path.relative_path_from(here.realpath).to_s }
        libraries = root_path.realpath.join("tmp/instant_record/compiled/.build-native")
        pages = libraries.join("Pages") if compiled? && hybrid?
        # Xcode wants the folder there before the first build fills it.
        pages&.mkpath
        InstantRecord::Native::XcodeProject.new(
          folder: here, name: app_name, bundle_id: bundle_id,
          package: from.(gem_root.join("native/ios/InstantRecordNative")),
          headers: (from.(gem_root.join("compiled/pipeline/native")) if compiled?),
          libraries: (from.(libraries) if compiled?),
          pages: (from.(pages) if pages),
          widgets: (extension if widgets?)
        )
      end
    end
  end
end
