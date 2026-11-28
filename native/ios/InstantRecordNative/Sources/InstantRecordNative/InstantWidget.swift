import SwiftUI
import WidgetKit

/// One widget of an app's, by its name. The extension lists them:
///
///     @main struct ShopWidgets: WidgetBundle {
///         var body: some Widget {
///             InstantWidget("stock", title: "Stock", sizes: [.small], group: "group.com.example.Shop", scheme: "com.example.shop")
///         }
///     }
///
/// It knows nothing of what it shows, and runs none of the app's Ruby: the
/// app left what to draw in the group's folder (WidgetSnapshots).
public struct InstantWidget: Widget {
    private let name: String
    private let title: String
    private let about: String
    private let sizes: [WidgetSize]
    private let group: String
    private let scheme: String
    private let theme: Theme

    public init(_ name: String, title: String, about: String = "", sizes: [WidgetSize], group: String, scheme: String, theme: Theme = .system) {
        self.name = name
        self.title = title
        self.about = about
        self.sizes = sizes
        self.group = group
        self.scheme = scheme
        self.theme = theme
    }

    /// WidgetKit asks for one. A widget with no name shows nothing.
    public init() {
        self.init("", title: "", sizes: [.small], group: "", scheme: "")
    }

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: name, provider: SnapshotProvider(name: name, snapshots: WidgetSnapshots(group: group))) {
            SnapshotView(entry: $0, scheme: scheme, theme: theme)
        }
        .configurationDisplayName(title)
        .description(about)
        .supportedFamilies(sizes.compactMap(\.family))
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let node: Node?
    let size: WidgetSize
}

/// Reads what the app last drew. The app asks for another reading when that
/// changes. Once an hour it is read again anyway, in case the asking was lost.
struct SnapshotProvider: TimelineProvider {
    let name: String
    let snapshots: WidgetSnapshots

    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, node: nil, size: WidgetSize(context.family)) }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) { completion(entry(WidgetSize(context.family))) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Timeline(entries: [entry(WidgetSize(context.family))], policy: .after(.now + 3600)))
    }

    func entry(_ size: WidgetSize) -> SnapshotEntry {
        SnapshotEntry(date: .now, node: snapshots.read(widget: name, size: size), size: size)
    }
}

struct SnapshotView: View {
    let entry: SnapshotEntry
    let scheme: String
    let theme: Theme

    var body: some View {
        content
            .tint(theme.tint)
            .environment(\.theme, theme)
            .containerBackground(for: .widget) {
                if let colors { WidgetColors(colors: colors, theme: theme) } else { Rectangle().fill(backdrop) }
            }
            .widgetURL(Self.tap(entry.node, scheme: scheme))
    }

    @ViewBuilder private var content: some View {
        if let node = entry.node {
            WidgetNodeView(node: node, size: entry.size, scheme: scheme)
        } else if entry.size == .accessoryInline {
            Text("Open the app")
        } else {
            VStack { Image(systemName: "arrow.up.forward.app"); Text("Open the app").font(.caption) }.foregroundStyle(.secondary)
        }
    }

    private var backdrop: AnyShapeStyle { theme.surface.map(AnyShapeStyle.init) ?? AnyShapeStyle(.background) }
    private var colors: String? { entry.node?.children(of: "backdrop").first?.prop("colors") }

    /// Where a tap on the widget leads. With nowhere named, the app opens as it was.
    static func tap(_ node: Node?, scheme: String) -> URL? {
        guard let opens = node?.children(of: "opens").first else { return nil }
        return DeepLink.url(Route(opens.prop("link"), opens.params), scheme: scheme)
    }
}
