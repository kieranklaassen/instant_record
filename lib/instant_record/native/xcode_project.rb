require "cgi/escape"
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
        named = info.read(encoding: "UTF-8")[%r{<key>CFBundleDevelopmentRegion</key>\s*<string>([\w-]+)</string>}, 1] if info.file?
        named || "en"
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

      def scheme
        app = buildable(:app_target, "#{@name}.app", @name)
        <<~SCHEME
          <?xml version="1.0" encoding="UTF-8"?>
          <Scheme LastUpgradeVersion = "2720" version = "1.7">
             <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
                <BuildActionEntries>
                   <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
                      #{app}
                   </BuildActionEntry>
                </BuildActionEntries>
             </BuildAction>
             <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
                <Testables>
                   <TestableReference skipped = "NO">
                      #{buildable(:test_target, "#{@name}UITests.xctest", "#{@name}UITests")}
                   </TestableReference>
                </Testables>
             </TestAction>
             <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
                <BuildableProductRunnable runnableDebuggingMode = "0">
                   #{app}
                </BuildableProductRunnable>
             </LaunchAction>
          </Scheme>
        SCHEME
      end

      private

      KINDS = %i[project root_group app_group test_group products_group app_target test_target app_sources test_sources app_frameworks
        app_product test_product app_proxy app_dependency package app_package_product app_package_build
        project_configurations app_configurations test_configurations
        project_debug project_release app_debug app_release test_debug test_release
        app_file app_other app_build test_file test_build resources pages_file pages_build
        widget_target widget_group widget_product widget_file widget_build widget_other widget_sources widget_frameworks
        widget_package_product widget_package_build widget_embed widget_embed_build widget_proxy widget_dependency
        widget_configurations widget_debug widget_release resource_file resource_build].freeze
      KIND_INDEX = KINDS.each_with_index.to_h.freeze

      PROJECT_SETTINGS = [
        "ALWAYS_SEARCH_USER_PATHS = NO",
        "CLANG_ENABLE_MODULES = YES",
        "IPHONEOS_DEPLOYMENT_TARGET = 17.0",
        "SDKROOT = iphoneos",
        "SWIFT_VERSION = 5.0"
      ].freeze

      PROJECT_DEBUG_SETTINGS = [
        "DEBUG_INFORMATION_FORMAT = dwarf",
        "ENABLE_TESTABILITY = YES",
        "GCC_OPTIMIZATION_LEVEL = 0",
        "ONLY_ACTIVE_ARCH = YES",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG",
        'SWIFT_OPTIMIZATION_LEVEL = "-Onone"'
      ].freeze

      PROJECT_RELEASE_SETTINGS = [
        'DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym"',
        "SWIFT_COMPILATION_MODE = wholemodule"
      ].freeze

      # `kind` names one of a target's objects for `id`: the app's `:sources`
      # are `:app_sources`. `others` are its files that are not compiled.
      Target = Struct.new(:prefix, :name, :product, :file_type, :type, :sources, :others, :packages, :extra_phases, :dependencies, :settings, keyword_init: true) do
        def kind(part) = :"#{prefix}_#{part}"
      end
      private_constant :Target

      def app_target
        Target.new(prefix: :app, name: @name, product: "#{@name}.app", file_type: "wrapper.application",
          type: "com.apple.product-type.application",
          sources: sources,
          others: [("#{@name}-Bridging-Header.h" if @libraries), "Info.plist", ("#{@name}.entitlements" if @widgets)].compact,
          packages: @packages,
          extra_phases: [([:resources, "Resources"] if resources?), ([:widget_embed, "Embed Widgets"] if @widgets)].compact,
          dependencies: @widgets ? [:widget_dependency] : [],
          settings: app_settings)
      end

      def test_target
        Target.new(prefix: :test, name: "#{@name}UITests", product: "#{@name}UITests.xctest", file_type: "wrapper.cfbundle",
          type: "com.apple.product-type.bundle.ui-testing",
          sources: ui_tests, others: [], packages: [], extra_phases: [], dependencies: [:app_dependency], settings: test_settings)
      end

      def widget_target
        renderer_package = @packages.first
        Target.new(prefix: :widget, name: @widgets, product: "#{@widgets}.appex", file_type: '"wrapper.app-extension"',
          type: "com.apple.product-type.app-extension",
          sources: widget_sources, others: ["Info.plist", "#{@widgets}.entitlements"], packages: [renderer_package],
          extra_phases: [], dependencies: [], settings: widget_settings)
      end

      MAX_OBJECT_INDEX = (1 << 80) - 1
      PBX_ESCAPES = { "\\" => "\\\\", '"' => '\"', "\n" => '\n', "\r" => '\r', "\t" => '\t' }.freeze

      # An object's id: 24 hex digits that say what it is and which one.
      def id(kind, index = 0)
        kind_index = KIND_INDEX.fetch(kind) { raise KeyError, "unknown XcodeProject object kind: #{kind.inspect}" }
        unless index.is_a?(Integer) && index >= 0 && index <= MAX_OBJECT_INDEX
          raise ArgumentError, "XcodeProject object index out of range: #{index.inspect}"
        end
        format("1D%02X%020X", kind_index, index)
      end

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

      def pbx_escape(value)
        value.to_s.gsub(/[\\"\n\r\t]/, PBX_ESCAPES)
      end

      def pbx_quoted(value)
        %("#{pbx_escape(value)}")
      end

      def pbx_string(value)
        str = value.to_s
        if str.match?(/\A[A-Za-z0-9_.\/]+\z/) && !str.include?("//")
          str
        else
          pbx_quoted(str)
        end
      end

      def pbx_comment(text)
        text.to_s.gsub("*/", "* /").gsub(/[\r\n]/, " ")
      end

      def package_paths
        @packages.map(&:last).uniq
      end

      def swift_files(subfolder) = files(subfolder, ".swift")

      def files(subfolder, *endings)
        dir = @folder.join(subfolder)
        Dir.children(dir).select { |file| file.end_with?(*endings) && dir.join(file).file? }.sort
      rescue Errno::ENOENT, Errno::ENOTDIR
        []
      end

      def folders(subfolder, *endings)
        dir = @folder.join(subfolder)
        Dir.children(dir).select { |folder| folder.end_with?(*endings) && dir.join(folder).directory? }.sort
      rescue Errno::ENOENT, Errno::ENOTDIR
        []
      end

      def resources = fonts + languages
      def resources? = @pages || resources.any?

      def resource_build_files
        numbered(resources) { |file, n| build_file(:resource_build, file, "Resources", ref: :resource_file, index: n) }
      end

      def pbxproj_section(name, objects)
        "/* Begin #{name} section */\n#{objects.compact.join("\n")}\n/* End #{name} section */"
      end

      def pbx_object(body)
        body.chomp.gsub(/^(?=.)/, "\t\t")
      end

      def entry(object_id, label)
        "\t\t#{object_id} /* #{pbx_comment(label)} */,"
      end

      def numbered(list)
        list.each_with_index.map { |item, n| yield item, n }.join("\n")
      end

      def source_build_files(target)
        numbered(target.sources) { |file, n| build_file(target.kind(:build), file, "Sources", ref: target.kind(:file), index: n) }
      end

      def package_build_files(target)
        numbered(target.packages) do |(product, _), n|
          build_file(target.kind(:package_build), product, "Frameworks", ref_name: "productRef", ref: target.kind(:package_product), index: n)
        end
      end

      # An empty list still puts a blank line in the app's and the tests' place,
      # and none in the widgets'.
      def widget_build_files(widgets)
        [
          (source_build_files(widgets) unless widgets.sources.empty?),
          package_build_files(widgets),
          build_file(:widget_embed_build, widgets.product, "Embed Widgets", ref: :widget_product,
            extra: " platformFilter = ios; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); };")
        ]
      end

      def build_file(kind, label, phase, ref:, ref_name: "fileRef", index: 0, extra: "")
        comment_label = pbx_comment(label)
        "\t\t#{id(kind, index)} /* #{comment_label} in #{phase} */ = {isa = PBXBuildFile; #{ref_name} = #{id(ref, index)} /* #{comment_label} */;#{extra} };"
      end

      def container_item_proxy(target)
        pbx_object(<<~PBX)
          #{id(target.kind(:proxy))} /* PBXContainerItemProxy */ = {
          	isa = PBXContainerItemProxy;
          	containerPortal = #{id(:project)} /* Project object */;
          	proxyType = 1;
          	remoteGlobalIDString = #{id(target.kind(:target))};
          	remoteInfo = #{pbx_string(target.name)};
          };
        PBX
      end

      def source_references(target)
        file_references(target.sources, target.kind(:file)) { "sourcecode.swift" }
      end

      def other_references(target)
        file_references(target.others, target.kind(:other)) { |file| other_type(file) }
      end

      def other_type(file)
        return "sourcecode.c.h" if file.end_with?(".h")
        file.end_with?(".entitlements") ? "text.plist.entitlements" : "text.plist.xml"
      end

      def widget_references(widgets)
        [
          (source_references(widgets) unless widgets.sources.empty?),
          other_references(widgets),
          product_reference(widgets)
        ]
      end

      def file_references(files, kind)
        numbered(files) do |file, n|
          "\t\t#{id(kind, n)} /* #{pbx_comment(file)} */ = {isa = PBXFileReference; lastKnownFileType = #{yield file}; path = #{pbx_string(file)}; sourceTree = \"<group>\"; };"
        end
      end

      def product_reference(target)
        "\t\t#{id(target.kind(:product))} /* #{pbx_comment(target.product)} */ = {isa = PBXFileReference; explicitFileType = #{target.file_type}; includeInIndex = 0; path = #{pbx_string(target.product)}; sourceTree = BUILT_PRODUCTS_DIR; };"
      end

      def pages_reference
        "\t\t#{id(:pages_file)} /* Pages */ = {isa = PBXFileReference; lastKnownFileType = folder; name = Pages; path = #{pbx_quoted(@pages)}; sourceTree = SOURCE_ROOT; };"
      end

      def sources_phase(target)
        build_phase(target.kind(:sources), "Sources", numbered(target.sources) { |file, n| entry(id(target.kind(:build), n), "#{file} in Sources") })
      end

      def frameworks_phase(target)
        build_phase(target.kind(:frameworks), "Frameworks",
          numbered(target.packages) { |(product, _), n| entry(id(target.kind(:package_build), n), "#{product} in Frameworks") })
      end

      def resources_phase
        entries = [(entry(id(:pages_build), "Pages in Resources") if @pages)]
        entries += resources.each_with_index.map { |file, n| entry(id(:resource_build, n), "#{file} in Resources") }
        build_phase(:resources, "Resources", entries.compact.join("\n"))
      end

      def build_phase(kind, label, files)
        pbx_object(<<~PBX)
          #{id(kind)} /* #{label} */ = {
          	isa = PBX#{label}BuildPhase;
          	buildActionMask = 2147483647;
          	files = (
          #{files}
          	);
          	runOnlyForDeploymentPostprocessing = 0;
          };
        PBX
      end

      # Puts the extension in the app's PlugIns folder.
      def embed_phase(widgets)
        pbx_object(<<~PBX)
          #{id(:widget_embed)} /* Embed Widgets */ = {
          	isa = PBXCopyFilesBuildPhase;
          	buildActionMask = 2147483647;
          	dstPath = "";
          	dstSubfolderSpec = 13;
          	files = (
          #{entry(id(:widget_embed_build), "#{widgets.product} in Embed Widgets")}
          	);
          	name = "Embed Widgets";
          	runOnlyForDeploymentPostprocessing = 0;
          };
        PBX
      end

      def groups(targets)
        folders = targets.map { |target| entry(id(target.kind(:group)), target.name) }
        folders.insert(1, entry(id(:pages_file), "Pages")) if @pages
        [
          group(:root_group, children: [*folders, entry(id(:products_group), "Products")]),
          *targets.map { |target| group(target.kind(:group), comment: target.name, path: target.name, children: target_files(target)) },
          group(:products_group, comment: "Products", name: "Products",
            children: targets.map { |target| entry(id(target.kind(:product)), target.product) })
        ]
      end

      def target_files(target)
        listed = { file: target.sources, other: target.others }.flat_map do |part, files|
          files.each_with_index.map { |file, n| entry(id(target.kind(part), n), file) }
        end
        return listed unless target.prefix == :app

        listed + resources.each_with_index.map { |file, n| entry(id(:resource_file, n), file) }
      end

      def group(kind, children:, comment: nil, path: nil, name: nil)
        header = comment ? "#{id(kind)} /* #{pbx_comment(comment)} */" : id(kind)
        attrs = []
        attrs << "\tpath = #{pbx_string(path)};" if path
        attrs << "\tname = #{pbx_string(name)};" if name
        attrs << %(\tsourceTree = "<group>";)

        pbx_object(<<~PBX)
          #{header} = {
          	isa = PBXGroup;
          	children = (
          #{children.join("\n")}
          	);
          #{attrs.join("\n")}
          };
        PBX
      end

      def native_target(target)
        phases = [[target.kind(:sources), "Sources"], ([target.kind(:frameworks), "Frameworks"] if target.packages.any?), *target.extra_phases].compact
        products = numbered(target.packages) { |(product, _), n| entry(id(target.kind(:package_product), n), product) }
        comment_name = pbx_comment(target.name)
        pbx_object(<<~PBX)
          #{id(target.kind(:target))} /* #{comment_name} */ = {
          	isa = PBXNativeTarget;
          	buildConfigurationList = #{id(target.kind(:configurations))} /* Build configuration list for PBXNativeTarget "#{comment_name}" */;
          	buildPhases = (
          #{phases.map { |kind, label| entry(id(kind), label) }.join("\n")}
          	);
          	buildRules = (
          	);
          	dependencies = (#{target.dependencies.map { |kind| "\n#{entry(id(kind), "PBXTargetDependency")}" }.join}
          	);
          	name = #{pbx_string(target.name)};#{"\n\tpackageProductDependencies = (\n#{products}\n\t);" if target.packages.any?}
          	productName = #{pbx_string(target.name)};
          	productReference = #{id(target.kind(:product))} /* #{pbx_comment(target.product)} */;
          	productType = "#{target.type}";
          };
        PBX
      end

      def project_object(targets)
        regions = %w[en Base] | [development_region] | languages.map { |folder| File.basename(folder, ".lproj") }
        package_refs = numbered(package_paths) { |path, n| entry(id(:package, n), %(XCLocalSwiftPackageReference "#{path}")) }
        pbx_object(<<~PBX)
          #{id(:project)} /* Project object */ = {
          	isa = PBXProject;
          	attributes = {
          		BuildIndependentTargetsInParallel = 1;
          		LastUpgradeCheck = 2720;
          	};
          	buildConfigurationList = #{id(:project_configurations)} /* Build configuration list for PBXProject "#{pbx_comment(@name)}" */;
          	compatibilityVersion = "Xcode 15.0";
          	developmentRegion = #{pbx_string(development_region)};
          	hasScannedForEncodings = 0;
          	knownRegions = (
          #{regions.map { |region| "\t\t#{pbx_string(region)}," }.join("\n")}
          	);
          	mainGroup = #{id(:root_group)};
          	packageReferences = (
          #{package_refs}
          	);
          	productRefGroup = #{id(:products_group)} /* Products */;
          	projectDirPath = "";
          	projectRoot = "";
          	targets = (
          #{targets.map { |target| entry(id(target.kind(:target)), target.name) }.join("\n")}
          	);
          };
        PBX
      end

      def target_dependency(target, filter: "")
        pbx_object(<<~PBX)
          #{id(target.kind(:dependency))} /* PBXTargetDependency */ = {
          	isa = PBXTargetDependency;#{filter}
          	target = #{id(target.kind(:target))} /* #{pbx_comment(target.name)} */;
          	targetProxy = #{id(target.kind(:proxy))} /* PBXContainerItemProxy */;
          };
        PBX
      end

      def package_references
        numbered(package_paths) do |path, n|
          pbx_object(<<~PBX)
            #{id(:package, n)} /* XCLocalSwiftPackageReference "#{pbx_comment(path)}" */ = {
            	isa = XCLocalSwiftPackageReference;
            	relativePath = #{pbx_string(path)};
            };
          PBX
        end
      end

      def package_products(target)
        numbered(target.packages) do |(product, _), n|
          pbx_object(<<~PBX)
            #{id(target.kind(:package_product), n)} /* #{pbx_comment(product)} */ = {
            	isa = XCSwiftPackageProductDependency;
            	productName = #{pbx_string(product)};
            };
          PBX
        end
      end

      def app_settings
        ["CODE_SIGN_STYLE = Automatic", "CURRENT_PROJECT_VERSION = 1", "GENERATE_INFOPLIST_FILE = YES",
          "INFOPLIST_FILE = #{pbx_string("#{@name}/Info.plist")}",
          "INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES", "INFOPLIST_KEY_UILaunchScreen_Generation = YES",
          "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = UIInterfaceOrientationPortrait",
          %(INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"),
          "MARKETING_VERSION = 0.1",
          "PRODUCT_BUNDLE_IDENTIFIER = #{pbx_quoted(@bundle_id)}", %(PRODUCT_NAME = "$(TARGET_NAME)"),
          'TARGETED_DEVICE_FAMILY = "1,2"'] + (@libraries ? library_settings : mac_settings) + (@widgets ? [%("CODE_SIGN_ENTITLEMENTS[sdk=iphone*]" = #{pbx_quoted("#{@name}/#{@name}.entitlements")})] : [])
      end

      def widget_settings
        ["APPLICATION_EXTENSION_API_ONLY = YES", "CODE_SIGN_ENTITLEMENTS = #{pbx_quoted("#{@widgets}/#{@widgets}.entitlements")}", "CODE_SIGN_STYLE = Automatic",
          "CURRENT_PROJECT_VERSION = 1", "GENERATE_INFOPLIST_FILE = YES", "INFOPLIST_FILE = #{pbx_quoted("#{@widgets}/Info.plist")}",
          "INFOPLIST_KEY_CFBundleDisplayName = #{pbx_quoted(@name)}",
          %(LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"), "MARKETING_VERSION = 0.1",
          # An extension's identifier must begin with its app's.
          "PRODUCT_BUNDLE_IDENTIFIER = #{pbx_quoted("#{@bundle_id}.widgets")}", %(PRODUCT_NAME = "$(TARGET_NAME)"), "SKIP_INSTALL = YES",
          'TARGETED_DEVICE_FAMILY = "1,2"']
      end

      # The compiled libraries are built for iOS. An app without them also
      # runs on the Mac, from the same source.
      def mac_settings
        ["SDKROOT = auto", %(SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx"), "SUPPORTS_MACCATALYST = NO",
          "MACOSX_DEPLOYMENT_TARGET = 14.0",
          %("LD_RUNPATH_SEARCH_PATHS[sdk=macosx*]" = "@executable_path/../Frameworks")]
      end

      def library_settings
        [search_path_setting("HEADER_SEARCH_PATHS", "$(SRCROOT)/#{@headers}"),
          search_path_setting("LIBRARY_SEARCH_PATHS", "$(SRCROOT)/#{@libraries}/$(PLATFORM_NAME)"),
          %(OTHER_LDFLAGS = (\n\t"-linstant_record_app",\n\t"-lspinel_rt",\n)),
          "SWIFT_OBJC_BRIDGING_HEADER = #{pbx_quoted("#{@name}/#{@name}-Bridging-Header.h")}"]
      end

      def search_path_setting(key, value)
        if value.match?(/[\s"'\\]/)
          quoted = %("#{value.gsub(/([\\"])/, '\\\\\1')}")
          "#{key} = (\n\t#{pbx_quoted(quoted)},\n)"
        else
          "#{key} = #{pbx_quoted(value)}"
        end
      end

      def test_settings
        ["CODE_SIGN_STYLE = Automatic", "GENERATE_INFOPLIST_FILE = YES", "PRODUCT_BUNDLE_IDENTIFIER = #{pbx_quoted("#{@bundle_id}UITests")}",
          %(PRODUCT_NAME = "$(TARGET_NAME)"), "TARGETED_DEVICE_FAMILY = 1", "TEST_TARGET_NAME = #{pbx_string(@name)}"]
      end

      def configuration(kind, name, settings)
        lines = settings.sort.map { |setting| "#{setting};".gsub(/^/, "\t\t") }.join("\n")
        pbx_object(<<~PBX)
          #{id(kind)} /* #{pbx_comment(name)} */ = {
          	isa = XCBuildConfiguration;
          	buildSettings = {
          #{lines}
          	};
          	name = #{pbx_string(name)};
          };
        PBX
      end

      def configuration_list(prefix, isa, name)
        pbx_object(<<~PBX)
          #{id(:"#{prefix}_configurations")} /* Build configuration list for #{isa} "#{pbx_comment(name)}" */ = {
          	isa = XCConfigurationList;
          	buildConfigurations = (
          		#{id(:"#{prefix}_debug")} /* Debug */,
          		#{id(:"#{prefix}_release")} /* Release */,
          	);
          	defaultConfigurationIsVisible = 0;
          	defaultConfigurationName = Debug;
          };
        PBX
      end

      def buildable(kind, product, target)
        %(<BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "#{id(kind)}" BuildableName = "#{CGI.escapeHTML(product)}" BlueprintName = "#{CGI.escapeHTML(target)}" ReferencedContainer = "container:#{CGI.escapeHTML(@name)}.xcodeproj">\n            </BuildableReference>)
      end
    end
  end
end
