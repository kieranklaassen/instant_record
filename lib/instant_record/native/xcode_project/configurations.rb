module InstantRecord
  module Native
    class XcodeProject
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

      private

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
    end
  end
end
