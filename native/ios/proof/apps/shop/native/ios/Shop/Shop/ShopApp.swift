import InstantRecordNative
import SwiftUI

/// The hybrid app with no compiled library: its Ruby screens are asked of
/// Rails (HTTPEngine), so this is proven with no toolchain, and on the Mac.
/// It stands where the generator's own ShopApp.swift would, which has no Ruby
/// screens without --screen.
///
///   -only gallery   that Ruby screen alone, with no tabs
@main
struct ShopApp: App {
    @StateObject private var host: HybridHost
    private let app: AppHost
    private let only: String?

    init() {
        var views = Screens()
        views.register("PlaceView") { props, _ in PlaceView(name: props["name"]) }
        let defaults = UserDefaults.standard
        let address = defaults.string(forKey: "server") ?? "http://localhost:3000"
        only = defaults.string(forKey: "only")
        let app = AppHost(engine: HTTPEngine(server: address + "/instant_record"), root: Route(only ?? "catalog"), views: views,
                          store: { _ in AppHost.Store(database: "", endpoint: address + "/instant_record") })
        app.start()
        self.app = app
        _host = StateObject(wrappedValue: HybridHost(server: URL(string: address)!, app: app, screens: ["catalog", "product", "gallery"]))
    }

    var body: some Scene {
        WindowGroup {
            if only != nil { AppView(host: app) } else { HybridView(host: host) }
        }
    }
}
