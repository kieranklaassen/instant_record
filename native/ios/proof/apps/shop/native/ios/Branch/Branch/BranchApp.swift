import InstantRecordNative
import SwiftUI

/// The compiled app with what the generator leaves to the developer: one
/// database for each account, and releases over the air.
///
///   -releaseKey <public key>   take releases signed with it
///   -reset YES                 start with no data and no release
@main
struct BranchApp: App {
    @StateObject private var host: HybridHost

    init() {
        var views = Screens()
        views.register("PlaceView") { props, _ in PlaceView(name: props["name"]) }
        let defaults = UserDefaults.standard
        let address = defaults.string(forKey: "server") ?? "http://localhost:3000"
        let folder = URL.applicationSupportDirectory
        if defaults.bool(forKey: "reset") { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let server = URL(string: address)!
        let releases = defaults.string(forKey: "releaseKey").flatMap { Releases(source: server.appending(path: "native_release"), key: $0, built: 1) }
        let app = AppHost(engine: LibraryEngine(), root: Route("catalog"), views: views, store: { route in
            let account = route.params["account"] ?? "anna"
            return AppHost.Store(database: folder.appending(path: "\(account).sqlite3").path, endpoint: address + "/instant_record",
                                 headers: ["X-Instant-Record-Scope": account])
        })
        app.start()
        _host = StateObject(wrappedValue: HybridHost(server: server, app: app, screens: rubyScreens, releases: releases))
    }

    var body: some Scene {
        WindowGroup { HybridView(host: host) }
    }
}
