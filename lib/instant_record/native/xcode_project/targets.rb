module InstantRecord
  module Native
    class XcodeProject
      # `kind` names one of a target's objects for `id`: the app's `:sources`
      # are `:app_sources`. `others` are its files that are not compiled.
      Target = Struct.new(:prefix, :name, :product, :file_type, :type, :sources, :others, :packages, :extra_phases, :dependencies, :settings, keyword_init: true) do
        def kind(part) = :"#{prefix}_#{part}"
      end
      private_constant :Target

      private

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
    end
  end
end
