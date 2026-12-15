module InstantRecord
  module Native
    class XcodeProject
      KINDS = %i[project root_group app_group test_group products_group app_target test_target app_sources test_sources app_frameworks
        app_product test_product app_proxy app_dependency package app_package_product app_package_build
        project_configurations app_configurations test_configurations
        project_debug project_release app_debug app_release test_debug test_release
        app_file app_other app_build test_file test_build resources pages_file pages_build
        widget_target widget_group widget_product widget_file widget_build widget_other widget_sources widget_frameworks
        widget_package_product widget_package_build widget_embed widget_embed_build widget_proxy widget_dependency
        widget_configurations widget_debug widget_release resource_file resource_build].freeze
      KIND_INDEX = KINDS.each_with_index.to_h.freeze

      MAX_OBJECT_INDEX = (1 << 80) - 1
      PBX_ESCAPES = { "\\" => "\\\\", '"' => '\"', "\n" => '\n', "\r" => '\r', "\t" => '\t' }.freeze

      private

      # An object's id: 24 hex digits that say what it is and which one.
      def id(kind, index = 0)
        kind_index = KIND_INDEX.fetch(kind) { raise KeyError, "unknown XcodeProject object kind: #{kind.inspect}" }
        unless index.is_a?(Integer) && index >= 0 && index <= MAX_OBJECT_INDEX
          raise ArgumentError, "XcodeProject object index out of range: #{index.inspect}"
        end
        format("1D%02X%020X", kind_index, index)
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
    end
  end
end
