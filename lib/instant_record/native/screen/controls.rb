# frozen_string_literal: true

module InstantRecord
  module Native
    class Screen
      # -- Controls. Each is kept by `name` and reaches `perform` in `values`,
      # as a field's text does. With an `action` it is performed at once.
      # Amounts are strings, as every value that crosses is: min: "0".

      # A box to type in. `label` is what it shows while empty and what it is
      # called aloud. What is typed stays on the phone until the next action
      # from this screen, reaches `perform` in `values` under `name`, and the
      # box is emptied once that action has been performed. A button beside a
      # field cannot be pressed while every field of the screen is blank.
      def field(name, label: "", value: "", multiline: false)
        node = add("field", value)
        node.set("name", name)
        node.set("label", label)
        node.set("multiline", "true") if multiline
        node
      end

      # A switch. Its value is "true" or "false".
      def toggle(name, label: "", on: false, action: "", args: Node.empty_strings)
        control("toggle", name, label, on ? "true" : "false", action, args)
      end

      # A slider says where the finger left it.
      def slider(name, label: "", value: "", min: "0", max: "1", step: "0.01", action: "", args: Node.empty_strings)
        bounds(control("slider", name, label, value, action, args), min, max, step)
      end

      def stepper(name, label: "", value: "0", min: "0", max: "100", step: "1", action: "", args: Node.empty_strings)
        bounds(control("stepper", name, label, value, action, args), min, max, step)
      end

      # One of several `option`s. `style` is "menu", "segmented" or "inline".
      def picker(name, label: "", value: "", style: "menu", action: "", args: Node.empty_strings)
        node = control("picker", name, label, value, action, args)
        node.set("style", style)
        inside(node) { yield }
      end

      def option(label, value)
        node = add("option", label)
        node.set("value", value)
        node
      end

      # A day, and with `time: true` a moment, as ISO 8601.
      def date_picker(name, label: "", value: "", time: false, action: "", args: Node.empty_strings)
        node = control("dates", name, label, value, action, args)
        node.set("time", "true") if time
        node
      end

      # A colour, as "#RRGGBB".
      def color_picker(name, label: "", value: "", action: "", args: Node.empty_strings)
        control("colors", name, label, value, action, args)
      end

      def secure_field(name, label: "")
        control("secure", name, label, "", "", Node.empty_strings)
      end

      def text_editor(name, label: "", value: "", height: "")
        node = control("editor", name, label, value, "", Node.empty_strings)
        node.set("height", height)
        node
      end

      # What is typed is performed when it is sent.
      def search_field(name, label: "Search", value: "", action: "", args: Node.empty_strings)
        control("search", name, label, value, action, args)
      end

      # A search field in the navigation bar, over a screen or list.
      # What is typed is performed when it is sent, and again when cleared.
      def search_bar(name, label: "Search", value: "", action: "", args: Node.empty_strings)
        control("search-bar", name, label, value, action, args)
      end

      # Several days, as "2026-11-28,2026-11-29".
      def days_picker(name, label: "", value: "", action: "", args: Node.empty_strings)
        control("days", name, label, value, action, args)
      end

      def paste_button(name, action: "", args: Node.empty_strings)
        control("paste", name, "", "", action, args)
      end

      def control_group
        inside(add("controls")) { yield }
      end

      # Outside a list: fields and controls in the system's form.
      def settings_form
        inside(add("form")) { yield }
      end

      # A photo the person picks, as base64 JPEG of at most 1024 points a side.
      def photo_picker(name, label: "Choose a photo", action: "", args: Node.empty_strings)
        control("photo", name, label, "", action, args)
      end

      # One to five stars.
      def star_rating(name, label: "", value: "0", action: "", args: Node.empty_strings)
        control("rating", name, label, value, action, args)
      end

      def chip(label, action: "", args: Node.empty_strings, selected: false)
        node = add("chip")
        act(node, label, action, args, "")
        node.set("selected", "true") if selected
        node
      end

      # What a finger draws, as an SVG path.
      def signature_pad(name, height: "160", action: "", args: Node.empty_strings)
        node = control("signature", name, "", "", action, args)
        node.set("height", height)
        node
      end

      def copy_button(label, value)
        node = add("copy", label)
        node.set("value", value)
        node
      end

      private

      def control(kind, name, label, value, action, args)
        node = add(kind, label)
        node.action = action
        node.args = args
        node.set("name", name)
        node.set("value", value)
        node
      end

      def bounds(node, min, max, step)
        node.set("min", min)
        node.set("max", max)
        node.set("step", step)
        node
      end
    end
  end
end
