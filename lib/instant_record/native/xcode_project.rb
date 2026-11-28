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
    # `folder`: `packages: { "Feedback" => "../../feedback" }`. With no
    # `libraries` the app holds no compiled Ruby: its pages come from a server.
    # `pages` is a folder whose files the app carries as `Pages`: the styles
    # and scripts of pages drawn on the device.
    #
    # `widgets` names a WidgetKit extension the app carries, "ShopWidgets",
    # whose files are in a folder of that name: Swift, Info.plist and
    # ShopWidgets.entitlements. The app's own entitlements are then
    # `<name>/<name>.entitlements`. The extension is for iOS alone, so an app
    # that also runs on the Mac has no widgets there.
    class XcodeProject
      def initialize(folder:, name:, bundle_id:, package:, headers: nil, libraries: nil, packages: {}, pages: nil, widgets: nil)
        @folder = Pathname(folder)
        @name = name
        @bundle_id = bundle_id
        @packages = [["InstantRecordNative", package]] + packages.to_a
        raise ArgumentError, "Give headers: and libraries: together" if headers.nil? != libraries.nil?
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
      def ui_tests = swift_files("#{@name}UITests")

      def widget_sources = @widgets ? swift_files(@widgets) : []

      def pbxproj
        app = sources
        tests = ui_tests
        others = [("#{@name}-Bridging-Header.h" if @libraries), "Info.plist", ("#{@name}.entitlements" if @widgets)].compact

        sections = [
          build_files_section(app, tests),
          container_item_proxy_section,
          *embed_section,
          file_references_section(app, others, tests),
          frameworks_build_phase_section,
          *resources_build_phase_section,
          groups_section(app, others, tests),
          native_targets_section,
          project_section,
          sources_build_phases_section(app, tests),
          target_dependency_section,
          build_configurations_section,
          configuration_lists_section,
          local_swift_package_reference_section,
          swift_package_product_dependency_section
        ].join("\n\n")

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

      KINDS = %i[project root_group app_group test_group products_group app_target test_target app_sources test_sources frameworks
        app_product test_product proxy dependency package package_product package_build
        project_configurations app_configurations test_configurations
        project_debug project_release app_debug app_release test_debug test_release
        file other build test_file test_build resources pages_file pages_build
        widget_target widget_group widget_product widget_file widget_build widget_other widget_sources widget_frameworks
        widget_package_product widget_package_build widget_embed widget_embed_build widget_proxy widget_dependency
        widget_configurations widget_debug widget_release].freeze
      KIND_INDEX = KINDS.each_with_index.to_h.freeze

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

      # An object's id: 24 hex digits that say what it is and which one.
      def id(kind, index = 0)
        kind_index = KIND_INDEX.fetch(kind) { raise KeyError, "unknown XcodeProject object kind: #{kind.inspect}" }
        format("1D%02X%020X", kind_index, index)
      end

      # A line, or a few, for every package the app links.
      def each_package
        @packages.each_with_index.map { |(product, path), n| yield product, path, n }.join("\n")
      end

      def swift_files(subfolder)
        dir = @folder.join(subfolder)
        Dir.children(dir).select { |file| file.end_with?(".swift") && dir.join(file).file? }.sort
      rescue Errno::ENOENT, Errno::ENOTDIR
        []
      end

      def pbxproj_section(name, body)
        "/* Begin #{name} section */\n#{body}\n/* End #{name} section */"
      end

      def pbx_object(body)
        body.chomp.gsub(/^(?=.)/, "\t\t")
      end

      def build_files_section(app, tests)
        pbxproj_section("PBXBuildFile", [
          build_file_entries(app, :build, :file),
          build_file_entries(tests, :test_build, :test_file),
          each_package { |product, _, n| package_build_file_entry(product, n) },
          *("\t\t#{id(:pages_build)} /* Pages in Resources */ = {isa = PBXBuildFile; fileRef = #{id(:pages_file)} /* Pages */; };" if @pages),
          *widget_build_files
        ].join("\n"))
      end

      def build_file_entries(files, build_kind, file_kind)
        files.each_with_index.map do |file, n|
          "\t\t#{id(build_kind, n)} /* #{file} in Sources */ = {isa = PBXBuildFile; fileRef = #{id(file_kind, n)} /* #{file} */; };"
        end.join("\n")
      end

      def package_build_file_entry(product, index)
        "\t\t#{id(:package_build, index)} /* #{product} in Frameworks */ = {isa = PBXBuildFile; productRef = #{id(:package_product, index)} /* #{product} */; };"
      end

      def container_item_proxy_section
        pbxproj_section("PBXContainerItemProxy", [
          container_item_proxy(:proxy, :app_target, @name),
          *(container_item_proxy(:widget_proxy, :widget_target, @widgets) if @widgets)
        ].join("\n"))
      end

      def container_item_proxy(kind, target, name)
        pbx_object(<<~PBX)
          #{id(kind)} /* PBXContainerItemProxy */ = {
          	isa = PBXContainerItemProxy;
          	containerPortal = #{id(:project)} /* Project object */;
          	proxyType = 1;
          	remoteGlobalIDString = #{id(target)};
          	remoteInfo = #{name};
          };
        PBX
      end

      # The extension's files, in the order its group lists them.
      def widget_others = ["Info.plist", "#{@widgets}.entitlements"]

      def widget_build_files
        return [] unless @widgets

        [
          *(build_file_entries(widget_sources, :widget_build, :widget_file) unless widget_sources.empty?),
          "\t\t#{id(:widget_package_build)} /* InstantRecordNative in Frameworks */ = {isa = PBXBuildFile; productRef = #{id(:widget_package_product)} /* InstantRecordNative */; };",
          "\t\t#{id(:widget_embed_build)} /* #{@widgets}.appex in Embed Widgets */ = {isa = PBXBuildFile; fileRef = #{id(:widget_product)} /* #{@widgets}.appex */; platformFilter = ios; settings = {ATTRIBUTES = (RemoveHeadersOnCopy, ); }; };"
        ]
      end

      # Puts the extension in the app's PlugIns folder.
      def embed_section
        return [] unless @widgets

        [pbxproj_section("PBXCopyFilesBuildPhase", pbx_object(<<~PBX))]
          #{id(:widget_embed)} /* Embed Widgets */ = {
          	isa = PBXCopyFilesBuildPhase;
          	buildActionMask = 2147483647;
          	dstPath = "";
          	dstSubfolderSpec = 13;
          	files = (
          		#{id(:widget_embed_build)} /* #{@widgets}.appex in Embed Widgets */,
          	);
          	name = "Embed Widgets";
          	runOnlyForDeploymentPostprocessing = 0;
          };
        PBX
      end

      def file_references_section(app, others, tests)
        pbxproj_section("PBXFileReference", [
          file_reference_entries(app, :file) { "sourcecode.swift" },
          file_reference_entries(others, :other) { |file| other_type(file) },
          file_reference_entries(tests, :test_file) { "sourcecode.swift" },
          *(pages_reference if @pages),
          product_reference(:app_product, "#{@name}.app", "wrapper.application"),
          product_reference(:test_product, "#{@name}UITests.xctest", "wrapper.cfbundle"),
          *widget_references
        ].join("\n"))
      end

      def other_type(file)
        return "sourcecode.c.h" if file.end_with?(".h")
        file.end_with?(".entitlements") ? "text.plist.entitlements" : "text.plist.xml"
      end

      def widget_references
        return [] unless @widgets

        [
          *(file_reference_entries(widget_sources, :widget_file) { "sourcecode.swift" } unless widget_sources.empty?),
          file_reference_entries(widget_others, :widget_other) { |file| other_type(file) },
          product_reference(:widget_product, "#{@widgets}.appex", '"wrapper.app-extension"')
        ]
      end

      def file_reference_entries(files, kind)
        files.each_with_index.map { |file, n| file_reference(id(kind, n), file, yield(file)) }.join("\n")
      end

      def file_reference(object_id, file, type)
        quoted = file.match?(/\A[\w.]+\z/) ? file : %("#{file}")
        "\t\t#{object_id} /* #{file} */ = {isa = PBXFileReference; lastKnownFileType = #{type}; path = #{quoted}; sourceTree = \"<group>\"; };"
      end

      def product_reference(kind, product, file_type)
        "\t\t#{id(kind)} /* #{product} */ = {isa = PBXFileReference; explicitFileType = #{file_type}; includeInIndex = 0; path = #{product}; sourceTree = BUILT_PRODUCTS_DIR; };"
      end

      def frameworks_build_phase_section
        files = each_package { |product, _, n| "\t\t#{id(:package_build, n)} /* #{product} in Frameworks */," }
        widget_files = "\t\t#{id(:widget_package_build)} /* InstantRecordNative in Frameworks */,"
        pbxproj_section("PBXFrameworksBuildPhase", [
          frameworks_phase(:frameworks, files),
          *(frameworks_phase(:widget_frameworks, widget_files) if @widgets)
        ].join("\n"))
      end

      def frameworks_phase(kind, files)
        pbx_object(<<~PBX)
          #{id(kind)} /* Frameworks */ = {
          	isa = PBXFrameworksBuildPhase;
          	buildActionMask = 2147483647;
          	files = (
          #{files}
          	);
          	runOnlyForDeploymentPostprocessing = 0;
          };
        PBX
      end

      def pages_reference
        "\t\t#{id(:pages_file)} /* Pages */ = {isa = PBXFileReference; lastKnownFileType = folder; name = Pages; path = \"#{@pages}\"; sourceTree = SOURCE_ROOT; };"
      end

      def resources_build_phase_section
        return [] unless @pages

        [pbxproj_section("PBXResourcesBuildPhase", pbx_object(<<~PBX))]
          #{id(:resources)} /* Resources */ = {
          	isa = PBXResourcesBuildPhase;
          	buildActionMask = 2147483647;
          	files = (
          		#{id(:pages_build)} /* Pages in Resources */,
          	);
          	runOnlyForDeploymentPostprocessing = 0;
          };
        PBX
      end

      def groups_section(app, others, tests)
        pbxproj_section("PBXGroup", [
          group(:root_group, children: [
            group_child(id(:app_group), @name),
            *(group_child(id(:pages_file), "Pages") if @pages),
            group_child(id(:test_group), "#{@name}UITests"),
            *(group_child(id(:widget_group), @widgets) if @widgets),
            group_child(id(:products_group), "Products")
          ]),
          group(:app_group, comment: @name, path: @name, children: group_children(app, :file) + group_children(others, :other)),
          group(:test_group, comment: "#{@name}UITests", path: "#{@name}UITests", children: group_children(tests, :test_file)),
          *widget_groups,
          group(:products_group, comment: "Products", name: "Products", children: [
            group_child(id(:app_product), "#{@name}.app"),
            group_child(id(:test_product), "#{@name}UITests.xctest"),
            *(group_child(id(:widget_product), "#{@widgets}.appex") if @widgets)
          ])
        ].join("\n"))
      end

      def widget_groups
        return [] unless @widgets
        [group(:widget_group, comment: @widgets, path: @widgets, children: group_children(widget_sources, :widget_file) + group_children(widget_others, :widget_other))]
      end

      def group(kind, children:, comment: nil, path: nil, name: nil)
        header = comment ? "#{id(kind)} /* #{comment} */" : id(kind)
        attrs = []
        attrs << "\tpath = #{path};" if path
        attrs << "\tname = #{name};" if name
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

      def group_children(files, kind)
        files.each_with_index.map { |file, n| group_child(id(kind, n), file) }
      end

      def group_child(object_id, label)
        "\t\t#{object_id} /* #{label} */,"
      end

      def native_targets_section
        pbxproj_section("PBXNativeTarget", [
          app_native_target,
          test_native_target,
          *(widget_native_target if @widgets)
        ].join("\n"))
      end

      def app_native_target
        package_deps = each_package { |product, _, n| "\t\t#{id(:package_product, n)} /* #{product} */," }
        pbx_object(<<~PBX)
          #{id(:app_target)} /* #{@name} */ = {
          	isa = PBXNativeTarget;
          	buildConfigurationList = #{id(:app_configurations)} /* Build configuration list for PBXNativeTarget "#{@name}" */;
          	buildPhases = (
          		#{id(:app_sources)} /* Sources */,
          		#{id(:frameworks)} /* Frameworks */,#{"\n\t\t#{id(:resources)} /* Resources */," if @pages}#{"\n\t\t#{id(:widget_embed)} /* Embed Widgets */," if @widgets}
          	);
          	buildRules = (
          	);
          	dependencies = (#{"\n\t\t#{id(:widget_dependency)} /* PBXTargetDependency */," if @widgets}
          	);
          	name = #{@name};
          	packageProductDependencies = (
          #{package_deps}
          	);
          	productName = #{@name};
          	productReference = #{id(:app_product)} /* #{@name}.app */;
          	productType = "com.apple.product-type.application";
          };
        PBX
      end

      def test_native_target
        pbx_object(<<~PBX)
          #{id(:test_target)} /* #{@name}UITests */ = {
          	isa = PBXNativeTarget;
          	buildConfigurationList = #{id(:test_configurations)} /* Build configuration list for PBXNativeTarget "#{@name}UITests" */;
          	buildPhases = (
          		#{id(:test_sources)} /* Sources */,
          	);
          	buildRules = (
          	);
          	dependencies = (
          		#{id(:dependency)} /* PBXTargetDependency */,
          	);
          	name = #{@name}UITests;
          	productName = #{@name}UITests;
          	productReference = #{id(:test_product)} /* #{@name}UITests.xctest */;
          	productType = "com.apple.product-type.bundle.ui-testing";
          };
        PBX
      end

      def widget_native_target
        pbx_object(<<~PBX)
          #{id(:widget_target)} /* #{@widgets} */ = {
          	isa = PBXNativeTarget;
          	buildConfigurationList = #{id(:widget_configurations)} /* Build configuration list for PBXNativeTarget "#{@widgets}" */;
          	buildPhases = (
          		#{id(:widget_sources)} /* Sources */,
          		#{id(:widget_frameworks)} /* Frameworks */,
          	);
          	buildRules = (
          	);
          	dependencies = (
          	);
          	name = #{@widgets};
          	packageProductDependencies = (
          		#{id(:widget_package_product)} /* InstantRecordNative */,
          	);
          	productName = #{@widgets};
          	productReference = #{id(:widget_product)} /* #{@widgets}.appex */;
          	productType = "com.apple.product-type.app-extension";
          };
        PBX
      end

      def project_section
        package_refs = each_package { |_, path, n| %(\t\t#{id(:package, n)} /* XCLocalSwiftPackageReference "#{path}" */,) }
        pbxproj_section("PBXProject", pbx_object(<<~PBX))
          #{id(:project)} /* Project object */ = {
          	isa = PBXProject;
          	attributes = {
          		BuildIndependentTargetsInParallel = 1;
          		LastUpgradeCheck = 2720;
          	};
          	buildConfigurationList = #{id(:project_configurations)} /* Build configuration list for PBXProject "#{@name}" */;
          	compatibilityVersion = "Xcode 15.0";
          	developmentRegion = en;
          	hasScannedForEncodings = 0;
          	knownRegions = (
          		en,
          		Base,
          	);
          	mainGroup = #{id(:root_group)};
          	packageReferences = (
          #{package_refs}
          	);
          	productRefGroup = #{id(:products_group)} /* Products */;
          	projectDirPath = "";
          	projectRoot = "";
          	targets = (
          		#{id(:app_target)} /* #{@name} */,
          		#{id(:test_target)} /* #{@name}UITests */,#{"\n\t\t#{id(:widget_target)} /* #{@widgets} */," if @widgets}
          	);
          };
        PBX
      end

      def sources_build_phases_section(app, tests)
        pbxproj_section("PBXSourcesBuildPhase", [
          sources_phase(:app_sources, :build, app),
          sources_phase(:test_sources, :test_build, tests),
          *(sources_phase(:widget_sources, :widget_build, widget_sources) if @widgets)
        ].join("\n"))
      end

      def sources_phase(phase_kind, build_kind, files)
        entries = files.each_with_index.map { |file, n| "\t\t#{id(build_kind, n)} /* #{file} in Sources */," }.join("\n")
        pbx_object(<<~PBX)
          #{id(phase_kind)} /* Sources */ = {
          	isa = PBXSourcesBuildPhase;
          	buildActionMask = 2147483647;
          	files = (
          #{entries}
          	);
          	runOnlyForDeploymentPostprocessing = 0;
          };
        PBX
      end

      def target_dependency_section
        pbxproj_section("PBXTargetDependency", [
          target_dependency(:dependency, :app_target, @name, :proxy),
          *(target_dependency(:widget_dependency, :widget_target, @widgets, :widget_proxy, filter: "\n\tplatformFilter = ios;") if @widgets)
        ].join("\n"))
      end

      def target_dependency(kind, target, name, proxy, filter: "")
        pbx_object(<<~PBX)
          #{id(kind)} /* PBXTargetDependency */ = {
          	isa = PBXTargetDependency;#{filter}
          	target = #{id(target)} /* #{name} */;
          	targetProxy = #{id(proxy)} /* PBXContainerItemProxy */;
          };
        PBX
      end

      def build_configurations_section
        pbxproj_section("XCBuildConfiguration", [
          configuration(:project_debug, "Debug", project_settings + PROJECT_DEBUG_SETTINGS),
          configuration(:project_release, "Release", project_settings + PROJECT_RELEASE_SETTINGS),
          configuration(:app_debug, "Debug", app_settings),
          configuration(:app_release, "Release", app_settings),
          configuration(:test_debug, "Debug", test_settings),
          configuration(:test_release, "Release", test_settings),
          *(configuration(:widget_debug, "Debug", widget_settings) if @widgets),
          *(configuration(:widget_release, "Release", widget_settings) if @widgets)
        ].join("\n"))
      end

      def configuration_lists_section
        pbxproj_section("XCConfigurationList", [
          configuration_list(:project_configurations, %(PBXProject "#{@name}"), :project_debug, :project_release),
          configuration_list(:app_configurations, %(PBXNativeTarget "#{@name}"), :app_debug, :app_release),
          configuration_list(:test_configurations, %(PBXNativeTarget "#{@name}UITests"), :test_debug, :test_release),
          *(configuration_list(:widget_configurations, %(PBXNativeTarget "#{@widgets}"), :widget_debug, :widget_release) if @widgets)
        ].join("\n"))
      end

      def local_swift_package_reference_section
        pbxproj_section("XCLocalSwiftPackageReference", each_package do |_, path, n|
          pbx_object(<<~PBX)
            #{id(:package, n)} /* XCLocalSwiftPackageReference "#{path}" */ = {
            	isa = XCLocalSwiftPackageReference;
            	relativePath = #{path};
            };
          PBX
        end)
      end

      def swift_package_product_dependency_section
        pbxproj_section("XCSwiftPackageProductDependency", [
          each_package { |product, _, n| package_product(id(:package_product, n), product) },
          *(package_product(id(:widget_package_product), "InstantRecordNative") if @widgets)
        ].join("\n"))
      end

      def package_product(object_id, product)
        pbx_object(<<~PBX)
          #{object_id} /* #{product} */ = {
          	isa = XCSwiftPackageProductDependency;
          	productName = #{product};
          };
        PBX
      end

      def project_settings
        ["ALWAYS_SEARCH_USER_PATHS = NO", "CLANG_ENABLE_MODULES = YES", "IPHONEOS_DEPLOYMENT_TARGET = 17.0", "SDKROOT = iphoneos", "SWIFT_VERSION = 5.0"]
      end

      def app_settings
        ["CODE_SIGN_STYLE = Automatic", "CURRENT_PROJECT_VERSION = 1", "GENERATE_INFOPLIST_FILE = YES",
          "INFOPLIST_FILE = #{@name}/Info.plist",
          "INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES", "INFOPLIST_KEY_UILaunchScreen_Generation = YES",
          "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = UIInterfaceOrientationPortrait",
          %(INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"),
          "MARKETING_VERSION = 0.1",
          %(PRODUCT_BUNDLE_IDENTIFIER = "#{@bundle_id}"), %(PRODUCT_NAME = "$(TARGET_NAME)"),
          'TARGETED_DEVICE_FAMILY = "1,2"'] + (@libraries ? library_settings : mac_settings) + (@widgets ? [%("CODE_SIGN_ENTITLEMENTS[sdk=iphone*]" = "#{@name}/#{@name}.entitlements")] : [])
      end

      def widget_settings
        ["APPLICATION_EXTENSION_API_ONLY = YES", %(CODE_SIGN_ENTITLEMENTS = "#{@widgets}/#{@widgets}.entitlements"), "CODE_SIGN_STYLE = Automatic",
          "CURRENT_PROJECT_VERSION = 1", "GENERATE_INFOPLIST_FILE = YES", %(INFOPLIST_FILE = "#{@widgets}/Info.plist"),
          %(INFOPLIST_KEY_CFBundleDisplayName = "#{@name}"),
          %(LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"), "MARKETING_VERSION = 0.1",
          # An extension's identifier must begin with its app's.
          %(PRODUCT_BUNDLE_IDENTIFIER = "#{@bundle_id}.widgets"), %(PRODUCT_NAME = "$(TARGET_NAME)"), "SKIP_INSTALL = YES",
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
        [%(HEADER_SEARCH_PATHS = "$(SRCROOT)/#{@headers}"),
          %(LIBRARY_SEARCH_PATHS = "$(SRCROOT)/#{@libraries}/$(PLATFORM_NAME)"),
          %(OTHER_LDFLAGS = (\n\t"-linstant_record_app",\n\t"-lspinel_rt",\n)),
          %(SWIFT_OBJC_BRIDGING_HEADER = "#{@name}/#{@name}-Bridging-Header.h")]
      end

      def test_settings
        ["CODE_SIGN_STYLE = Automatic", "GENERATE_INFOPLIST_FILE = YES", %(PRODUCT_BUNDLE_IDENTIFIER = "#{@bundle_id}UITests"),
          %(PRODUCT_NAME = "$(TARGET_NAME)"), "TARGETED_DEVICE_FAMILY = 1", "TEST_TARGET_NAME = #{@name}"]
      end

      def configuration(kind, name, settings)
        lines = settings.sort.map { |setting| "#{setting};".gsub(/^/, "\t\t") }.join("\n")
        pbx_object(<<~PBX)
          #{id(kind)} /* #{name} */ = {
          	isa = XCBuildConfiguration;
          	buildSettings = {
          #{lines}
          	};
          	name = #{name};
          };
        PBX
      end

      def configuration_list(kind, owner, debug, release)
        pbx_object(<<~PBX)
          #{id(kind)} /* Build configuration list for #{owner} */ = {
          	isa = XCConfigurationList;
          	buildConfigurations = (
          		#{id(debug)} /* Debug */,
          		#{id(release)} /* Release */,
          	);
          	defaultConfigurationIsVisible = 0;
          	defaultConfigurationName = Debug;
          };
        PBX
      end

      def buildable(kind, product, target)
        %(<BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "#{id(kind)}" BuildableName = "#{product}" BlueprintName = "#{target}" ReferencedContainer = "container:#{@name}.xcodeproj">\n            </BuildableReference>)
      end
    end
  end
end
