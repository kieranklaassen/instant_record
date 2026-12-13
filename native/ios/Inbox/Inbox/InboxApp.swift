import InstantRecordNative
import SwiftUI

/// The demos on iPhone. Their screens are Ruby, in demo/app/screens. This
/// file names the first one, says where each keeps its data, and registers
/// the views that screens ask for by name.
///
/// Launch arguments:
///   -server http://localhost:3000   the Rails demo
///   -screen mailbox                 start in the Inbox and not at the list of demos
///   -member maya -inbox support     who is reading which inbox there
///   -token <token>                  from bin/rails 'inbox:token[maya]'
///   -dev NO                         in a debug build, do not use bin/rails instant_record:dev
///   -follow NO                      do not follow the server's events while in front
///   -reset YES                      start as a phone that was never used
///
/// The server, member, inbox and token it was launched with are kept, and
/// used the next time it is opened with none given, as it is from the home
/// screen, which shows the list of demos.
@main
struct InboxApp: App {
    @StateObject private var host: AppHost

    init() {
        var views = Screens()
        views.register(ConversationViewProps.self) { props, actions in ConversationView(props: props, actions: actions) }
        views.register(InboxSummaryProps.self) { props, _ in InboxSummary(props: props) }

        let defaults = UserDefaults.standard
        // A launch argument is read like a setting but is gone at the next
        // launch. Keep these four as settings of the app's own.
        let given = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for name in ["server", "member", "inbox", "token"] {
            if let value = given[name] as? String { defaults.set(value, forKey: name) }
        }
        let server = defaults.string(forKey: "server") ?? "http://localhost:3000"
        let member = defaults.string(forKey: "member") ?? "maya"
        let first = defaults.string(forKey: "screen") == "mailbox"
            ? Route("mailbox", ["member": member, "inbox": defaults.string(forKey: "inbox") ?? "support"])
            : Route("demos")
        let reset = defaults.bool(forKey: "reset")
        let session = DemoSession(server: server, token: defaults.string(forKey: "token") ?? "", member: member, fresh: reset)
        let folder = URL.applicationSupportDirectory.appending(path: "mail")
        if reset { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        #if DEBUG
        let engine: Engine = DevelopmentEngine(server: server + "/instant_record", library: LibraryEngine())
        #else
        let engine: Engine = LibraryEngine()
        #endif
        // Each member's inbox has its own SQLite file (via ir_open) and syncs
        // through the core /instant_record engine using partition & member
        // headers. The other demos share one, synced as this phone's visitor.
        let host = AppHost(engine: engine, root: first, views: views, store: { route in
            guard let member = route.params["member"], let inbox = route.params["inbox"] else {
                return AppHost.Store(database: folder.appending(path: "demos.sqlite3").path, endpoint: "\(server)/instant_record",
                                     headers: ["X-Instant-Record-Scope": session.visitor])
            }
            let database = folder.appending(component: InboxStoreFilename.filename(member: member, inbox: inbox), directoryHint: .notDirectory).path
            return AppHost.Store(database: database,
                                 endpoint: "\(server)/instant_record",
                                 headers: [
                                    "X-Instant-Record-Partition": "mailbox_id:\(inbox)",
                                    "X-Instant-Record-Member": member,
                                 ])
        }, transport: Transport(prepare: session.prepare), follows: defaults.object(forKey: "follow") == nil || defaults.bool(forKey: "follow"))
        let capabilities = Capabilities()
        session.add(to: capabilities)
        session.changed = { [weak host] in host?.askerChanged() }
        host.capabilities = capabilities
        host.start()
        _host = StateObject(wrappedValue: host)
    }

    var body: some Scene {
        WindowGroup { AppView(host: host, waiting: "Getting what the server has", theme: .cora) }
    }
}
