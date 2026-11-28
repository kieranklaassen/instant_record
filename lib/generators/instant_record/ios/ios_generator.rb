require "rails/generators"
require "instant_record/native/xcode_project"

module InstantRecord
  module Generators
    # Writes an iPhone app for this Rails app's screens (app/screens):
    #
    #   bin/rails generate instant_record:ios Shop --screen catalog
    #
    #   bin/rails generate instant_record:ios Shop --hybrid
    #   bin/rails generate instant_record:ios Shop --hybrid --screen catalog
    #
    # With --hybrid the app's tabs and pages come from Rails, through
    # config/native.yml and the native helpers, and a --screen beside it lets
    # Ruby screens be tabs and the places links open.
    #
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
        raise Thor::Error, "Give --screen NAME for an app of Ruby screens, --hybrid for one of Rails pages, or both" unless compiled? || hybrid?
        raise Thor::Error, "A --standalone app is drawn by its own Ruby: give --screen NAME" if standalone? && !compiled?
        raise Thor::Error, "A --standalone app has no server, and a --hybrid one asks one for its tabs. Choose one" if standalone? && hybrid?
        check_widgets if widgets?
      end

      # The app's own file is the developer's once written: it holds their
      # views and their token. The rest is written again.
      def write_app
        app = "#{folder}/#{app_name}/#{app_name}App.swift"
        template(hybrid? ? "HybridApp.swift.tt" : "App.swift.tt", app) unless File.exist?(File.join(destination_root, app))
        template "Info.plist.tt", "#{folder}/#{app_name}/Info.plist"
        return unless compiled?

        create_file "#{folder}/#{app_name}/RubyScreens.swift", <<~SWIFT if hybrid? || widgets?
          /// The Ruby screens a route may open: those in app/screens when the
          /// generator last ran. Written by instant_record:ios.
          let rubyScreens: Set<String> = #{screen_names.inspect}
        SWIFT
        copy_file "LibraryEngine.swift", "#{folder}/#{app_name}/LibraryEngine.swift"
        create_file "#{folder}/#{app_name}/#{app_name}-Bridging-Header.h", %(#include "instant_record_native.h"\n)
      end

      # The widgets' files follow from the options, and are written again.
      def write_widgets
        return unless widgets?

        template "AppWidgets.swift.tt", "#{folder}/#{app_name}/AppWidgets.swift"
        template "Widgets.swift.tt", "#{folder}/#{extension}/#{extension}.swift"
        copy_file "Widgets.plist", "#{folder}/#{extension}/Info.plist"
        # Xcode writes the app's other capabilities in the first, and the
        # developer what links may open in the last.
        unless mine?("#{folder}/#{app_name}/#{app_name}.entitlements")
          template "entitlements.tt", "#{folder}/#{app_name}/#{app_name}.entitlements"
        end
        unless mine?("#{folder}/#{extension}/#{extension}.entitlements")
          template "entitlements.tt", "#{folder}/#{extension}/#{extension}.entitlements"
        end
        return if mine?("#{folder}/#{app_name}/WidgetLinks.swift")

        create_file "#{folder}/#{app_name}/WidgetLinks.swift", <<~SWIFT
          /// What a widget's tap, or anyone's link to this app, may open beside its
          /// first screen: a Ruby screen ("product"), a view ("swift:MapView"), or a
          /// page and those under it ("page:/orders"). Yours to edit.
          let widgetLinks: Set<String> = []
        SWIFT
      end

      def write_config
        return if !hybrid? || File.exist?(File.join(destination_root, "config/native.yml"))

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
        create_file "#{folder}/#{app_name}.xcodeproj/project.pbxproj", project.pbxproj
        create_file "#{folder}/#{app_name}.xcodeproj/xcshareddata/xcschemes/#{app_name}.xcscheme", project.scheme
      end

      def show_next_steps
        say <<~MSG
          #{"List your tabs in config/native.yml.\n" if hybrid?}
          Build the #{"libraries, then the " if compiled?}app:

            #{%(bin/rails "instant_record:native[iphonesimulator]"\n  ) if compiled?}xcodebuild -project #{folder}/#{app_name}.xcodeproj -scheme #{app_name} -destination 'platform=iOS Simulator,name=iPhone 17' build

          #{widget_steps if widgets?}See the guides in docs/ios: https://github.com/kieranklaassen/instant_record/tree/main/docs/ios
        MSG
      end

      private

      def mine?(path) = File.exist?(File.join(destination_root, path))
      def standalone? = options[:standalone]
      def hybrid? = options[:hybrid]
      def compiled? = options[:screen].present?

      def widgets? = !options[:widgets].nil?
      def extension = "#{app_name}Widgets"
      def bundle_id = options[:bundle_id] || "com.example.#{app_name}"
      def widget_group = "group.#{bundle_id}"

      # A bundle identifier is nobody else's, so neither is the scheme.
      def widget_scheme = bundle_id.downcase

      # Each widget's name with its sizes, in the order given.
      def widgets
        @widgets ||= options[:widgets].to_s.split(",").map do |given|
          name, sizes = given.strip.split(":", 2)
          [name.to_s, sizes ? sizes.split("+") : DEFAULT_WIDGET_SIZES]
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
        end
        raise Thor::Error, "A bundle identifier has letters, digits, dots and dashes: #{bundle_id}" unless bundle_id.match?(/\A[A-Za-z][A-Za-z0-9.-]*\z/)
      end

      def swift_sizes(sizes) = "[#{sizes.map { |size| ".#{size}" }.join(", ")}]"

      def widget_steps
        missing = widgets.map { |name, _| "app/screens/#{name}_widget_screen.rb" }.reject { |file| Rails.root.join(file).file? }
        steps = +""
        steps << "Write #{missing.join(", ")}: a class under InstantRecord::Native::Widget.\n" if missing.any?
        steps << "Nothing draws the widgets of an app with no Ruby screens: give --screen too.\n" unless compiled?
        steps << "#{app_name}App.swift is yours and has no widgets yet: give its host `widgets = appWidgets` before it starts.\n" unless app_names_widgets?
        steps << "On a device, choose a team for both targets: it makes the App Group #{widget_group}.\n"
        steps
      end

      def app_names_widgets?
        app = File.join(destination_root, folder, app_name, "#{app_name}App.swift")
        File.file?(app) && File.read(app).include?("appWidgets")
      end

      # The screens a route may open: those in app/screens now. A widget is
      # no place to go.
      def screen_names
        found = Dir[Rails.root.join("app/screens/*_screen.rb")].map { |file| File.basename(file, "_screen.rb") }.reject { |name| name.end_with?("_widget") }
        (found | [options[:screen]]).sort
      end

      def folder = "native/ios/#{app_name}"

      # Xcode wants the folder there before the first build fills it.
      def pages_folder(from)
        folder = Pathname(destination_root).realpath.join("tmp/instant_record/compiled/.build-native/Pages")
        FileUtils.mkdir_p(folder)
        from.(folder)
      end

      def mount_path = Rails.application.config.instant_record.mount_path || InstantRecord::DEFAULT_MOUNT_PATH

      def project
        gem_root = Pathname(__dir__).join("../../../..").realpath
        here = Pathname(destination_root).join(folder)
        FileUtils.mkdir_p(here)
        from = ->(path) { Pathname(path).relative_path_from(here.realpath).to_s }
        InstantRecord::Native::XcodeProject.new(
          folder: here, name: app_name, bundle_id: bundle_id,
          package: from.(gem_root.join("native/ios/InstantRecordNative")),
          headers: (from.(gem_root.join("compiled/pipeline/native")) if compiled?),
          libraries: (from.(Pathname(destination_root).realpath.join("tmp/instant_record/compiled/.build-native")) if compiled?),
          pages: (pages_folder(from) if compiled? && hybrid?),
          widgets: (extension if widgets?)
        )
      end
    end
  end
end
