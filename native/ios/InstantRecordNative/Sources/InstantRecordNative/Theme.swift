import CoreText
import SwiftUI

/// How the app looks: its colours and the two faces its text is set in. The
/// renderer's stock elements use it, and a hand-written view reads it from
/// the environment (`@Environment(\.theme)`), so the screens Ruby draws and
/// the ones written in SwiftUI look like one app.
///
///     AppView(host: host, theme: .cora)
///
/// The default, `.system`, changes nothing: lists, bars and text are iOS's
/// own. Every size stays a system text style, so Dynamic Type works as before.
public struct Theme: Equatable, Sendable {
    /// Behind a screen, and behind a list. Nil leaves the system's.
    public var page: Color?
    /// A list's rows, and a card. Nil leaves the system's.
    public var surface: Color?
    /// A quiet fill: a field, a bubble, the status line. Nil leaves the system's.
    public var fill: Color?
    /// The line between rows and around a field. Nil leaves the system's.
    public var hairline: Color?
    /// Text.
    public var ink: Color = .primary
    /// Quieter text: `tone: "secondary"`.
    public var muted: Color = .secondary
    /// Links, buttons and `tone: "accent"`.
    public var tint: Color = .accentColor
    /// A filled shape that stands out, such as a bubble of your own words.
    public var accent: Color = .accentColor
    /// Text on `accent`.
    public var onAccent: Color = .white
    /// The face of headlines, labels and controls.
    public var ui: Font.Design = .default
    /// The face of running text: a `text` with no style, a field, and
    /// whatever a hand-written view sets in it, such as a message's subject
    /// and body. A view sets a face on the text itself, with
    /// `.fontDesign(theme.reading)` or `.fontDesign(theme.ui)`: set around
    /// a whole screen, one face wins over every other inside it.
    public var reading: Font.Design = .default
    /// A face the app carries in place of a system one, named as
    /// `Font.custom` takes it: its PostScript name, such as "Charter-Roman".
    /// The font files go in the app's folder, and the renderer registers
    /// them when it starts. Each size stays relative to its text style, so
    /// Dynamic Type works. Nil leaves `ui` and `reading` as they are.
    ///
    /// `titleFont` sets largeTitle to headline and the navigation bar's
    /// titles, `uiFont` the smaller styles, labels and controls, and
    /// `readingFont` running text.
    public var titleFont: String?
    public var uiFont: String?
    public var readingFont: String?
    /// How round a card's corners are, in points.
    public var corner: CGFloat = 16

    public init() {}

    private static func named(_ face: String?) -> String? {
        guard let face else { return nil }
        let trimmed = face.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A text style's face when the theme names one, or nil for the system's.
    /// `reading` is for running text: a `text` with no style. `face` asks
    /// for one of the three whatever the style ("title", "ui", "reading"),
    /// as for figures set large in the interface's face.
    func font(_ style: Font.TextStyle, reading: Bool = false, face: String? = nil) -> Font? {
        guard titleFont != nil || uiFont != nil || readingFont != nil else { return nil }
        let chosen: String? = switch face {
        case "title": Self.named(titleFont) ?? Self.named(uiFont)
        case "ui": Self.named(uiFont)
        case "reading": Self.named(readingFont)
        default:
            switch style {
            case .largeTitle, .title, .title2, .title3, .headline: Self.named(titleFont) ?? Self.named(uiFont)
            default: Self.named(reading ? readingFont : uiFont)
            }
        }
        guard let chosen else { return nil }
        return .custom(chosen, size: Self.size(style), relativeTo: style)
    }

    /// Each style's size at the default text size, which Dynamic Type scales.
    static func size(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        default: 17
        }
    }

