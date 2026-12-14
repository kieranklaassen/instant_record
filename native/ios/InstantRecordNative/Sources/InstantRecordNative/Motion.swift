import SwiftUI

/// How a Ruby screen moves. Ruby names it once, as styles, and SwiftUI runs
/// it each frame. An element that names none of these never comes here.
enum Motion {
    /// The styles this file draws. Modifiers.swift draws the others.
    static let names: Set<String> = [
        "enter", "leave", "appear", "stagger", "content", "matched", "opens", "scroll-effect", "parallax", "phases", "keyframes", "keyframes-loop",
        "symbol-change", "haptic", "trigger", "shown", "when", "glass-id", "glass-union", "accessibility-linked-group", "accessibility-rotor-entry", "accessibility-rotor", "touches", "gesture",
    ]

    /// Reduce Motion, outside a view.
    @MainActor
    static var reduced: Bool {
        #if os(iOS)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// "spring 0.4 0.2 delay 0.1": its name, seconds, bounce, and how long it waits.
    static func curve(_ text: String) -> Animation {
        let words = text.split(separator: " ").map(String.init)
        let wait = words.firstIndex(of: "delay")
        let amounts = words[..<(wait ?? words.endIndex)].dropFirst().compactMap(number)
        let seconds = amounts.first.map { max(0.01, $0) }
        let bounce = amounts.count > 1 ? min(max(amounts[1], -1), 1) : nil
        var curve: Animation
        switch words.first {
        case "spring": curve = seconds == nil ? .spring : .spring(duration: seconds ?? 0.5, bounce: bounce ?? 0)
        case "bouncy": curve = .bouncy(duration: seconds ?? 0.5, extraBounce: bounce ?? 0)
        case "snappy": curve = .snappy(duration: seconds ?? 0.5, extraBounce: bounce ?? 0)
        case "smooth": curve = .smooth(duration: seconds ?? 0.5, extraBounce: bounce ?? 0)
        case "ease-in": curve = .easeIn(duration: seconds ?? 0.35)
        case "ease-out": curve = .easeOut(duration: seconds ?? 0.35)
        case "ease-in-out": curve = .easeInOut(duration: seconds ?? 0.35)
        case "linear": curve = .linear(duration: seconds ?? 0.35)
        default: curve = .default
        }
        if let wait, wait + 1 < words.count, let delay = number(words[wait + 1]) { curve = curve.delay(max(0, delay)) }
        return curve
    }

    static func number(_ text: String) -> Double? { Double(text).flatMap { $0.isFinite ? $0 : nil } }

    /// Non-empty identifier for `glass-union` with no leading/trailing whitespace or newlines.
    nonisolated static func glassUnionID(_ raw: String) -> String? {
        AccessibilityAndLayoutModifiers.namespaceID(raw)
    }

    /// "fade bottom" as a transition. With Reduce Motion, all of them fade.
    static func transition(_ text: String, reduced: Bool) -> AnyTransition {
        let words = text.split(separator: " ")
        if words == ["none"] { return .identity }
        if reduced { return .opacity }
        return words.reduce(AnyTransition.identity) { $0.combined(with: part(String($1))) }
    }

    private static func part(_ word: String) -> AnyTransition {
        switch word {
        case "fade": .opacity
        case "scale": .scale(scale: 0.8)
        case "blur": .modifier(active: Blurred(radius: 10), identity: Blurred(radius: 0))
        case "top": .move(edge: .top)
        case "bottom": .move(edge: .bottom)
        case "leading": .move(edge: .leading)
        case "trailing": .move(edge: .trailing)
        default: .identity
        }
    }

    /// Where an element is while it is not yet there, for `appear` and `scroll-effect`.
    struct Away: Equatable {
        var opacity = 1.0, scale = 1.0, blur = 0.0, x = 0.0, y = 0.0

        init(_ text: String, reduced: Bool) {
            let words = Set(text.split(separator: " ").map(String.init))
            if reduced {
                opacity = words.isEmpty || words == ["none"] ? 1 : 0
                return
            }
            if words.contains("fade") { opacity = 0 }
            if words.contains("scale") { scale = 0.8 }
            if words.contains("blur") { blur = 10 }
            if words.contains("top") { y = -40 }
            if words.contains("bottom") { y = 40 }
            if words.contains("leading") { x = -40 }
            if words.contains("trailing") { x = 40 }
        }
    }

    /// One phase, or one key frame.
    struct Frame: Equatable {
        var seconds = 0.0, scale = 1.0, opacity = 1.0, rotate = 0.0, x = 0.0, y = 0.0, blur = 0.0

        /// Over what came before, for a key frame. Nil when it cannot be read.
        init?(_ words: [String], over before: Frame = Frame()) {
            guard !words.isEmpty, words.count % 2 == 0 else { return nil }
            self = before
            for at in stride(from: 0, to: words.count, by: 2) {
                guard let amount = Motion.number(words[at + 1]) else { return nil }
                switch words[at] {
                case "scale": scale = amount
                case "opacity": opacity = min(max(amount, 0), 1)
                case "rotate": rotate = amount
                case "x": x = amount
                case "y": y = amount
                case "blur": blur = max(0, amount)
                default: return nil
                }
            }
        }

        init() {}
    }

    /// "scale 1; scale 1.1 opacity 0.8". Empty when any of it cannot be read.
    static func phases(_ text: String) -> [Frame] {
        let all = text.split(separator: ";").map { Frame($0.split(separator: " ").map(String.init)) }
        return all.count > 1 && !all.contains(nil) ? all.compactMap { $0 } : []
    }

    /// "0.1 scale 1.3; 0.2 scale 1". A frame keeps what it does not name.
    static func frames(_ text: String) -> [Frame] {
        var out: [Frame] = []
        for one in text.split(separator: ";") {
            let words = one.split(separator: " ").map(String.init)
            guard let seconds = words.first.flatMap(number), seconds >= 0, var frame = Frame(Array(words.dropFirst()), over: out.last ?? Frame()) else { return [] }
            frame.seconds = max(seconds, 0.01)
            out.append(frame)
        }
        return out
    }

    /// What a style is while `when` does not hold.
    static let rests = ["opacity": "1", "zoom": "1", "offset-x": "0", "offset-y": "0", "rotate": "0", "rotate-3d": "0", "blur": "0", "saturation": "1",
                        "contrast": "1", "brightness": "0", "grayscale": "0", "hue": "0", "padding": "0", "corner": "0"]

    /// What else it may swap, given an `else`. Another style would make and
    /// unmake the view each time.
    static let swapped: Set<String> = ["color", "background", "tint", "font", "weight", "width", "height", "border"]

    /// "liked true zoom 1.3 else 1": the style it comes to.
    static func when(_ text: String, local: (String) -> String) -> (name: String, value: String)? {
        let parts = text.split(separator: " ", maxSplits: 3).map(String.init)
        guard parts.count > 2 else { return nil }
        let rest = (parts.count > 3 ? parts[3] : "").components(separatedBy: " else ")
        let name = parts[2]
        guard rests[name] != nil || (swapped.contains(name) && rest.count > 1) else { return nil }
        if local(parts[0]) == parts[1] { return (name, rest[0]) }
        return (rest.count > 1 ? rest[1] : rests[name]).map { (name, $0) }
    }

    /// "open true", "tab !2", or "open" alone for "true".
    static func shown(_ text: String, local: (String) -> String) -> Bool {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard let name = parts.first else { return true }
        let wanted = parts.count > 1 ? parts[1] : "true"
        return wanted.hasPrefix("!") ? local(name) != String(wanted.dropFirst()) : local(name) == wanted
    }
}

private struct Blurred: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}
