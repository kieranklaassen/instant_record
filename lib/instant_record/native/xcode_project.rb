require "fileutils"
require "pathname"

module InstantRecord
  module Native
    # Writes the Xcode project for a native app whose screens are Ruby: one
    # app target that links the compiled libraries and the renderer package,
    # and a UI test target when the app has UI tests. The project file is
    # this class's output and is never edited by hand: add a Swift file to
    # the app's folder and write the project again.
    #
    #   InstantRecord::Native::XcodeProject.new(
    #     folder: "native/ios/Inbox", name: "Inbox", bundle_id: "dev.instantrecord.Inbox",
    #     package: "../InstantRecordNative", headers: "../../../compiled/pipeline/native",
    #     libraries: "../../../compiled/.build-native"
    #   ).write
    #
    # `folder` holds `<name>/` with the app's Swift files, and `<name>UITests/`
    # when it has any. `package`, `headers` and `libraries` are paths from
    # `folder`: the InstantRecordNative Swift package, the folder with
    # instant_record_native.h, and the folder whose `iphonesimulator`
    # subfolder holds the built libraries. `packages` are other Swift
    # packages the app links, each product's name with its path from
    # `folder`: `packages: { "Maps" => "../../maps" }`. With no
    # `libraries` the app holds no compiled Ruby: its pages come from a server.
    # `pages` is a folder whose files the app carries as `Pages`: the styles
    # and scripts of pages drawn on the device.
    #
    # Font files (.ttf, .otf) in `<name>/` are the app's resources: the
    # renderer registers them when it starts, and a Theme names them. So is a
    # folder of one language, `nl.lproj`, with a Localizable.strings. The
    # language an app falls back on is the CFBundleDevelopmentRegion of its
    # Info.plist, or English.
    #
    # `widgets` names a WidgetKit extension the app carries, "ShopWidgets",
    # whose files are in a folder of that name: Swift, Info.plist and
    # ShopWidgets.entitlements. The app's own entitlements are then
    # `<name>/<name>.entitlements`. The extension is for iOS alone, so an app
    # that also runs on the Mac has no widgets there.
    class XcodeProject
      def initialize(folder:, name:, bundle_id:, package:, headers: nil, libraries: nil, packages: {}, pages: nil, widgets: nil)
        validate_target_name!(:name, name)
        validate_non_empty_string!(:bundle_id, bundle_id)
        validate_non_empty_string!(:package, package)
        raise ArgumentError, "Give headers: and libraries: together" if headers.nil? != libraries.nil?
        validate_non_empty_string!(:headers, headers) unless headers.nil?
        validate_non_empty_string!(:libraries, libraries) unless libraries.nil?
        validate_non_empty_string!(:pages, pages) unless pages.nil?
        unless widgets.nil?
          validate_target_name!(:widgets, widgets)
          if widgets.casecmp?(name) || widgets.casecmp?("#{name}UITests")
            raise ArgumentError, "widgets: must differ from name: and its UI tests target"
          end
        end

        extra_packages = packages.to_a
        seen_products = { "InstantRecordNative" => true }
        extra_packages.each do |product, path|
          validate_non_empty_string!(:packages, product)
          validate_non_empty_string!(:packages, path)
          raise ArgumentError, "duplicate Swift package product: #{product.inspect}" if seen_products[product]
          seen_products[product] = true
        end

        @folder = Pathname(folder)
        @name = name
        @bundle_id = bundle_id
        @packages = [["InstantRecordNative", package]] + extra_packages
        @pages = pages
        @widgets = widgets
        @headers = headers
        @libraries = libraries
      end

      def write
        project = @folder.join("#{@name}.xcodeproj")
        FileUtils.mkdir_p(project.join("xcshareddata/xcschemes"))
        project.join("project.pbxproj").write(pbxproj)
        project.join("xcshareddata/xcschemes/#{@name}.xcscheme").write(scheme)
        project
      end

      def sources = swift_files(@name)
      def fonts = files(@name, ".ttf", ".otf")
      def languages = folders(@name, ".lproj")

      # Xcode writes the project's over the one in Info.plist, so it is taken
      # from there.
      def development_region
        info = @folder.join(@name, "Info.plist")
        return "en" unless info.file?

        content = File.binread(info).force_encoding(Encoding::UTF_8).scrub
        content[%r{<key>CFBundleDevelopmentRegion</key>\s*<string>([\w-]+)</string>}, 1] || "en"
      rescue SystemCallError, EncodingError
        "en"
      end

      def ui_tests = swift_files("#{@name}UITests")

      def widget_sources = @widgets ? swift_files(@widgets) : []

      def pbxproj
        app, tests, widgets = app_target, test_target, (widget_target if @widgets)
        targets = [app, tests, widgets].compact
        linked = [app, widgets].compact

        sections = [
          pbxproj_section("PBXBuildFile", [
            source_build_files(app),
            source_build_files(tests),
            package_build_files(app),
            (build_file(:pages_build, "Pages", "Resources", ref: :pages_file) if @pages),
            (resource_build_files if resources.any?),
            *(widget_build_files(widgets) if widgets)
          ]),
          pbxproj_section("PBXContainerItemProxy", linked.map { |target| container_item_proxy(target) }),
          (pbxproj_section("PBXCopyFilesBuildPhase", [embed_phase(widgets)]) if widgets),
          pbxproj_section("PBXFileReference", [
            source_references(app),
            other_references(app),
            source_references(tests),
            (pages_reference if @pages),
            (file_references(resources, :resource_file) { |file| languages.include?(file) ? "folder" : "file" } if resources.any?),
            product_reference(app),
            product_reference(tests),
            *(widget_references(widgets) if widgets)
          ]),
          pbxproj_section("PBXFrameworksBuildPhase", linked.map { |target| frameworks_phase(target) }),
          (pbxproj_section("PBXResourcesBuildPhase", [resources_phase]) if resources?),
          pbxproj_section("PBXGroup", groups(targets)),
          pbxproj_section("PBXNativeTarget", targets.map { |target| native_target(target) }),
          pbxproj_section("PBXProject", [project_object(targets)]),
          pbxproj_section("PBXSourcesBuildPhase", targets.map { |target| sources_phase(target) }),
          pbxproj_section("PBXTargetDependency", [
            target_dependency(app),
            (target_dependency(widgets, filter: "\n\tplatformFilter = ios;") if widgets)
          ]),
          pbxproj_section("XCBuildConfiguration", [
            configuration(:project_debug, "Debug", PROJECT_SETTINGS + PROJECT_DEBUG_SETTINGS),
            configuration(:project_release, "Release", PROJECT_SETTINGS + PROJECT_RELEASE_SETTINGS),
            *targets.flat_map { |target|
              [configuration(target.kind(:debug), "Debug", target.settings), configuration(target.kind(:release), "Release", target.settings)]
            }
          ]),
          pbxproj_section("XCConfigurationList", [
            configuration_list(:project, "PBXProject", @name),
            *targets.map { |target| configuration_list(target.prefix, "PBXNativeTarget", target.name) }
          ]),
          pbxproj_section("XCLocalSwiftPackageReference", [package_references]),
          pbxproj_section("XCSwiftPackageProductDependency", linked.map { |target| package_products(target) })
        ].compact.join("\n\n")

        <<~PBXPROJ
          // !$*UTF8*$!
          {
          	archiveVersion = 1;
          	classes = {
          	};
          	objectVersion = 60;
          	objects = {

          #{sections}
          	};
          	rootObject = #{id(:project)} /* Project object */;
          }
        PBXPROJ
      end

      private

      def validate_non_empty_string!(field, value)
        unless value.is_a?(String) && !value.strip.empty? && !value.match?(/[\x00-\x1f\x7f]/)
          raise ArgumentError, "invalid #{field}: #{value.inspect}"
        end
      end

      def validate_target_name!(field, value)
        validate_non_empty_string!(field, value)
        if value == "." || value == ".." || value.include?("/") || value.include?("\\")
          raise ArgumentError, "invalid #{field}: #{value.inspect}"
        end
      end

      def package_paths
        @packages.map(&:last).uniq
      end

      def swift_files(subfolder) = files(subfolder, ".swift")

      def files(subfolder, *endings) = entries(subfolder, endings, :file?)
      def folders(subfolder, *endings) = entries(subfolder, endings, :directory?)

      def entries(subfolder, endings, predicate)
        dir = @folder.join(subfolder)
        Dir.children(dir).select do |entry|
          next false unless entry.end_with?(*endings)

          begin
            dir.join(entry).stat.public_send(predicate)
          rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP
            false
          end
        end.sort
      rescue Errno::ENOENT, Errno::ENOTDIR
        []
      end

      def resources = fonts + languages
      def resources? = @pages || resources.any?
    end
  end
end

require_relative "xcode_project/formatting"
require_relative "xcode_project/files"
require_relative "xcode_project/targets"
require_relative "xcode_project/configurations"
require_relative "xcode_project/scheme"
