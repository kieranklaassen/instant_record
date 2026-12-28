require "test_helper"
require "digest"
require "open3"
require "nokogiri"
require "tmpdir"
require "instant_record/native/xcode_project"

class NativeXcodeProjectTest < ActiveSupport::TestCase
  INBOX = File.expand_path("../native/ios/Inbox", __dir__)

  test "the Inbox's project is what the generator writes for the files in its folder" do
    project = InstantRecord::Native::XcodeProject.new(folder: INBOX, name: "Inbox", bundle_id: "dev.instantrecord.Inbox",
      package: "../InstantRecordNative", headers: "../../../compiled/pipeline/native", libraries: "../../../compiled/.build-native")

    expected_pbxproj = File.read(File.join(INBOX, "Inbox.xcodeproj/project.pbxproj"))
    expected_scheme = File.read(File.join(INBOX, "Inbox.xcodeproj/xcshareddata/xcschemes/Inbox.xcscheme"))
    actual_pbxproj = project.pbxproj
    actual_scheme = project.scheme

    assert_equal expected_pbxproj, actual_pbxproj, "run ruby native/ios/Inbox/project.rb"
    assert_equal Digest::SHA256.hexdigest(expected_pbxproj), Digest::SHA256.hexdigest(actual_pbxproj)
    assert_equal expected_scheme, actual_scheme
    assert_equal Digest::SHA256.hexdigest(expected_scheme), Digest::SHA256.hexdigest(actual_scheme)
    assert_equal %w[ConversationView.swift DemoSession.swift InboxApp.swift InboxLaunchConfiguration.swift InboxStoreFilename.swift InboxSummary.swift InstantRecordContracts.swift LibraryEngine.swift], project.sources
  end

  test "the Inbox's engine wrapper is the one the generator gives a new app" do
    assert_equal File.read(File.expand_path("../lib/generators/instant_record/ios/templates/LibraryEngine.swift", __dir__)),
      File.read(File.join(INBOX, "Inbox/LibraryEngine.swift"))
  end

  test "a Swift file added to the app's folder is in the project the next time it is written" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg", headers: "../h", libraries: "../lib")
      before = project.pbxproj

      File.write(File.join(folder, "Shop/CartView.swift"), "")
      File.write(File.join(folder, "Shop/notes.txt"), "")

      assert_not_includes before, "CartView.swift"
      assert_includes project.pbxproj, "path = CartView.swift;"
      assert_includes project.pbxproj, "/* CartView.swift in Sources */,"
      assert_not_includes project.pbxproj, "notes.txt"
      assert_empty project.ui_tests
    end
  end

  test "a font file in the app's folder is carried as a resource, beside the pages" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg")
      assert_not_includes project.pbxproj, "PBXResourcesBuildPhase section"

      File.write(File.join(folder, "Shop/Body-Regular.otf"), "not a real font")
      File.write(File.join(folder, "Shop/Display.ttf"), "not a real font")
      assert_equal %w[Body-Regular.otf Display.ttf], project.fonts
      pbxproj = project.pbxproj
      assert_includes pbxproj, %(path = "Body-Regular.otf";)
      assert_includes pbxproj, "/* Display.ttf in Resources */,"
      assert_match(/isa = PBXResourcesBuildPhase;.*Body-Regular.otf in Resources.*Display.ttf in Resources/m, pbxproj)
      assert_no_match(/\.(ttf|otf) in Sources/, pbxproj)
      assert_unique_object_ids(pbxproj)

      with_pages = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg", pages: "../Pages").pbxproj
      assert_match(/isa = PBXResourcesBuildPhase;.*Pages in Resources.*Body-Regular.otf in Resources/m, with_pages)
      assert_unique_object_ids(with_pages)
    end
  end

  test "a folder of one language in the app's folder is carried whole, beside the fonts" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop/nl.lproj"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      File.write(File.join(folder, "Shop/nl.lproj/Localizable.strings"), %("Review" = "Bekijken";))
      File.write(File.join(folder, "Shop/Display.ttf"), "not a real font")
      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg")

      assert_equal %w[nl.lproj], project.languages
      assert_includes project.pbxproj, "lastKnownFileType = folder; path = nl.lproj;"
      assert_match(/isa = PBXResourcesBuildPhase;.*Display.ttf in Resources.*nl.lproj in Resources/m, project.pbxproj)
      assert_unique_object_ids(project.pbxproj)
    end
  end

  test "the language an app falls back on is its Info.plist's" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop/nl.lproj"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg")
      assert_match(/developmentRegion = en;.*knownRegions = \(\s*en,\s*Base,\s*nl,\s*\);/m, project.pbxproj)

      info = File.join(folder, "Shop/Info.plist")
      File.write(info, "<dict>\n\t<key>CFBundleDevelopmentRegion</key>\n\t<string>$(DEVELOPMENT_LANGUAGE)</string>\n</dict>")
      assert_includes project.pbxproj, "developmentRegion = en;"
      File.write(info, "<dict>\n\t<key>CFBundleDevelopmentRegion</key>\n\t<string>nl</string>\n</dict>")
      assert_match(/developmentRegion = nl;.*knownRegions = \(\s*en,\s*Base,\s*nl,\s*\);/m, project.pbxproj)
    end
  end

  test "development_region falls back to en on binary plists, invalid UTF-8, and unreadable Info.plist" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg")
      info = File.join(folder, "Shop/Info.plist")

      File.binwrite(info, "bplist00\xD1\x01\x02\xFF\xFE\x00".b)
      assert_equal "en", project.development_region

      File.binwrite(info, "\xFF\xFE\x80\x81".b)
      assert_equal "en", project.development_region

      File.binwrite(info, "<dict><!-- \xFF\xFE --><key>CFBundleDevelopmentRegion</key><string>fr</string></dict>".b)
      assert_equal "fr", project.development_region

      if Process.euid != 0
        File.chmod(0o000, info)
        begin
          assert_equal "en", project.development_region
        ensure
          File.chmod(0o644, info)
        end
      end

      File.delete(info)
      FileUtils.mkdir_p(info)
      assert_equal "en", project.development_region
    end
  end

  test "files and folders skip entries that vanish mid-scan and propagate unreadable directory errors" do
    Dir.mktmpdir do |folder|
      app_dir = File.join(folder, "Shop")
      FileUtils.mkdir_p(File.join(app_dir, "nl.lproj"))
      File.write(File.join(app_dir, "App.swift"), "")
      File.write(File.join(app_dir, "Display.ttf"), "")
      File.symlink(File.join(app_dir, "missing.swift"), File.join(app_dir, "Broken.swift"))
      File.symlink(File.join(app_dir, "missing.lproj"), File.join(app_dir, "broken.lproj"))
      File.symlink(File.join(app_dir, "LoopB.swift"), File.join(app_dir, "LoopA.swift"))
      File.symlink(File.join(app_dir, "LoopA.swift"), File.join(app_dir, "LoopB.swift"))

      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg")

      assert_equal ["App.swift"], project.sources
      assert_equal ["Display.ttf"], project.fonts
      assert_equal ["nl.lproj"], project.languages

      with_dir_children(->(path, original) {
        list = original.call(path)
        File.realpath(path.to_s) == File.realpath(app_dir) ? list + ["Vanished.swift", "vanished.lproj"] : list
      }) do
        assert_equal ["App.swift"], project.sources
        assert_equal ["nl.lproj"], project.languages
      end

      if Process.euid != 0
        [0o000, 0o444].each do |mode|
          File.chmod(mode, app_dir)
          begin
            assert_raises(Errno::EACCES) { project.sources }
            assert_raises(Errno::EACCES) { project.fonts }
            assert_raises(Errno::EACCES) { project.languages }
            assert_raises(Errno::EACCES) { project.write }
          ensure
            File.chmod(0o755, app_dir)
          end
        end
      end

      with_dir_children(->(_path, _original) { raise Errno::EACCES, "denied" }) do
        assert_raises(Errno::EACCES) { project.sources }
        assert_raises(Errno::EACCES) { project.fonts }
        assert_raises(Errno::EACCES) { project.languages }
      end
    end
  end

  test "an app with no libraries links none, and headers and libraries come together" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      given = { folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg" }
      pbxproj = InstantRecord::Native::XcodeProject.new(**given).pbxproj

      assert_no_match(/Bridging|HEADER_SEARCH|LIBRARY_SEARCH|OTHER_LDFLAGS/, pbxproj)
      assert_unique_object_ids(pbxproj)
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**given, headers: "../h") }
    end
  end

  test "another package the app links is referenced by its path and linked by its product" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      pbxproj = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg", headers: "../h", libraries: "../lib",
        packages: { "Maps" => "../../maps" }).pbxproj

      assert_includes pbxproj, "relativePath = ../pkg;"
      assert_includes pbxproj, "relativePath = ../../maps;"
      assert_includes pbxproj, "productName = Maps;"
      assert_includes pbxproj, "/* Maps in Frameworks */,"
      assert_equal pbxproj.scan(/^\t\t(1D\h{22}) /).flatten.size, pbxproj.scan(/^\t\t(1D\h{22}) /).flatten.uniq.size, "two objects share an id"
    end
  end

  test "it writes a project and a shared scheme that name the app, its bundle and where its parts are" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")

      written = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg", headers: "../h", libraries: "../lib").write
      pbxproj = written.join("project.pbxproj").read

      assert_includes pbxproj, %(PRODUCT_BUNDLE_IDENTIFIER = "com.example.Shop";)
      assert_includes pbxproj, %(HEADER_SEARCH_PATHS = "$(SRCROOT)/../h";)
      assert_includes pbxproj, %(LIBRARY_SEARCH_PATHS = "$(SRCROOT)/../lib/$(PLATFORM_NAME)";)
      assert_includes pbxproj, "relativePath = ../pkg;"
      assert_includes written.join("xcshareddata/xcschemes/Shop.xcscheme").read, %(BuildableName = "Shop.app")
      assert_equal pbxproj.scan(/^\t\t(1D\h{22}) /).flatten.size, pbxproj.scan(/^\t\t(1D\h{22}) /).flatten.uniq.size, "two objects share an id"
    end
  end

  test "UI test files are rendered into build files, file references, groups, and sources build phase with unique IDs" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      FileUtils.mkdir_p(File.join(folder, "ShopUITests"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      File.write(File.join(folder, "ShopUITests/LaunchUITests.swift"), "")
      File.write(File.join(folder, "ShopUITests/CheckoutUITests.swift"), "")
      File.write(File.join(folder, "ShopUITests/README.md"), "")

      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg", headers: "../h", libraries: "../lib")
      pbxproj = project.pbxproj

      assert_equal %w[CheckoutUITests.swift LaunchUITests.swift], project.ui_tests

      build_files = section(pbxproj, "PBXBuildFile")
      file_refs = section(pbxproj, "PBXFileReference")
      groups = section(pbxproj, "PBXGroup")
      sources_phases = section(pbxproj, "PBXSourcesBuildPhase")

      %w[CheckoutUITests.swift LaunchUITests.swift].each do |file|
        assert_includes build_files, "/* #{file} in Sources */ = {isa = PBXBuildFile;"
        assert_includes file_refs, "/* #{file} */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = #{file};"
        assert_includes groups, "/* #{file} */,"
        assert_includes sources_phases, "/* #{file} in Sources */,"
      end
      assert_not_includes pbxproj, "README.md"
      assert_unique_object_ids(pbxproj)
    end
  end

  test "file references quote filenames with special characters and leave simple filenames unquoted" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "My-App"))
      File.write(File.join(folder, "My-App/PlainView.swift"), "")
      File.write(File.join(folder, "My-App/Detail-View.swift"), "")
      File.write(File.join(folder, "My-App/Cart View.swift"), "")

      pbxproj = InstantRecord::Native::XcodeProject.new(folder: folder, name: "My-App", bundle_id: "com.example.MyApp", package: "../pkg", headers: "../h", libraries: "../lib").pbxproj
      file_refs = section(pbxproj, "PBXFileReference")

      assert_includes file_refs, "path = PlainView.swift;"
      assert_includes file_refs, "path = Info.plist;"
      assert_includes file_refs, %(path = "My-App-Bridging-Header.h";)
      assert_includes file_refs, %(path = "Detail-View.swift";)
      assert_includes file_refs, %(path = "Cart View.swift";)
    end
  end

  test "widgets are a target of their own that the app carries, and without them the project is as it was" do
    Dir.mktmpdir do |folder|
      %w[Shop ShopWidgets].each { |name| FileUtils.mkdir_p(File.join(folder, name)) }
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")
      File.write(File.join(folder, "ShopWidgets/ShopWidgets.swift"), "")
      given = { folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg" }
      without = InstantRecord::Native::XcodeProject.new(**given).pbxproj
      project = InstantRecord::Native::XcodeProject.new(**given, widgets: "ShopWidgets")
      pbxproj = project.pbxproj

      assert_no_match(/Widgets|entitlements/, without)
      assert_empty without.lines - pbxproj.lines, "a line of the app's own was changed"
      assert_equal ["ShopWidgets.swift"], project.widget_sources
      assert_unique_object_ids(pbxproj)
      referenced = pbxproj.scan(/\b1D\h{22}\b/).uniq
      defined = pbxproj.scan(/^\t\t(1D\h{22}) /).flatten
      assert_empty referenced - defined, "an object that is not there is named"
      assert_includes section(pbxproj, "PBXNativeTarget"), "com.apple.product-type.app-extension"
      assert_includes section(pbxproj, "PBXCopyFilesBuildPhase"), "dstSubfolderSpec = 13;"
      assert_includes pbxproj, %(PRODUCT_BUNDLE_IDENTIFIER = "com.example.Shop.widgets";)
      assert_includes pbxproj, %("CODE_SIGN_ENTITLEMENTS[sdk=iphone*]" = "Shop/Shop.entitlements";)
      assert_includes pbxproj, %(CODE_SIGN_ENTITLEMENTS = "ShopWidgets/ShopWidgets.entitlements";)
    end
  end

  test "unknown object kind in id raises KeyError rather than TypeError" do
    project = InstantRecord::Native::XcodeProject.new(folder: INBOX, name: "Inbox", bundle_id: "dev.instantrecord.Inbox", package: "../pkg", headers: "../h", libraries: "../lib")

    error = assert_raises(KeyError) { project.send(:id, :nonexistent_kind) }
    assert_includes error.message, ":nonexistent_kind"
  end

  test "non-file .swift directories and non-directory subfolders are ignored" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop/Generated.swift"))
      File.write(File.join(folder, "Shop/App.swift"), "")
      File.write(File.join(folder, "ShopUITests"), "not a directory")

      project = InstantRecord::Native::XcodeProject.new(folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg", headers: "../h", libraries: "../lib")

      assert_equal ["App.swift"], project.sources
      assert_empty project.ui_tests
      assert_not_includes project.pbxproj, "Generated.swift"
    end
  end

  test "multiple extra Swift packages retain deterministic ordering and unique IDs" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")

      pbxproj = InstantRecord::Native::XcodeProject.new(
        folder: folder, name: "Shop", bundle_id: "com.example.Shop",
        package: "../pkg", headers: "../h", libraries: "../lib",
        packages: { "Maps" => "../../maps", "Analytics" => "../../analytics", "Logging" => "../logging" }
      ).pbxproj

      expected_products = %w[InstantRecordNative Maps Analytics Logging]
      expected_paths = %w[../pkg ../../maps ../../analytics ../logging]

      assert_equal expected_products, section(pbxproj, "PBXFrameworksBuildPhase").scan(%r{/\* (\S+) in Frameworks \*/}).flatten
      assert_equal expected_products, section(pbxproj, "XCSwiftPackageProductDependency").scan(/productName = (\S+);/).flatten
      assert_equal expected_paths, section(pbxproj, "XCLocalSwiftPackageReference").scan(/relativePath = (\S+);/).flatten
      assert_equal expected_paths, section(pbxproj, "PBXProject").scan(/XCLocalSwiftPackageReference "([^"]+)"/).flatten
      assert_unique_object_ids(pbxproj)
    end
  end

  test "pbxproj and scheme escape special characters in names, files, paths, and comments" do
    Dir.mktmpdir do |folder|
      app_name = 'My & <App> "1"'
      widget_name = 'My-"Widgets"'
      FileUtils.mkdir_p(File.join(folder, app_name))
      FileUtils.mkdir_p(File.join(folder, widget_name))
      File.write(File.join(folder, app_name, "PlainView.swift"), "")
      File.write(File.join(folder, app_name, 'Quote"View.swift'), "")
      File.write(File.join(folder, app_name, 'Back\\Slash.swift'), "")
      File.write(File.join(folder, app_name, "Tab\tView.swift"), "")
      File.write(File.join(folder, widget_name, "Widget.swift"), "")

      project = InstantRecord::Native::XcodeProject.new(
        folder: folder,
        name: app_name,
        bundle_id: 'com.example."My\\App"',
        package: "../mypkg//sub",
        headers: '../h "quoted" */ dir',
        libraries: "../lib\\path",
        pages: '../Pages "1"',
        widgets: widget_name,
        packages: { 'Kit*/"1"' => "../kit*/pkg" }
      )
      written = project.write
      pbxproj = written.join("project.pbxproj").read
      scheme = written.join("xcshareddata/xcschemes/#{app_name}.xcscheme").read

      assert_unique_object_ids(pbxproj)
      assert_includes pbxproj, 'path = "Quote\\"View.swift";'
      assert_includes pbxproj, 'path = "Back\\\\Slash.swift";'
      assert_includes pbxproj, 'path = "Tab\\tView.swift";'
      assert_includes pbxproj, 'relativePath = "../mypkg//sub";'
      assert_includes pbxproj, 'relativePath = "../kit*/pkg";'
      assert_includes pbxproj, '/* XCLocalSwiftPackageReference "../kit* /pkg" */'
      assert_includes pbxproj, '/* Kit* /"1" in Frameworks */'
      assert_includes pbxproj, "HEADER_SEARCH_PATHS = (\n\t\t\t\t\t\"\\\"$(SRCROOT)/../h \\\\\\\"quoted\\\\\\\" */ dir\\\"\",\n\t\t\t\t);"
      assert_includes pbxproj, "LIBRARY_SEARCH_PATHS = (\n\t\t\t\t\t\"\\\"$(SRCROOT)/../lib\\\\\\\\path/$(PLATFORM_NAME)\\\"\",\n\t\t\t\t);"
      assert_includes pbxproj, 'path = "../Pages \\"1\\"";'
      assert_includes pbxproj, 'PRODUCT_BUNDLE_IDENTIFIER = "com.example.\\"My\\\\App\\"";'
      assert_includes pbxproj, 'CODE_SIGN_ENTITLEMENTS = "My-\\"Widgets\\"/My-\\"Widgets\\".entitlements";'
      assert_includes pbxproj, 'name = "My & <App> \\"1\\"";'
      assert_includes pbxproj, 'INFOPLIST_FILE = "My & <App> \\"1\\"/Info.plist";'
      assert_includes pbxproj, 'TEST_TARGET_NAME = "My & <App> \\"1\\"";'

      begin
        out, status = Open3.capture2e("plutil", "-lint", written.join("project.pbxproj").to_s)
        assert status.success?, "plutil -lint failed:\n#{out}\n\n#{pbxproj}"
      rescue Errno::ENOENT
        # plutil is macOS-only
      end

      doc = Nokogiri::XML(scheme) { |config| config.strict }
      buildable = doc.at_xpath("//BuildActionEntry/BuildableReference")
      assert_equal "#{app_name}.app", buildable["BuildableName"]
      assert_equal app_name, buildable["BlueprintName"]
      assert_equal "container:#{app_name}.xcodeproj", buildable["ReferencedContainer"]
    end
  end

  test "initialize validates names, widgets, bundle_id, packages, and optional paths" do
    Dir.mktmpdir do |folder|
      base = { folder: folder, name: "Shop", bundle_id: "com.example.Shop", package: "../pkg" }

      [nil, "", "   ", ".", "..", "../evil", "a/b", 'a\\b', "Shop\nEvil", "Shop\0"].each do |bad_name|
        assert_raises(ArgumentError, "expected name #{bad_name.inspect} to fail") do
          InstantRecord::Native::XcodeProject.new(**base, name: bad_name)
        end
      end

      ["", "   ", ".", "..", "../evil", "a/b", 'a\\b', "Shop", "shop", "ShopUITests", "shopuitests", "W\n1"].each do |bad_widgets|
        assert_raises(ArgumentError, "expected widgets #{bad_widgets.inspect} to fail") do
          InstantRecord::Native::XcodeProject.new(**base, widgets: bad_widgets)
        end
      end

      [nil, "", "   ", "com.example\nShop", "com.example\0Shop"].each do |bad_bundle|
        assert_raises(ArgumentError, "expected bundle_id #{bad_bundle.inspect} to fail") do
          InstantRecord::Native::XcodeProject.new(**base, bundle_id: bad_bundle)
        end
      end

      [nil, "", "   "].each do |bad_pkg|
        assert_raises(ArgumentError, "expected package #{bad_pkg.inspect} to fail") do
          InstantRecord::Native::XcodeProject.new(**base, package: bad_pkg)
        end
      end

      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, headers: "", libraries: "../lib") }
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, headers: "../h", libraries: "") }
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, pages: "") }
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, packages: { "InstantRecordNative" => "../other" }) }
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, packages: [["Kit", "../a"], ["Kit", "../b"]]) }
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, packages: { "" => "../kit" }) }
      assert_raises(ArgumentError) { InstantRecord::Native::XcodeProject.new(**base, packages: { "Kit" => "" }) }
    end
  end

  test "id rejects negative, non-integer, and overflowing indices and formats max index" do
    project = InstantRecord::Native::XcodeProject.new(folder: INBOX, name: "Inbox", bundle_id: "dev.instantrecord.Inbox", package: "../pkg")

    assert_raises(ArgumentError) { project.send(:id, :app_file, -1) }
    assert_raises(ArgumentError) { project.send(:id, :app_file, "0") }
    assert_raises(ArgumentError) { project.send(:id, :app_file, 1 << 80) }
    assert_match(/\A1D\h{22}\z/, project.send(:id, :app_file, (1 << 80) - 1))
  end

  test "multiple extra products from the same local package path share one XCLocalSwiftPackageReference" do
    Dir.mktmpdir do |folder|
      FileUtils.mkdir_p(File.join(folder, "Shop"))
      File.write(File.join(folder, "Shop/ShopApp.swift"), "")

      pbxproj = InstantRecord::Native::XcodeProject.new(
        folder: folder, name: "Shop", bundle_id: "com.example.Shop",
        package: "../pkg",
        packages: { "Maps" => "../../kit", "MapsUI" => "../../kit", "Extra" => "../extra" }
      ).pbxproj

      assert_equal %w[InstantRecordNative Maps MapsUI Extra],
        section(pbxproj, "XCSwiftPackageProductDependency").scan(/productName = (\S+);/).flatten
      assert_equal %w[../pkg ../../kit ../extra],
        section(pbxproj, "XCLocalSwiftPackageReference").scan(/relativePath = (\S+);/).flatten
      assert_equal %w[../pkg ../../kit ../extra],
        section(pbxproj, "PBXProject").scan(/XCLocalSwiftPackageReference "([^"]+)"/).flatten
      assert_unique_object_ids(pbxproj)
      referenced = pbxproj.scan(/\b1D\h{22}\b/).uniq
      defined = pbxproj.scan(/^\t\t(1D\h{22}) /).flatten
      assert_empty referenced - defined
    end
  end

  private

  def section(pbxproj, name)
    pbxproj[%r{/\* Begin #{Regexp.escape(name)} section \*/\n(.*?)\n/\* End #{Regexp.escape(name)} section \*/}m, 1]
  end

  def assert_unique_object_ids(pbxproj)
    ids = pbxproj.scan(/^\t\t(1D\h{22}) /).flatten
    assert_equal ids.size, ids.uniq.size, "two objects share an id"
  end

  def with_dir_children(replacement)
    original = Dir.method(:children)
    Dir.singleton_class.class_eval do
      alias_method :__orig_children_for_test__, :children
      remove_method :children
      define_method(:children) { |path| replacement.call(path, original) }
    end
    yield
  ensure
    Dir.singleton_class.class_eval do
      remove_method :children
      alias_method :children, :__orig_children_for_test__
      remove_method :__orig_children_for_test__
    end
  end
end
