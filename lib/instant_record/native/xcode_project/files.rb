module InstantRecord
  module Native
    class XcodeProject
      private

      def resource_build_files
        numbered(resources) { |file, n| build_file(:resource_build, file, "Resources", ref: :resource_file, index: n) }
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
    end
  end
end
