require "test_helper"
require "rails/generators/test_case"
require "tmpdir"
require "generators/instant_record/ios/ios_generator"

class IosGeneratorTest < Rails::Generators::TestCase
  tests InstantRecord::Generators::IosGenerator
  # A folder for each test: the suite runs in several processes at once.
  setup { self.destination_root = Dir.mktmpdir("ios-generator") }
  teardown { FileUtils.remove_entry(destination_root) }

  test "writes an app that names its first screen and its server, and a project for it" do
    run_generator %w[Shop --screen catalog --server http://localhost:4000 --bundle-id com.acme.Shop]

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |app|
      assert_match 'struct ShopApp: App', app
      assert_match 'Route("catalog")', app
      assert_match '?? "http://localhost:4000"', app
      assert_match 'endpoint: server + "/instant_record"', app
    end
    assert_file "native/ios/Shop/Shop/LibraryEngine.swift", /ir_set_exchange/
    assert_file "native/ios/Shop/Shop/Shop-Bridging-Header.h", /instant_record_native.h/
    assert_file "native/ios/Shop/Shop/Info.plist", /NSAllowsLocalNetworking/
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |project|
      assert_match 'PRODUCT_BUNDLE_IDENTIFIER = "com.acme.Shop";', project
      assert_match "/* ShopApp.swift in Sources */", project
      assert_match "/* LibraryEngine.swift in Sources */", project
      assert_match %r{relativePath = "?.*native/ios/InstantRecordNative"?;}, project
      assert_match %r{HEADER_SEARCH_PATHS = (?:"\$\(SRCROOT\)/.*compiled/pipeline/native"|\(\n\t+"\\"\$\(SRCROOT\)/.*compiled/pipeline/native\\"",\n\t+\));}, project
      assert_match %r{LIBRARY_SEARCH_PATHS = "\$\(SRCROOT\)/\.\./\.\./\.\./tmp/instant_record/compiled/\.build-native/\$\(PLATFORM_NAME\)";}, project
    end
    assert_file "native/ios/Shop/Shop.xcodeproj/xcshareddata/xcschemes/Shop.xcscheme", /BlueprintName = "Shop"/
  end

  test "the paths it writes lead to the package and the header" do
    run_generator %w[Shop --screen catalog]
    folder = File.join(destination_root, "native/ios/Shop")
    project = File.read(File.join(folder, "Shop.xcodeproj/project.pbxproj"))

    assert File.file?(File.expand_path(File.join(project[/relativePath = "?([^;"]+)"?;/, 1], "Package.swift"), folder))
    header_dir = project[%r{HEADER_SEARCH_PATHS = "\$\(SRCROOT\)/(.+)";}, 1] ||
      project[%r{HEADER_SEARCH_PATHS = \(\n\t+"\\"\$\(SRCROOT\)/(.+)\\"",\n\t+\);}, 1]
    assert File.file?(File.expand_path(File.join(header_dir, "instant_record_native.h"), folder))
  end

  test "a hybrid app holds no compiled Ruby" do
    run_generator %w[Shop --hybrid --server http://localhost:4000]

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |app|
      assert_match "HybridView(host: host)", app
      assert_match '?? "http://localhost:4000"', app
      assert_no_match(/AppHost|LibraryEngine|<%/, app)
    end
    assert_no_file "native/ios/Shop/Shop/LibraryEngine.swift"
    assert_no_file "native/ios/Shop/Shop/Shop-Bridging-Header.h"
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |project|
      assert_no_match(/Bridging|linstant_record_app|HEADER_SEARCH|LIBRARY_SEARCH/, project)
      assert_match "/* ShopApp.swift in Sources */", project
    end
  end

  test "a hybrid app with a screen holds both, and the screens its routes may open" do
    FileUtils.mkdir_p(File.join(destination_root, "app/screens"))
    File.write(File.join(destination_root, "app/screens/thread_screen.rb"), "")
    run_generator %w[Shop --hybrid --screen mailbox]

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |app|
      assert_match 'Route("mailbox")', app
      assert_match "screens: rubyScreens", app
    end
    assert_file "native/ios/Shop/Shop/RubyScreens.swift", /\[.*"mailbox".*"thread".*\]/
    assert_file "native/ios/Shop/Shop/LibraryEngine.swift"
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj", /linstant_record_app/
  end

  test "run again with --force, it leaves the app's own file and writes the rest" do
    run_generator %w[Shop --hybrid --screen mailbox]
    File.write(File.join(destination_root, "native/ios/Shop/Shop/ShopApp.swift"), "// mine")
    File.write(File.join(destination_root, "native/ios/Shop/Shop/RubyScreens.swift"), "// old")

    run_generator %w[Shop --hybrid --screen mailbox --force]

    assert_file "native/ios/Shop/Shop/ShopApp.swift", "// mine"
    assert_file "native/ios/Shop/Shop/RubyScreens.swift", /rubyScreens/
  end

  test "the tabs a developer listed are kept, and the config is asked for where the engine is mounted" do
    FileUtils.mkdir_p(File.join(destination_root, "config"))
    File.write(File.join(destination_root, "config/native.yml"), "mine")
    run_generator %w[Shop --hybrid --force]

    assert_file "config/native.yml", "mine"
    assert_file "native/ios/Shop/Shop/ShopApp.swift", %r{mount: "/instant_record"}
  end

  test "a standalone app does not sync, and needs its own Ruby" do
    run_generator %w[Shop --screen mailbox --standalone]
    assert_file "native/ios/Shop/Shop/ShopApp.swift", /, syncs: false\)/

    output = capture(:stderr) { run_generator %w[Other --hybrid --standalone] }
    assert_match "--screen", output
    assert_no_file "native/ios/Other"
  end

  test "an app that draws pages carries their styles" do
    run_generator %w[Shop --hybrid --screen mailbox]
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj", %r{lastKnownFileType = folder; name = Pages; path = ".*\.build-native/Pages"}
    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |app|
      assert_no_match(/syncs: false/, app)
    end
  end

  test "run again, widgets leave the entitlements and links a developer changed" do
    run_generator %w[Shop --hybrid --widgets stock]
    folder = File.join(destination_root, "native/ios/Shop/Shop")
    File.write(File.join(folder, "Shop.entitlements"), "mine")
    File.write(File.join(folder, "WidgetLinks.swift"), "// mine")
    run_generator %w[Shop --hybrid --widgets stock,orders --force]

    assert_file "native/ios/Shop/Shop/Shop.entitlements", "mine"
    assert_file "native/ios/Shop/Shop/WidgetLinks.swift", "// mine"
    assert_file "native/ios/Shop/Shop/AppWidgets.swift", /orders/
  end

  test "an app of neither kind is refused, and nothing is written" do
    output = capture(:stderr) { run_generator %w[Shop] }

    assert_match(/--screen.*--hybrid/, output)
    assert_no_file "native/ios/Shop"
  end

  test "a name that is not a Swift type name is refused, and nothing is written" do
    output = capture(:stderr) { run_generator %w[my-shop --screen catalog] }

    assert_match "Name the app", output
    assert_no_file "native/ios/my-shop"
  end

  test "an app that is already there is not written over" do
    run_generator %w[Shop --screen catalog]
    File.write(File.join(destination_root, "native/ios/Shop/Shop/ShopApp.swift"), "// mine")

    run_generator %w[Shop --screen other --skip]

    assert_file "native/ios/Shop/Shop/ShopApp.swift", "// mine"
  end

  test "widgets are an extension beside the app, that shares a group and a scheme with it" do
    run_generator %w[Shop --screen catalog --widgets stock,open_orders:small+accessoryInline --bundle-id com.acme.Shop]

    assert_file "native/ios/Shop/Shop/ShopApp.swift", /host\.widgets = appWidgets\n        host\.start\(\)/
    assert_file "native/ios/Shop/Shop/AppWidgets.swift" do |app|
      assert_match 'group: "group.com.acme.Shop", scheme: "com.acme.shop"', app
      assert_match '"stock": [.small, .medium, .large],', app
      assert_match '"open_orders": [.small, .accessoryInline],', app
      assert_match "opens: widgetLinks", app
    end
    assert_file "native/ios/Shop/Shop/RubyScreens.swift", /"catalog"/
    assert_file "native/ios/Shop/ShopWidgets/ShopWidgets.swift" do |widgets|
      assert_match "@main\nstruct ShopWidgets: WidgetBundle", widgets
      assert_match 'widget("open_orders", "Open orders", [.small, .accessoryInline])', widgets
      assert_match 'group: "group.com.acme.Shop", scheme: "com.acme.shop"', widgets
      assert_no_match(/<%/, widgets)
    end
    assert_file "native/ios/Shop/ShopWidgets/Info.plist", /com\.apple\.widgetkit-extension/
    assert_file "native/ios/Shop/Shop/Info.plist", %r{<key>CFBundleURLTypes</key>.*<string>com\.acme\.shop</string>.*NSAllowsLocalNetworking}m
    %w[Shop/Shop.entitlements ShopWidgets/ShopWidgets.entitlements].each do |file|
      assert_file "native/ios/Shop/#{file}", %r{application-groups</key>\s*<array>\s*<string>group\.com\.acme\.Shop</string>}
    end
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |project|
      assert_match 'PRODUCT_BUNDLE_IDENTIFIER = "com.acme.Shop.widgets";', project
      assert_match "/* ShopWidgets.swift in Sources */", project
    end
  end

  test "a hybrid app's host, with Ruby or without, is given its widgets" do
    run_generator %w[Shop --hybrid --screen mailbox --widgets stock]
    assert_file "native/ios/Shop/Shop/ShopApp.swift", /app\.widgets = appWidgets\n        app\.start\(\)/

    output = run_generator %w[Page --hybrid --widgets stock]
    assert_file "native/ios/Page/Page/PageApp.swift", /host\.widgets = appWidgets/
    assert_file "native/ios/Page/Page/AppWidgets.swift" do |app|
      assert_no_match(/rubyScreens/, app)
    end
    assert_match "give --screen too", output
    assert_match "app/screens/stock_widget_screen.rb", output
  end

  test "without widgets nothing of theirs is written" do
    run_generator %w[Shop --screen catalog]
    assert_no_file "native/ios/Shop/ShopWidgets"
    assert_no_file "native/ios/Shop/Shop/AppWidgets.swift"
    assert_no_file "native/ios/Shop/Shop/Shop.entitlements"
    assert_file "native/ios/Shop/Shop/Info.plist" do |plist|
      assert_no_match(/CFBundleURLTypes|<%/, plist)
    end
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |project|
      assert_no_match(/appex|entitlements/i, project)
    end
  end

  test "many widgets are listed in groups, for a bundle lists ten at most" do
    run_generator ["Shop", "--screen", "catalog", "--widgets", (1..20).map { |n| "w#{n}" }.join(",")]
    assert_file "native/ios/Shop/ShopWidgets/ShopWidgets.swift" do |widgets|
      assert_equal 20, widgets.scan(/widget\("w\d+"/).size
      assert_equal 3, widgets.scan("private struct ShopWidgets").size
    end
  end

  test "a widget's name or size that is none is refused, and nothing is written" do
    ["", "Stock", "my-widget", "../x", 'a"b', "stock,stock", "stock:huge", "stock:", "a__b", "stock,,orders"].each do |given|
      output = capture(:stderr) { run_generator ["Shop", "--screen", "catalog", "--widgets=#{given}"] }
      assert_match(/widget|size/i, output, given)
      assert_no_file "native/ios/Shop"
    end
  end

  test "an app's own file that has no widgets is named" do
    run_generator %w[Shop --screen catalog]
    assert_match "has no widgets yet", run_generator(%w[Shop --screen catalog --widgets stock --force])
  end
end
