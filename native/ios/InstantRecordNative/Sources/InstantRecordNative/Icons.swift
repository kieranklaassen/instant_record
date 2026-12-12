/// Icons by what they mean. A screen names the meaning, so the same Ruby can
/// be drawn by a renderer for another platform, and this table picks the
/// SF Symbol and what it is called aloud. A name that is not here is used as
/// an SF Symbol name as given, and is not spoken.
enum Icons {
    static func resolve(_ name: String) -> (symbol: String, spoken: String) {
        switch name {
        case "person": ("person.crop.circle", "Account")
        case "filter": ("slider.horizontal.3", "View")
        case "archive": ("archivebox", "Archive")
        case "inbox": ("tray", "Inbox")
        case "unread": ("circle.fill", "Unread")
        case "read": ("envelope.open", "Read")
        case "send": ("arrow.up.circle.fill", "Send")
        case "compose": ("square.and.pencil", "Compose")
        default: (name, "")
        }
    }

    static func symbol(_ name: String) -> String { resolve(name).symbol }
    static func spoken(_ name: String) -> String { resolve(name).spoken }
}
