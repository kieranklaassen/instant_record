require "open3"
require "pathname"
require "rbconfig"
require "test_helper"
require "rails"
require "rails/generators/test_case"
require "tmpdir"
require "generators/instant_record/ios/ios_generator"

class IosGeneratorTest < Rails::Generators::TestCase
  tests InstantRecord::Generators::IosGenerator

  setup { self.destination_root = Dir.mktmpdir("ios-generator") }
  teardown { FileUtils.remove_entry(destination_root) if destination_root && Dir.exist?(destination_root) }

  test "compiled app writes Swift app, Info.plist, engine, bridging header, and Xcode project without hybrid or widget files" do
    output = run_generator %w[Shop --screen catalog]

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, "struct ShopApp: App"
      assert_includes content, 'let rawServer = defaults.string(forKey: "server") ?? "http://localhost:3000"'
      assert_includes content, "guard let server = ServerAddress.normalized(rawServer) else {"
      assert_includes content, 'fatalError("Not a server\'s address: \\(rawServer)")'
      assert_includes content, 'root: Route("catalog")'
      assert_includes content, 'server + "/instant_record"'
      refute_includes content, "normalizedServer"
      refute_includes content, "validatedServer"
      refute_includes content, "isValidServerHost"
      refute_includes content, "syncs: false"
      refute_includes content, "host.widgets = appWidgets"
    end

    assert_file "native/ios/Shop/Shop/Info.plist" do |content|
      assert_includes content, "<key>NSAllowsLocalNetworking</key>"
      refute_includes content, "CFBundleURLTypes"
    end

    assert_file "native/ios/Shop/Shop/LibraryEngine.swift",
      File.read(File.expand_path("../lib/generators/instant_record/ios/templates/LibraryEngine.swift", __dir__))
    assert_file "native/ios/Shop/Shop/Shop-Bridging-Header.h", %(#include "instant_record_native.h"\n)

    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |content|
      assert_includes content, 'PRODUCT_BUNDLE_IDENTIFIER = "com.example.Shop";'
      assert_includes content, "ShopApp.swift"
      assert_includes content, "LibraryEngine.swift"
      assert_includes content, "Shop-Bridging-Header.h"
      assert_includes content, "HEADER_SEARCH_PATHS"
      assert_includes content, "LIBRARY_SEARCH_PATHS"
      refute_includes content, "ShopWidgets"
    end

    assert_file "native/ios/Shop/Shop.xcodeproj/xcshareddata/xcschemes/Shop.xcscheme" do |content|
      assert_includes content, 'BuildableName = "Shop.app"'
    end

    assert_no_file "native/ios/Shop/Shop/RubyScreens.swift"
    assert_no_file "config/native.yml"
    assert_no_file "native/ios/Shop/Shop/AppWidgets.swift"
    assert_no_file "native/ios/Shop/Shop/WidgetLinks.swift"
    assert_no_file "native/ios/Shop/Shop/Shop.entitlements"
    assert_no_file "native/ios/Shop/ShopWidgets/ShopWidgets.swift"

    assert_includes output, 'bin/rails "instant_record:native[iphonesimulator]"'
    assert_includes output, "xcodebuild -project native/ios/Shop/Shop.xcodeproj -scheme Shop"
  end

  test "standalone app emits syncs: false in ShopApp.swift" do
    run_generator %w[Shop --screen catalog --standalone]

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, ", syncs: false)"
    end
    assert_no_file "config/native.yml"
    assert_no_file "native/ios/Shop/Shop/RubyScreens.swift"
  end

  test "hybrid-only app writes HybridApp.swift, Info.plist, config/native.yml, and project without compiled library files" do
    output = run_generator %w[Shop --hybrid]

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, "struct ShopApp: App"
      assert_includes content, "@StateObject private var host: HybridHost"
      assert_includes content, 'HybridHost(server: server, mount: "/instant_record", views: views, capabilities: capabilities, releases: releases)'
      assert_includes content, "HybridView(host: host)"
      refute_includes content, "LibraryEngine"
      refute_includes content, "AppHost"
    end

    assert_file "native/ios/Shop/Shop/Info.plist"
    assert_file "config/native.yml" do |content|
      assert_includes content, 'tint: "#2F6CA3"'
      assert_includes content, "tabs:"
    end

    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |content|
      assert_includes content, "ShopApp.swift"
      refute_includes content, "LibraryEngine.swift"
      refute_includes content, "Bridging-Header"
      refute_includes content, "HEADER_SEARCH_PATHS"
      refute_includes content, "Pages in Resources"
    end

    assert_no_file "native/ios/Shop/Shop/LibraryEngine.swift"
    assert_no_file "native/ios/Shop/Shop/Shop-Bridging-Header.h"
    assert_no_file "native/ios/Shop/Shop/RubyScreens.swift"
    refute Dir.exist?(File.join(destination_root, "tmp/instant_record/compiled/.build-native/Pages"))

    assert_includes output, "List your tabs in config/native.yml."
    refute_includes output, "instant_record:native[iphonesimulator]"
  end

  test "hybrid and compiled app writes RubyScreens.swift from destination_root, Pages dir, library files, and config/native.yml" do
    write_dest("app/screens/orders_screen.rb", "class OrdersScreen < InstantRecord::Native::Screen; end\n")
    write_dest("app/screens/about_screen.rb", "class AboutScreen < InstantRecord::Native::Screen; end\n")
    write_dest("app/screens/stock_widget_screen.rb", "class StockWidgetScreen < InstantRecord::Native::Widget; end\n")

    with_rails_root(nil) do
      run_generator %w[Shop --hybrid --screen catalog]
    end

    assert_file "native/ios/Shop/Shop/RubyScreens.swift" do |content|
      assert_includes content, 'let rubyScreens: Set<String> = ["about", "catalog", "orders"]'
      refute_includes content, "stock_widget"
    end

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, 'let app = AppHost(engine: engine, root: Route("catalog")'
      assert_includes content, "screens: rubyScreens"
    end

    assert_file "native/ios/Shop/Shop/LibraryEngine.swift"
    assert_file "native/ios/Shop/Shop/Shop-Bridging-Header.h"
    assert_file "config/native.yml"
    assert Dir.exist?(File.join(destination_root, "tmp/instant_record/compiled/.build-native/Pages"))

    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |content|
      assert_includes content, "RubyScreens.swift"
      assert_includes content, "Pages in Resources"
      assert_includes content, "HEADER_SEARCH_PATHS"
    end
  end

  test "widgets write extension target, entitlements, links, URL scheme, RubyScreens, and accurate widget_steps from destination_root" do
    write_dest("app/screens/stock_widget_screen.rb", "class StockWidgetScreen < InstantRecord::Native::Widget; end\n")

    output = Dir.mktmpdir("other-rails-root") do |other_root|
      FileUtils.mkdir_p(File.join(other_root, "app/screens"))
      File.write(File.join(other_root, "app/screens/wrong_screen.rb"), "")
      File.write(File.join(other_root, "app/screens/orders_widget_screen.rb"), "")

      with_rails_root(Pathname(other_root)) do
        run_generator %w[Shop --screen catalog --widgets stock,orders:small+accessoryCircular]
      end
    end

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, "host.widgets = appWidgets"
    end

    assert_file "native/ios/Shop/Shop/AppWidgets.swift" do |content|
      assert_includes content, 'let appWidgets = Widgets(group: "group.com.example.Shop", scheme: "com.example.shop", kinds: ['
      assert_includes content, '"stock": [.small, .medium, .large],'
      assert_includes content, '"orders": [.small, .accessoryCircular],'
    end

    assert_file "native/ios/Shop/ShopWidgets/ShopWidgets.swift" do |content|
      assert_includes content, "struct ShopWidgets: WidgetBundle"
      assert_includes content, 'widget("stock", "Stock", [.small, .medium, .large])'
      assert_includes content, 'widget("orders", "Orders", [.small, .accessoryCircular])'
      assert_includes content, 'group: "group.com.example.Shop", scheme: "com.example.shop"'
    end

    assert_file "native/ios/Shop/ShopWidgets/Info.plist" do |content|
      assert_includes content, "com.apple.widgetkit-extension"
    end

    %w[native/ios/Shop/Shop/Shop.entitlements native/ios/Shop/ShopWidgets/ShopWidgets.entitlements].each do |path|
      assert_file path do |content|
        assert_includes content, "<string>group.com.example.Shop</string>"
      end
    end

    assert_file "native/ios/Shop/Shop/WidgetLinks.swift" do |content|
      assert_includes content, "let widgetLinks: Set<String> = []"
    end

    assert_file "native/ios/Shop/Shop/Info.plist" do |content|
      assert_includes content, "<key>CFBundleURLTypes</key>"
      assert_includes content, "<string>com.example.Shop</string>"
      assert_includes content, "<string>com.example.shop</string>"
    end

    assert_file "native/ios/Shop/Shop/RubyScreens.swift" do |content|
      assert_includes content, 'let rubyScreens: Set<String> = ["catalog"]'
    end

    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |content|
      assert_includes content, "com.apple.product-type.app-extension"
      assert_includes content, 'PRODUCT_BUNDLE_IDENTIFIER = "com.example.Shop.widgets";'
    end

    assert_includes output, "Write app/screens/orders_widget_screen.rb: a class under InstantRecord::Native::Widget."
    refute_includes output, "stock_widget_screen.rb"
    refute_includes output, "ShopApp.swift is yours and has no widgets yet"
    refute_includes output, "Nothing draws the widgets"
    assert_includes output, "App Group group.com.example.Shop."
  end

  test "widgets accept whitespace around sizes and warn on existing ShopApp without appWidgets or hybrid-only widgets" do
    write_dest("native/ios/Shop/Shop/ShopApp.swift", "// custom app without widgets\n")

    output = run_generator ["Shop", "--screen", "catalog", "--widgets", "stock: small + large, orders: medium", "--force"]

    assert_file "native/ios/Shop/Shop/AppWidgets.swift" do |content|
      assert_includes content, '"stock": [.small, .large],'
      assert_includes content, '"orders": [.medium],'
    end
    assert_includes output, "ShopApp.swift is yours and has no widgets yet: give its host `widgets = appWidgets` before it starts."

    hybrid_output = run_generator %w[HybridShop --hybrid --widgets stock]
    assert_file "native/ios/HybridShop/HybridShop/HybridShopApp.swift" do |content|
      assert_includes content, "host.widgets = appWidgets"
    end
    assert_includes hybrid_output, "Nothing draws the widgets of an app with no Ruby screens: give --screen too."
  end

  test "re-run with --force preserves user-owned files while refreshing generated files" do
    run_generator %w[Shop --hybrid --screen catalog --widgets stock]

    user_owned = {
      "native/ios/Shop/Shop/ShopApp.swift" => "// custom ShopApp with appWidgets\n",
      "native/ios/Shop/Shop/Shop.entitlements" => "<!-- custom app entitlements -->\n",
      "native/ios/Shop/ShopWidgets/ShopWidgets.entitlements" => "<!-- custom widget entitlements -->\n",
      "native/ios/Shop/Shop/WidgetLinks.swift" => "let widgetLinks: Set<String> = [\"cart\"]\n",
      "config/native.yml" => "tint: \"#111111\"\n"
    }
    user_owned.each { |path, body| write_dest(path, body) }

    write_dest("app/screens/cart_screen.rb", "class CartScreen < InstantRecord::Native::Screen; end\n")
    write_dest("native/ios/Shop/Shop/CartView.swift", "import SwiftUI\n")

    run_generator %w[Shop --hybrid --screen catalog --widgets stock,orders:small --bundle-id com.acme.Shop --force]

    user_owned.each do |path, body|
      assert_file path, body
    end

    assert_file "native/ios/Shop/Shop/Info.plist" do |content|
      assert_includes content, "<string>com.acme.Shop</string>"
      assert_includes content, "<string>com.acme.shop</string>"
    end
    assert_file "native/ios/Shop/Shop/RubyScreens.swift" do |content|
      assert_includes content, 'let rubyScreens: Set<String> = ["cart", "catalog"]'
    end
    assert_file "native/ios/Shop/Shop/AppWidgets.swift" do |content|
      assert_includes content, 'group: "group.com.acme.Shop"'
      assert_includes content, '"orders": [.small],'
    end
    assert_file "native/ios/Shop/ShopWidgets/ShopWidgets.swift" do |content|
      assert_includes content, 'widget("orders", "Orders", [.small])'
    end
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |content|
      assert_includes content, "CartView.swift"
      assert_includes content, 'PRODUCT_BUNDLE_IDENTIFIER = "com.acme.Shop";'
    end
  end

  test "--pretend writes no files or Xcode project" do
    run_generator %w[Shop --hybrid --screen catalog --widgets stock --pretend]

    assert_no_file "native/ios/Shop/Shop/ShopApp.swift"
    assert_no_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj"
    assert_no_file "native/ios/Shop/Shop.xcodeproj/xcshareddata/xcschemes/Shop.xcscheme"
    assert_no_file "config/native.yml"
    refute Dir.exist?(File.join(destination_root, "native"))
    refute Dir.exist?(File.join(destination_root, "tmp"))
  end

  test "custom --bundle-id, --server, and configured mount_path propagate cleanly and fall back when Rails.application is absent" do
    with_rails_application(nil) do
      run_generator %w[Shop --screen catalog --bundle-id com.acme.My-Shop --server https://shop.example.com:8443]
    end

    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, 'let rawServer = defaults.string(forKey: "server") ?? "https://shop.example.com:8443"'
      assert_includes content, "guard let server = ServerAddress.normalized(rawServer) else {"
      assert_includes content, 'server + "/instant_record"'
    end
    assert_file "native/ios/Shop/Shop.xcodeproj/project.pbxproj" do |content|
      assert_includes content, 'PRODUCT_BUNDLE_IDENTIFIER = "com.acme.My-Shop";'
    end

    bare_app = Struct.new(:config).new(Object.new)
    with_rails_application(bare_app) do
      run_generator %w[BareShop --hybrid]
    end
    assert_file "native/ios/BareShop/BareShop/BareShopApp.swift" do |content|
      assert_includes content, 'mount: "/instant_record"'
    end

    custom_ir = Struct.new(:mount_path).new("/custom_sync")
    custom_app = Struct.new(:config).new(Struct.new(:instant_record).new(custom_ir))
    with_rails_application(custom_app) do
      run_generator %w[CustomShop --hybrid --screen catalog]
    end
    assert_file "native/ios/CustomShop/CustomShop/CustomShopApp.swift" do |content|
      assert_includes content, 'address + "/custom_sync"'
      assert_includes content, 'mount: "/custom_sync"'
    end
  end

  test "rejects invalid app names and mode combinations with Thor::Error" do
    %w[shop 1Shop My-Shop].push("My Shop", "Shop\nEvil", "").each do |bad_name|
      error = assert_raises(Thor::Error, "expected #{bad_name.inspect} to fail") do
        run_generator [bad_name, "--screen", "catalog"]
      end
      assert_match(/starting with a capital/i, error.message)
    end

    error = assert_raises(Thor::Error) { run_generator %w[Shop] }
    assert_includes error.message, "--screen"
    assert_includes error.message, "--hybrid"

    [
      %w[Shop --standalone],
      %w[Shop --standalone --hybrid]
    ].each do |args|
      error = assert_raises(Thor::Error) { run_generator args }
      assert_includes error.message, "--standalone"
      assert_includes error.message, "--screen"
    end

    error = assert_raises(Thor::Error) { run_generator %w[Shop --standalone --hybrid --screen catalog] }
    assert_includes error.message, "--standalone"
    assert_includes error.message, "--hybrid"
  end

  test "validates --bundle-id both with and without --widgets" do
    invalid_ids = ["", "123.shop", "com.example.Shop!", 'com.example.Shop"', "com.example.Shop\nfoo", "com.example..Shop", "com.example.", ".com.example.Shop", "com example"]

    invalid_ids.each do |bad_id|
      error = assert_raises(Thor::Error, "expected #{bad_id.inspect} to fail without --widgets") do
        run_generator ["Shop", "--screen", "catalog", "--bundle-id", bad_id]
      end
      assert_match(/bundle identifier/i, error.message)
    end

    error = assert_raises(Thor::Error) do
      run_generator ["Shop", "--screen", "catalog", "--widgets", "stock", "--bundle-id", "bad id!"]
    end
    assert_match(/bundle identifier/i, error.message)
  end

  test "validates --screen against native screen naming rules" do
    invalid_screens = ["", "   ", "Catalog", "two-words", "a__b", "a_1", "_catalog", 'catalog")', "catalog\nfoo"]

    invalid_screens.each do |bad_screen|
      error = assert_raises(Thor::Error, "expected #{bad_screen.inspect} to fail") do
        run_generator ["Shop", "--screen", bad_screen]
      end
      assert_match(/screen/i, error.message)
    end

    error = assert_raises(Thor::Error) do
      run_generator ["Shop", "--hybrid", "--screen", ""]
    end
    assert_match(/screen/i, error.message)
  end

  test "validates --server as an http or https URL safe for Swift string literals" do
    invalid_servers = [
      "",
      "   ",
      "localhost:3000",
      "ftp://example.com",
      "javascript:alert(1)",
      "http://",
      "https:///path",
      "http://:3000",
      "http://localhost:notaport",
      "http://[::1",
      'http://localhost:3000"',
      'http://localhost:3000\\(evil)',
      "http://localhost:3000\n// injected",
      "http://localhost:3000 with space"
    ]

    invalid_servers.each do |bad_server|
      error = assert_raises(Thor::Error, "expected #{bad_server.inspect} to fail") do
        run_generator ["Shop", "--screen", "catalog", "--server", bad_server]
      end
      assert_match(/server/i, error.message)
    end
  end

  test "validates --widgets names, counts, duplicates, and sizes" do
    [
      ["", /widget/i],
      ["   ", /widget/i],
      ["Stock", /widget/i],
      ["my-widget", /widget/i],
      ["stock,", /widget/i],
      [",stock", /widget/i],
      ["stock,,orders", /widget/i],
      [":small", /widget/i],
      ["a" * 65, /widget/i],
      ["stock,stock", /once/i],
      [(1..81).map { |n| "w#{n}" }.join(","), /80 widgets/i],
      ["stock:", /Give stock a size/i],
      ["stock:   ", /Give stock a size/i],
      ["stock:huge", /No widget is "huge"/i],
      ["stock:small+", /No widget is ""/i],
      ["stock:+small", /No widget is ""/i],
      ["stock:small++medium", /No widget is ""/i],
      ["stock:small+small", /size once/i]
    ].each do |spec, pattern|
      error = assert_raises(Thor::Error, "expected --widgets #{spec.inspect} to fail") do
        run_generator ["Shop", "--screen", "catalog", "--widgets", spec]
      end
      assert_match pattern, error.message
    end
  end

  test "RubyScreens.swift ignores malformed, non-screen, or directory entries in app/screens" do
    write_dest("app/screens/orders_screen.rb", "class OrdersScreen < InstantRecord::Native::Screen; end\n")
    write_dest("app/screens/_screen.rb", "")
    write_dest("app/screens/bad-name_screen.rb", "")
    write_dest("app/screens/123_screen.rb", "")
    write_dest("app/screens/a__b_screen.rb", "")
    write_dest("app/screens/stock_widget_screen.rb", "")
    write_dest("app/screens/notes", "")
    FileUtils.mkdir_p(File.join(destination_root, "app/screens/nested_screen.rb"))

    run_generator %w[Shop --hybrid --screen catalog]

    assert_file "native/ios/Shop/Shop/RubyScreens.swift" do |content|
      assert_includes content, 'let rubyScreens: Set<String> = ["catalog", "orders"]'
    end

    FileUtils.rm_rf(File.join(destination_root, "app/screens"))
    write_dest("app/screens", "not a directory\n")
    run_generator %w[FileScreens --hybrid --screen catalog]
    assert_file "native/ios/FileScreens/FileScreens/RubyScreens.swift" do |content|
      assert_includes content, 'let rubyScreens: Set<String> = ["catalog"]'
    end
  end

  test "rejects --server with credentials, query, or fragment and strips trailing slashes in generated Swift" do
    [
      "https://user:secret@shop.example.com",
      "http://localhost:3000?",
      "http://localhost:3000#",
      "http://localhost:3000?a=1",
      "https://shop.example.com#section",
      "https://shop.example.com/api?x=1"
    ].each do |bad_server|
      error = assert_raises(Thor::Error, "expected #{bad_server.inspect} to fail") do
        run_generator ["Shop", "--screen", "catalog", "--server", bad_server]
      end
      assert_match(/server/i, error.message)
    end

    run_generator %w[Shop --screen catalog --server https://shop.example.com/]
    assert_file "native/ios/Shop/Shop/ShopApp.swift" do |content|
      assert_includes content, '///   -server https://shop.example.com'
      assert_includes content, 'let rawServer = defaults.string(forKey: "server") ?? "https://shop.example.com"'
      assert_includes content, "guard let server = ServerAddress.normalized(rawServer) else {"
      refute_includes content, "https://shop.example.com/"
    end

    run_generator %w[HybridShop --hybrid --server https://shop.example.com///]
    assert_file "native/ios/HybridShop/HybridShop/HybridShopApp.swift" do |content|
      assert_includes content, '///   -server https://shop.example.com'
      assert_includes content, 'let rawServer = defaults.string(forKey: "server") ?? "https://shop.example.com"'
      assert_includes content, "guard let address = ServerAddress.normalized(rawServer),"
      refute_includes content, "https://shop.example.com/"
    end
  end

  test "enforces ServerAddress.normalized parity for malformed and valid --server URLs" do
    PARITY_REJECTED_SERVERS.each do |bad_server|
      error = assert_raises(Thor::Error, "expected #{bad_server.inspect} to fail") do
        run_generator ["Shop", "--hybrid", "--server", bad_server]
      end
      assert_match(/server/i, error.message)
    end

    PARITY_ACCEPTED_SERVERS.each do |app_name, raw_server, expected_server|
      run_generator [app_name, "--hybrid", "--server", raw_server]
      assert_file "native/ios/#{app_name}/#{app_name}/#{app_name}App.swift" do |content|
        assert_includes content, "///   -server #{expected_server}"
        assert_includes content, %(let rawServer = defaults.string(forKey: "server") ?? "#{expected_server}")
      end
    end
  end

  test "enforces ServerAddress/Origin parity for accepted and rejected configured mount_path values" do
    PARITY_ACCEPTED_MOUNT_PATHS.each do |app_name, configured, expected|
      ir = Struct.new(:mount_path).new(configured)
      fake_app = Struct.new(:config).new(Struct.new(:instant_record).new(ir))
      with_rails_application(fake_app) do
        run_generator [app_name, "--hybrid", "--screen", "catalog"]
      end

      assert_file "native/ios/#{app_name}/#{app_name}/#{app_name}App.swift" do |content|
        assert_includes content, %(address + "#{expected}")
        assert_includes content, %(mount: "#{expected}")
      end
    end

    (PARITY_REJECTED_MOUNT_PATHS + ["\xFF".dup.force_encoding(Encoding::UTF_8), "/sync\xFF".dup.force_encoding(Encoding::UTF_8)]).each do |bad_mount|
      ir = Struct.new(:mount_path).new(bad_mount)
      fake_app = Struct.new(:config).new(Struct.new(:instant_record).new(ir))
      error = assert_raises(Thor::Error, "expected mount_path #{bad_mount.inspect} to fail") do
        with_rails_application(fake_app) do
          run_generator %w[MountParityShop --screen catalog]
        end
      end
      assert_match(/mount_path/i, error.message)
    end
  end

  test "normalizes and validates configured mount_path including on --force re-runs" do
    [
      ["", "/instant_record", "BlankMount"],
      ["   ", "/instant_record", "SpaceMount"],
      [false, "/instant_record", "FalseMount"],
      ["/custom_sync/", "/custom_sync", "TrailingSlashMount"],
      ["custom_sync", "/custom_sync", "NoLeadingSlashMount"]
    ].each do |configured, expected, app|
      ir = Struct.new(:mount_path).new(configured)
      fake_app = Struct.new(:config).new(Struct.new(:instant_record).new(ir))
      with_rails_application(fake_app) do
        run_generator [app, "--hybrid", "--screen", "catalog"]
      end

      assert_file "native/ios/#{app}/#{app}/#{app}App.swift" do |content|
        assert_includes content, %(address + "#{expected}")
        assert_includes content, %(mount: "#{expected}")
      end
    end

    write_dest("native/ios/Shop/Shop/ShopApp.swift", "// existing app\n")
    [
      "/",
      "///",
      "//sync",
      "/a//b",
      "/../admin",
      "/./sync",
      "/sync?a=1",
      "/sync#frag",
      '/bad"quote',
      '/bad\\(x)',
      "/bad\nline",
      "/bad space",
      "/bad\u00a0space",
      "/bad\x00null",
      "/bad\x7fdel"
    ].each do |bad_mount|
      ir = Struct.new(:mount_path).new(bad_mount)
      fake_app = Struct.new(:config).new(Struct.new(:instant_record).new(ir))
      error = assert_raises(Thor::Error, "expected mount_path #{bad_mount.inspect} to fail") do
        with_rails_application(fake_app) do
          run_generator %w[Shop --screen catalog --force]
        end
      end
      assert_match(/mount_path/i, error.message)
    end
    assert_no_file "native/ios/Shop/Shop/Info.plist"
  end

  test "loading ios_generator.rb under ruby -w emits no duplicated-range regex warnings and mount_path rejects whitespace, control chars, and unsafe punctuation" do
    lib_dir = File.expand_path("../lib", __dir__)
    args = [RbConfig.ruby, "-w"]
    args << "-rbundler/setup" if defined?(Bundler)
    args.push("-I#{lib_dir}", "-e", 'require "generators/instant_record/ios/ios_generator"')

    _stdout, stderr, status = Open3.capture3(*args)
    assert status.success?, "expected ios_generator.rb to load cleanly under ruby -w, stderr:\n#{stderr}"
    generator_warnings = stderr.lines.select { |line| line.include?("generators/instant_record/ios/") }
    assert_empty generator_warnings, "expected no warnings from generators/instant_record/ios/ under ruby -w, got:\n#{generator_warnings.join}"

    [
      "/bad space",
      "/bad\ttab",
      "/bad\rcr",
      "/bad\nlf",
      "/bad\vvt",
      "/bad\fff",
      "/bad\u00a0nbsp",
      "/bad\x00null",
      "/bad\x01soh",
      "/bad\x1fus",
      "/bad\x7fdel",
      '/bad"quote',
      '/bad\\slash',
      "/bad?query",
      "/bad#frag"
    ].each do |bad_mount|
      ir = Struct.new(:mount_path).new(bad_mount)
      fake_app = Struct.new(:config).new(Struct.new(:instant_record).new(ir))
      error = assert_raises(Thor::Error, "expected mount_path #{bad_mount.inspect} to fail") do
        with_rails_application(fake_app) do
          run_generator %w[Shop --screen catalog]
        end
      end
      assert_match(/mount_path/i, error.message)
    end
  end

  test "generated App and HybridApp delegate server validation to ServerAddress.normalized and match InstantRecordNative at runtime" do
    run_generator %w[CompiledShop --screen catalog]
    run_generator %w[StandaloneShop --screen catalog --standalone]
    run_generator %w[HybridOnlyShop --hybrid]
    run_generator %w[HybridShop --hybrid --screen catalog]

    compiled_path = File.join(destination_root, "native/ios/CompiledShop/CompiledShop/CompiledShopApp.swift")
    standalone_path = File.join(destination_root, "native/ios/StandaloneShop/StandaloneShop/StandaloneShopApp.swift")
    hybrid_only_path = File.join(destination_root, "native/ios/HybridOnlyShop/HybridOnlyShop/HybridOnlyShopApp.swift")
    hybrid_path = File.join(destination_root, "native/ios/HybridShop/HybridShop/HybridShopApp.swift")

    compiled_swift = File.read(compiled_path)
    standalone_swift = File.read(standalone_path)
    hybrid_only_swift = File.read(hybrid_only_path)
    hybrid_swift = File.read(hybrid_path)

    [compiled_swift, standalone_swift, hybrid_only_swift, hybrid_swift].each do |swift|
      assert_includes swift, 'let rawServer = defaults.string(forKey: "server") ?? "http://localhost:3000"'
      assert_includes swift, "ServerAddress.normalized(rawServer)"
      assert_includes swift, 'fatalError("Not a server\'s address: \\(rawServer)")'
      refute_includes swift, "normalizedServer"
      refute_includes swift, "validatedServer"
      refute_includes swift, "isValidServerHost"
    end

    [compiled_swift, standalone_swift].each do |swift|
      assert_includes swift, "guard let server = ServerAddress.normalized(rawServer) else {"
    end

    [hybrid_only_swift, hybrid_swift].each do |swift|
      assert_includes swift, "guard let address = ServerAddress.normalized(rawServer),"
      assert_includes swift, "let server = URL(string: address, encodingInvalidCharacters: false) else {"
    end

    swiftc = system("command -v swiftc >/dev/null 2>&1")
    if swiftc
      [compiled_path, standalone_path, hybrid_only_path, hybrid_path].each do |path|
        out, status = Open3.capture2e("swiftc", "-parse", path)
        assert status.success?, "swiftc -parse failed for #{path}:\n#{out}"
      end
    end

    if RUBY_PLATFORM.include?("darwin") && swiftc && system("command -v swift >/dev/null 2>&1")
      native = built_instant_record_native
      accepted_swift = PARITY_ACCEPTED_SERVERS.map do |_name, raw, expected|
        "(#{swift_string_literal(raw)}, #{swift_string_literal(expected)})"
      end.join(",\n        ")
      rejected_swift = (PARITY_REJECTED_SERVERS + [
        "file://host",
        "ftp://example.com",
        "javascript://alert(1)",
        "http://:3000",
        "http:///",
        "   ",
        "https://app.test?a=1",
        "https://app.test?",
        "https://app.test#top",
        "https://app.test#",
        "https://app.test/has space",
        "https://app.test/a[1]",
        "https://app.test\\evil.test",
        "https://app.test:bad"
      ]).uniq.map { |s| swift_string_literal(s) }.join(",\n        ")

      accepted_mounts_swift = PARITY_ACCEPTED_MOUNT_PATHS.map do |_name, _raw, expected|
        swift_string_literal(expected)
      end.uniq.join(",\n        ")
      rejected_mounts_swift = PARITY_REJECTED_MOUNT_PATHS.map do |raw|
        candidate = raw.start_with?("/") ? raw : "/#{raw}"
        swift_string_literal(candidate)
      end.uniq.join(",\n        ")

      Dir.mktmpdir("ios-generator-swift-probe") do |dir|
        dir = Pathname(dir)
        main_swift = dir.join("main.swift")
        main_swift.write(<<~SWIFT)
          import Foundation
          import InstantRecordNative

          func checkCompiled(_ raw: String) -> String? {
              guard let server = ServerAddress.normalized(raw) else { return nil }
              return server + "/instant_record"
          }

          func checkHybrid(_ raw: String) -> String? {
              guard let address = ServerAddress.normalized(raw),
                    let server = URL(string: address, encodingInvalidCharacters: false) else {
                  return nil
              }
              _ = server
              return address + "/instant_record"
          }

          func checkMountEndpoint(_ mount: String, base: String = "http://localhost:3000") -> Bool {
              let endpoint = base + mount
              guard let normalized = ServerAddress.normalized(endpoint),
                    normalized == endpoint,
                    URL(string: endpoint, encodingInvalidCharacters: false) != nil else {
                  return false
              }
              return true
          }

          let accepted: [(String, String)] = [
              #{accepted_swift}
          ]
          for (raw, expected) in accepted {
              assert(ServerAddress.normalized(raw) == expected, "expected \\(expected) for \\(raw), got \\(String(describing: ServerAddress.normalized(raw)))")
              assert(checkCompiled(raw) == expected + "/instant_record", "compiled check failed for \\(raw)")
              assert(checkHybrid(raw) == expected + "/instant_record", "hybrid check failed for \\(raw)")
          }

          assert(checkCompiled("  https://shop.example.com/// \\n") == "https://shop.example.com/instant_record")
          assert(checkHybrid("  HTTPS://Shop.Example.com///  ") == "https://shop.example.com/instant_record")
          assert(checkHybrid("https://shop.example.com:8443/app/") == "https://shop.example.com:8443/app/instant_record")

          for rejected in [
              #{rejected_swift}
          ] {
              assert(checkCompiled(rejected) == nil, "expected compiled rejection for \\(rejected)")
              assert(checkHybrid(rejected) == nil, "expected hybrid rejection for \\(rejected)")
          }

          for acceptedMount in [
              #{accepted_mounts_swift}
          ] {
              assert(checkMountEndpoint(acceptedMount), "expected mount_path acceptance for \\(acceptedMount)")
              assert(checkMountEndpoint(acceptedMount, base: "https://shop.example.com/app"), "expected subpath mount_path acceptance for \\(acceptedMount)")
          }

          for rejectedMount in [
              #{rejected_mounts_swift}
          ] {
              assert(!checkMountEndpoint(rejectedMount), "expected mount_path rejection for \\(rejectedMount)")
          }
          print("OK")
        SWIFT

        bin = dir.join("server_address_parity_probe")
        out, status = Open3.capture2e(
          "swiftc", "-strict-concurrency=complete",
          "-I", native[:modules_dir].to_s,
          "-I", native[:bin_path].to_s,
          main_swift.to_s,
          *native[:link_args],
          "-o", bin.to_s
        )
        assert status.success?, "Swift runtime probe compile failed:\n#{out}"

        out, status = Open3.capture2e(bin.to_s)
        assert status.success?, "Swift runtime probe failed:\n#{out}"
        assert_equal "OK", out.strip
      end
    end
  end

  private

  ROOT = Pathname(__dir__).join("..")

  PARITY_REJECTED_SERVERS = [
    "https://@app.test",
    "https://:@app.test",
    "https://user@app.test",
    "https://:pass@app.test",
    "https://app.test:",
    "https://app.test:/path",
    "https://app.test:0",
    "https://app.test:00",
    "https://app.test:65536",
    "https://app.test:9223372036854775808",
    "http://[::1]:",
    "http://[::1]:/path",
    "http://[::1]:0",
    "http://[::1]:65536",
    "http://[bad]",
    "http://[127.0.0.1]",
    "https://app.test%2F",
    "https://app.test%3A8080",
    "https://%61pp.test",
    "https://xn--caf-dma.test%2F",
    "https://caf%C3%A9.test",
    "https://caf\u00e9.example.com",
    "https://app.test\u00a0",
    "https://app.test\u0080",
    "https://shop.example.com/.",
    "https://shop.example.com/./",
    "https://shop.example.com/..",
    "https://shop.example.com/../",
    "https://shop.example.com/a/./b",
    "https://shop.example.com/a/../b",
    "https://shop.example.com/a/..///",
    "https://shop.example.com//a",
    "https://shop.example.com/a//b",
    "https://shop.example.com/%2e",
    "https://shop.example.com/%2E/",
    "https://shop.example.com/%2e%2e",
    "https://shop.example.com/a/.%2e/b",
    "https://shop.example.com/a/%2e./b",
    "https://shop.example.com/a%2Fb",
    "https://shop.example.com/%2F",
    "https://shop.example.com/a%5Cb",
    "https://shop.example.com/a%3Fb",
    "https://shop.example.com/a%23b",
    "https://shop.example.com/a%",
    "https://shop.example.com/a%2",
    "https://shop.example.com/a%ZZ",
    "https://shop.example.com/a%2G",
    "https://shop.example.com/a%00b",
    "https://shop.example.com/a%09b",
    "https://shop.example.com/a%1Fb",
    "https://shop.example.com/a%7Fb",
    "https://shop.example.com/a%C2%80b",
    "https://shop.example.com/a%C2%85b",
    "https://shop.example.com/a%C2%9Fb",
    "https://shop.example.com/a%FFb",
    "https://shop.example.com/%80",
    "https://shop.example.com/%C0%AF",
    "https://shop.example.com/a\\b"
  ].freeze

  PARITY_ACCEPTED_SERVERS = [
    ["Ipv4Shop", "http://127.0.0.1:3000", "http://127.0.0.1:3000"],
    ["PortMinShop", "https://app.test:1", "https://app.test:1"],
    ["PortMaxShop", "https://app.test:65535", "https://app.test:65535"],
    ["PunycodeShop", "https://xn--caf-dma.test", "https://xn--caf-dma.test"],
    ["Ipv6PortShop", "http://[::1]:3000", "http://[::1]:3000"],
    ["Ipv6BareShop", "https://[2001:db8::1]", "https://[2001:db8::1]"],
    ["SubpathShop", "https://shop.example.com/app", "https://shop.example.com/app"],
    ["SubpathTrailingShop", "https://shop.example.com/app///", "https://shop.example.com/app"],
    ["EncodedPathShop", "https://shop.example.com/a%20b/caf%C3%A9", "https://shop.example.com/a%20b/caf%C3%A9"],
    ["AtPathShop", "https://shop.example.com/@team/inbox", "https://shop.example.com/@team/inbox"],
    ["CaseCanonicalShop", "HTTPS://Shop.Example.COM:8443/App/", "https://shop.example.com:8443/App"],
    ["Ipv6CaseShop", "HTTPS://[2001:DB8::1]:8443/App/", "https://[2001:db8::1]:8443/App"]
  ].freeze

  PARITY_ACCEPTED_MOUNT_PATHS = [
    ["DefaultMount", "/instant_record", "/instant_record"],
    ["RelativeMount", "sync", "/sync"],
    ["RelativeTrailingMount", "sync///", "/sync"],
    ["NestedMount", "/api/v1/sync", "/api/v1/sync"],
    ["RelativeNestedMount", "api/v1/sync/", "/api/v1/sync"],
    ["EncodedMount", "/a%20b/caf%C3%A9", "/a%20b/caf%C3%A9"],
    ["AtMount", "/@team/sync", "/@team/sync"],
    ["SubdelimMount", "/sync-v1_0.a~b:1;x=2", "/sync-v1_0.a~b:1;x=2"],
    ["DoubleEncodedDotMount", "/%252e", "/%252e"]
  ].freeze

  PARITY_REJECTED_MOUNT_PATHS = [
    "/",
    "///",
    "//sync",
    "/a//b",
    "a//b",
    ".",
    "..",
    "/.",
    "/./",
    "/..",
    "/../",
    "/../admin",
    "../admin",
    "/./sync",
    "./sync",
    "/a/./b",
    "/a/../b",
    "/a/..///",
    "/%2e",
    "%2e",
    "/%2E/",
    "/%2e%2e",
    "%2e%2e",
    "/a/.%2e/b",
    "/a/%2e./b",
    "/a%2Fb",
    "/%2F",
    "/a%5Cb",
    "/a%3Fb",
    "/a%23b",
    "/a%",
    "/a%2",
    "/a%ZZ",
    "/a%2G",
    "/a%00b",
    "/a%09b",
    "/a%1Fb",
    "/a%7Fb",
    "/a%C2%80b",
    "/a%C2%85b",
    "/a%C2%9Fb",
    "/a%FFb",
    "/%80",
    "/%C0%AF",
    "/sync/caf\u00e9",
    "sync/caf\u00e9",
    "/sync\u0080",
    "/sync\u0085",
    "/sync\u009f",
    "/bad\u00a0space",
    "/bad space",
    "/sync ",
    " /sync",
    "/bad\ttab",
    "/bad\rcr",
    "/bad\nlf",
    "/bad\vvt",
    "/bad\fff",
    "\x00",
    "/bad\x00null",
    "/bad\x01soh",
    "/bad\x1fus",
    "/bad\x7fdel",
    '/bad"quote',
    '/bad\\(x)',
    "/a\\b",
    "/sync?a=1",
    "/sync?",
    "/sync#frag",
    "/sync#",
    "/a[1]",
    "/a]b",
    "/a<b>c",
    "/a{b}",
    "/a|b",
    "/a^b",
    "/a`b"
  ].freeze

  def swift_string_literal(value)
    escaped = value.each_codepoint.map do |cp|
      case cp
      when 0x5C then "\\\\"
      when 0x22 then '\\"'
      when 0x0A then "\\n"
      when 0x0D then "\\r"
      when 0x09 then "\\t"
      when 0x20..0x7E then cp.chr(Encoding::UTF_8)
      else format("\\u{%04X}", cp)
      end
    end.join
    %("#{escaped}")
  end

  def built_instant_record_native
    package_dir = ROOT.join("native/ios/InstantRecordNative")
    build_log, status = Open3.capture2e("swift", "build", "--package-path", package_dir.to_s)
    assert status.success?, "swift build InstantRecordNative failed:\n#{build_log}"

    bin_path_out, err, status = Open3.capture3("swift", "build", "--package-path", package_dir.to_s, "--show-bin-path")
    assert status.success?, "swift build --show-bin-path failed: #{err}"

    bin_path = Pathname(bin_path_out.strip)
    modules_dir = bin_path.join("Modules")
    modules_dir = bin_path unless modules_dir.directory?

    link_args =
      if bin_path.join("libInstantRecordNative.a").file?
        [bin_path.join("libInstantRecordNative.a").to_s]
      elsif bin_path.join("InstantRecordNative.o").file?
        [bin_path.join("InstantRecordNative.o").to_s]
      else
        objects = Dir[bin_path.join("InstantRecordNative.build/*.o").to_s].sort
        refute_empty objects, "No compiled InstantRecordNative library or object files found in #{bin_path}"
        objects
      end

    { bin_path: bin_path, modules_dir: modules_dir, link_args: link_args }
  end

  def run_generator(args = default_arguments, config = {})
    super(args, config.reverse_merge(debug: true))
  end

  def write_dest(relative_path, content)
    full = File.join(destination_root, relative_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end

  def with_rails_root(root)
    had_root = Rails.singleton_class.method_defined?(:root, false)
    Rails.singleton_class.alias_method(:_original_ios_generator_test_root, :root) if had_root
    Rails.define_singleton_method(:root) { root }
    yield
  ensure
    Rails.singleton_class.remove_method(:root) if Rails.singleton_class.method_defined?(:root, false)
    if had_root
      Rails.singleton_class.alias_method(:root, :_original_ios_generator_test_root)
      Rails.singleton_class.remove_method(:_original_ios_generator_test_root)
    end
  end
end
