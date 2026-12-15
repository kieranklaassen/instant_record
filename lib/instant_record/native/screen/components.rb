# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
      # A view written in SwiftUI (or Compose), by the name the app registered
      # it under. The block hands it typed props.
      def swift(name)
        node = add("swift", name)
        inside(node) { yield } if block_given?
        node
      end

      # A page Rails serves, among native elements: the part of a screen that
      # ships with a deploy. Its bar is the screen's. It fills what room is
      # left, so it stands beside a list and not in one. Needs the network, and
      # an app that was given its server (HybridHost, or AppHost's `site`).
      def web(path)
        add("web", path)
      end

      # Platform-neutral alias for `swift`: hands typed props to a registered
      # native component.
      def component(name)
        node = add("swift", name)
        inside(node) { yield } if block_given?
        node
      end

      # A string for the native view, by name: `props["subject"]` in Swift.
      # Passing nil omits the prop (matching an optional field in a contract).
      def prop(name, value)
        return nil if value.nil?
        typed(name, "string", value.to_s)
      end

      # A yes or no for the native view: `props.bool("archived")`.
      def flag(name, value)
        return nil if value.nil?
        typed(name, "bool", value ? "true" : "false")
      end

      # A whole number for the native view: `props.int("unread")`.
      def number(name, value)
        return nil if value.nil?
        typed(name, "int", value.to_s)
      end

      # A floating-point number for the native view: `props.double("score")`.
      def decimal(name, value)
        return nil if value.nil?
        typed(name, "float", value.to_s)
      end

      # A moment for the native view, as ISO 8601: `props.date("sent")`.
      def time(name, iso8601)
        return nil if iso8601.nil?
        typed(name, "date", iso8601.to_s)
      end

      # A list for the native view, by name. The block holds its records or
      # unnamed scalar items (`prop "", value`).
      def props(name)
        node = add("props")
        node.set("name", name)
        inside(node) { yield }
      end

      # One entry of a list (`record { ... }`), or a named nested object
      # (`record("sender") { ... }`): the block holds its props.
      def record(name = "")
        node = add("record")
        node.set("name", name)
        inside(node) { yield }
      end

      private

      def typed(name, type, value)
        node = add("prop", value)
        if name.empty?
          node.set_p1("type", type, Node::SAFE_P1_KV)
        else
          node.set_p2("name", name, "type", type, Node::SAFE_P2_KEYS_V2)
        end
        node
      end
    end
  end
end