    /// The font files in the app, registered for this process once.
    static let carried: Void = {
        let files = ["ttf", "otf"].flatMap { Bundle.main.urls(forResourcesWithExtension: $0, subdirectory: nil) ?? [] }
        // One at a time and at once: the list form finishes later, after the
        // first screen has looked for the faces and fallen back to the system's.
        for file in files { CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) }
    }()

    /// iOS as it comes.
    public static let system = Theme()

    /// Cora's look: warm paper, ink and one blue, flat, with hairlines and
    /// no cool grey. Cora's own typefaces are licensed and are not here. The
    /// system's rounded face stands in for headlines and controls, and its
    /// serif for what is read. In the dark it is the same ramp from the
    /// other end.
    public static let cora: Theme = {
        var theme = Theme()
        theme.page = Color(Cora.page)
        theme.surface = Color(Cora.surface)
        theme.fill = Color(Cora.fill)
        theme.hairline = Color(Cora.hairline)
        theme.ink = Color(Cora.ink)
        theme.muted = Color(Cora.muted)
        theme.tint = Color(Cora.tint)
        theme.accent = Color(Cora.accent)
        theme.onAccent = Color(Cora.onAccent)
        theme.ui = .rounded
        theme.reading = .serif
        return theme
    }()

    /// One colour as 0xRRGGBB, in the light and in the dark.
    struct Shade: Sendable {
        let light: UInt32
        let dark: UInt32
    }

    /// Cora's tokens. Light: page, white, stone ink, sky-600 for links and
    /// sky-300 as a fill under dark text. Dark: stone-950 page, stone-900
    /// surface, stone-100 ink, sky-300 for links and fills.
    enum Cora {
        static let page = Shade(light: 0xFBF8F2, dark: 0x221E1B)
        static let surface = Shade(light: 0xFFFFFF, dark: 0x2D2824)
        static let fill = Shade(light: 0xF0E9DE, dark: 0x3B3530)
        static let hairline = Shade(light: 0xE2D9CC, dark: 0x4A433C)
        static let ink = Shade(light: 0x302B26, dark: 0xF3EEE6)
        static let muted = Shade(light: 0x6E6456, dark: 0xB8AD9E)
        static let tint = Shade(light: 0x2F6CA3, dark: 0x86B2D9)
        static let accent = Shade(light: 0x86B2D9, dark: 0x86B2D9)
        static let onAccent = Shade(light: 0x221E1B, dark: 0x221E1B)
    }

    #if canImport(UIKit)
    typealias BarSystemDesign = UIFontDescriptor.SystemDesign
    #else
    typealias BarSystemDesign = NSFontDescriptor.SystemDesign
    #endif

    static func barSystemDesign(for design: Font.Design) -> BarSystemDesign {
        switch design {
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        default: .default
        }
    }

    #if canImport(UIKit)
    /// A face of the app's own for a title in the bar. It grows with the reader's
    /// letters from the size it has at the usual one, and no further than a bar
    /// has room for.
    @MainActor
    static func barFace(_ name: String, _ style: UIFont.TextStyle, compatibleWith traits: UITraitCollection? = nil) -> UIFont? {
        let usual = UITraitCollection(preferredContentSizeCategory: .large)
        let size = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: usual).pointSize
        guard let font = UIFont(name: name, size: size) else { return nil }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: font, maximumPointSize: style == .largeTitle ? 48 : 23, compatibleWith: traits)
    }

    /// The navigation bar's titles are UIKit's to draw. Give them the
    /// theme's face and ink. The system theme leaves them alone.
    @MainActor
    func styleBars() {
        _ = Self.carried
        let title = Self.named(titleFont)
        let interface = Self.named(uiFont)
        guard ui != .default || title != nil || interface != nil else { return }
        let design = Self.barSystemDesign(for: ui)
        func face(_ style: UIFont.TextStyle, named: String?) -> UIFont {
            if let named, let font = Self.barFace(named, style) { return font }
            let plain = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style).withSymbolicTraits(.traitBold)
            return UIFont(descriptor: plain?.withDesign(design) ?? plain ?? .preferredFontDescriptor(withTextStyle: style), size: 0)
        }
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: face(.largeTitle, named: title ?? interface), .foregroundColor: UIColor(ink)]
        bar.titleTextAttributes = [.font: face(.headline, named: title ?? interface), .foregroundColor: UIColor(ink)]
        guard let interface, let small = UIFont(name: interface, size: 13) else { return }
        let scaled = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: small)
        UISegmentedControl.appearance().setTitleTextAttributes([.font: scaled], for: .normal)
        UITabBarItem.appearance().setTitleTextAttributes([.font: scaled.withSize(10)], for: .normal)
    }
    #else
    @MainActor
    func styleBars() { _ = Self.carried }
    #endif
}

extension Color {
    /// A colour that follows the light and the dark appearance.
    init(_ shade: Theme.Shade) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: shade.dark) : UIColor(rgb: shade.light) })
        #else
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(rgb: shade.dark) : NSColor(rgb: shade.light) })
        #endif
    }
}

#if canImport(UIKit)
private typealias PlatformColor = UIColor
#else
private typealias PlatformColor = NSColor
#endif

private extension PlatformColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.system
}

public extension EnvironmentValues {
    /// The look the app was given. A hand-written view reads its colours and
    /// faces from here.
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}
