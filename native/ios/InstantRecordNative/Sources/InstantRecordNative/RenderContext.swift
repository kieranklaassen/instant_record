import SwiftUI

final class RenderTheme: Equatable, Sendable {
    static let system = RenderTheme(Theme.system)
    static let cora = RenderTheme(Theme.cora)

    private final class CustomCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [RenderTheme] = []
        private let limit = 8

        func resolve(_ theme: Theme) -> RenderTheme {
            lock.lock()
            defer { lock.unlock() }
            if let hit = entries.first(where: { $0.theme == theme }) {
                return hit
            }
            let made = RenderTheme(theme)
            if entries.count >= limit {
                entries.removeFirst()
            }
            entries.append(made)
            return made
        }
    }

    private static let customCache = CustomCache()

    let theme: Theme
    let hasCustomFonts: Bool
    let readingBodyFont: Font
    let dateBodyFont: Font
    let uiBodyFont: Font
    let titleFont: Font
    let headlineFont: Font
    let subheadlineFont: Font
    let captionFont: Font
    let ink: Color
    let muted: Color
    let tint: Color
    let ui: Font.Design

    init(_ theme: Theme) {
        self.theme = theme
        let hasCustom = theme.titleFont != nil || theme.uiFont != nil || theme.readingFont != nil
        self.hasCustomFonts = hasCustom
        self.ink = theme.ink
        self.muted = theme.muted
        self.tint = theme.tint
        self.ui = theme.ui
        self.readingBodyFont = (hasCustom ? theme.font(.body, reading: true, face: nil) : nil) ?? .system(.body, design: theme.reading)
        self.dateBodyFont = (hasCustom ? theme.font(.body, reading: true, face: nil) : nil) ?? .system(.body, design: theme.ui)
        self.uiBodyFont = (hasCustom ? theme.font(.body, reading: false, face: nil) : nil) ?? .system(.body, design: theme.ui)
        self.titleFont = (hasCustom ? theme.font(.title, reading: false, face: nil) : nil) ?? .system(.title, design: theme.ui)
        self.headlineFont = (hasCustom ? theme.font(.headline, reading: false, face: nil) : nil) ?? .system(.headline, design: theme.ui)
        self.subheadlineFont = (hasCustom ? theme.font(.subheadline, reading: false, face: nil) : nil) ?? .system(.subheadline, design: theme.ui)
        self.captionFont = (hasCustom ? theme.font(.caption, reading: false, face: nil) : nil) ?? .system(.caption, design: theme.ui)
    }

    static func of(_ theme: Theme) -> RenderTheme {
        if theme == .system { return .system }
        if theme == .cora { return .cora }
        return customCache.resolve(theme)
    }

    static func == (lhs: RenderTheme, rhs: RenderTheme) -> Bool {
        lhs === rhs || lhs.theme == rhs.theme
    }

    @inline(__always)
    func textFont(_ styleName: String) -> Font {
        switch styleName {
        case "": readingBodyFont
        case "headline": headlineFont
        case "subheadline": subheadlineFont
        case "caption": captionFont
        case "title": titleFont
        default: uiBodyFont
        }
    }

    @inline(__always)
    func dateFont(_ styleName: String) -> Font {
        switch styleName {
        case "": dateBodyFont
        case "caption": captionFont
        case "headline": headlineFont
        case "subheadline": subheadlineFont
        case "title": titleFont
        default: uiBodyFont
        }
    }

    @inline(__always)
    func tone(_ name: String) -> Color {
        switch name {
        case "secondary": muted
        case "accent": tint
        default: ink
        }
    }
}

@MainActor
final class RenderContext {
    nonisolated let route: Route
    let host: AppHost
    nonisolated let hostID: ObjectIdentifier
    nonisolated let first: Bool
    nonisolated let idle: Bool
    nonisolated let styled: String
    nonisolated let renderTheme: RenderTheme
    nonisolated let lineLimit: Int?
    nonisolated let dateEpoch: Moment.Epoch
    private var plainContext: RenderContext?

    init(
        route: Route,
        host: AppHost,
        first: Bool,
        idle: Bool,
        styled: String,
        renderTheme: RenderTheme,
        lineLimit: Int? = nil,
        dateEpoch: Moment.Epoch = Moment.dayEpoch()
    ) {
        self.route = route
        self.host = host
        self.hostID = ObjectIdentifier(host)
        self.first = first
        self.idle = idle
        self.styled = styled
        self.renderTheme = renderTheme
        self.lineLimit = lineLimit
        self.dateEpoch = dateEpoch
    }

    var theme: Theme { renderTheme.theme }

    var plain: RenderContext {
        if !idle && styled.isEmpty { return self }
        if let plainContext { return plainContext }
        let made = RenderContext(route: route, host: host, first: first, idle: false, styled: "", renderTheme: renderTheme, lineLimit: lineLimit, dateEpoch: dateEpoch)
        plainContext = made
        return made
    }

    func withIdle(_ idle: Bool) -> RenderContext {
        if self.idle == idle && styled.isEmpty { return self }
        return RenderContext(route: route, host: host, first: first, idle: idle, styled: "", renderTheme: renderTheme, lineLimit: lineLimit, dateEpoch: dateEpoch)
    }

    func withLineLimit(_ limit: Int?) -> RenderContext {
        if self.lineLimit == limit { return self }
        return RenderContext(route: route, host: host, first: first, idle: idle, styled: styled, renderTheme: renderTheme, lineLimit: limit, dateEpoch: dateEpoch)
    }

    func matches(route: Route, host: AppHost, first: Bool, idle: Bool, styled: String, theme: Theme, lineLimit: Int?, dateEpoch: Moment.Epoch) -> Bool {
        self.host === host
            && self.first == first
            && self.idle == idle
            && self.styled == styled
            && self.lineLimit == lineLimit
            && self.dateEpoch == dateEpoch
            && self.route == route
            && self.renderTheme.theme == theme
    }

    nonisolated static func same(_ lhs: RenderContext, _ rhs: RenderContext) -> Bool {
        if lhs === rhs { return true }
        return lhs.hostID == rhs.hostID
            && lhs.renderTheme == rhs.renderTheme
            && lhs.dateEpoch == rhs.dateEpoch
            && lhs.lineLimit == rhs.lineLimit
            && lhs.first == rhs.first
            && lhs.idle == rhs.idle
            && lhs.styled == rhs.styled
            && lhs.route == rhs.route
    }
}

@MainActor
final class ContextCache {
    var current: RenderContext?

    func resolve(
        route: Route,
        host: AppHost,
        first: Bool,
        idle: Bool,
        styled: String,
        theme: Theme,
        lineLimit: Int? = nil,
        dateEpoch: Moment.Epoch = Moment.dayEpoch()
    ) -> RenderContext {
        if let current, current.matches(route: route, host: host, first: first, idle: idle, styled: styled, theme: theme, lineLimit: lineLimit, dateEpoch: dateEpoch) {
            return current
        }
        let next = RenderContext(route: route, host: host, first: first, idle: idle, styled: styled, renderTheme: RenderTheme.of(theme), lineLimit: lineLimit, dateEpoch: dateEpoch)
        current = next
        return next
    }
}
