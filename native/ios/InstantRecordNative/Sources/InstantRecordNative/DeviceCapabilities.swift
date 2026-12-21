import CoreLocation
import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

enum Haptics {
    @MainActor static func play(_ style: String) {
        #if os(iOS)
        switch style {
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
        case "selection": UISelectionFeedbackGenerator().selectionChanged()
        case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        default: UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        #endif
    }
}

enum Network {
    struct Snapshot: Sendable, Equatable {
        let satisfied: Bool
        let kind: String
        let expensive: Bool

        static let offline = Snapshot(satisfied: false, kind: "other", expensive: false)

        init(satisfied: Bool, kind: String, expensive: Bool) {
            self.satisfied = satisfied
            self.kind = kind
            self.expensive = expensive
        }

        init(path: NWPath) {
            self.satisfied = path.status == .satisfied
            self.kind = path.usesInterfaceType(.wifi) ? "wifi" : path.usesInterfaceType(.cellular) ? "cellular" : "other"
            self.expensive = path.isExpensive
        }

        var dictionary: [String: Any] {
            ["online": satisfied, "kind": kind, "expensive": expensive]
        }
    }

    @MainActor
    static func status() async throws -> [String: Any] {
        try Task.checkCancellation()
        let monitor = NWPathMonitor()
        return try await firstSnapshot(from: monitor, cancel: { monitor.cancel() }, map: { Snapshot(path: $0) }).dictionary
    }

    @MainActor
    static func status<S: AsyncSequence & Sendable>(
        stream: S,
        cancel: @escaping @Sendable () -> Void
    ) async throws -> [String: Any] where S.Element == Snapshot {
        try await firstSnapshot(from: stream, cancel: cancel, map: { $0 }).dictionary
    }

    private static func firstSnapshot<S: AsyncSequence & Sendable>(
        from stream: S,
        cancel: @escaping @Sendable () -> Void,
        map: @Sendable (S.Element) -> Snapshot
    ) async throws -> Snapshot {
        if Task.isCancelled {
            cancel()
            throw CancellationError()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            defer { cancel() }
            for try await element in stream {
                return map(element)
            }
            try Task.checkCancellation()
            return .offline
        } onCancel: {
            cancel()
        }
    }
}

/// Where the device is, once. It keeps itself until it has an answer.
@MainActor
final class Locator: NSObject, @preconcurrency CLLocationManagerDelegate {
    @MainActor
    protocol Client: AnyObject {
        var authorizationStatus: CLAuthorizationStatus { get }
        func attach(_ delegate: CLLocationManagerDelegate?)
        func requestWhenInUseAuthorization()
        func requestLocation()
        func cancelLocation()
    }

    @MainActor
    private final class SystemClient: Client {
        private let manager = CLLocationManager()
        var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }
        func attach(_ delegate: CLLocationManagerDelegate?) { manager.delegate = delegate }
        func requestWhenInUseAuthorization() { manager.requestWhenInUseAuthorization() }
        func requestLocation() { manager.requestLocation() }
        func cancelLocation() { manager.stopUpdatingLocation() }
    }

    private let client: any Client
    private var activeRequest: (id: UInt64, answer: CheckedContinuation<CLLocation, Error>)?
    private var nextRequestID: UInt64 = 0
    private var kept: Locator?
    private var requestedLocation = false

    init(client: (any Client)? = nil) {
        self.client = client ?? SystemClient()
        super.init()
    }

    func current() async throws -> CLLocation {
        try Task.checkCancellation()
        guard activeRequest == nil else {
            throw Capabilities.Failure("Location is already being requested")
        }
        nextRequestID &+= 1
        let requestID = nextRequestID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer in
                if Task.isCancelled {
                    answer.resume(throwing: CancellationError())
                    return
                }
                guard self.activeRequest == nil else {
                    answer.resume(throwing: Capabilities.Failure("Location is already being requested"))
                    return
                }
                self.activeRequest = (requestID, answer)
                kept = self
                client.attach(self)
                guard self.activeRequest?.id == requestID else { return }
                if client.authorizationStatus == .notDetermined {
                    client.requestWhenInUseAuthorization()
                } else {
                    begin()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeRequest?.id == requestID else { return }
                self.end(.failure(CancellationError()))
            }
        }
    }

    private func begin() {
        guard activeRequest != nil else { return }
        switch client.authorizationStatus {
        case .notDetermined: break
        case .denied, .restricted: end(.failure(Capabilities.Failure("Location is not allowed")))
        default:
            guard !requestedLocation else { return }
            requestedLocation = true
            client.requestLocation()
        }
    }

    private func cleanup() {
        requestedLocation = false
        client.cancelLocation()
        client.attach(nil)
        kept = nil
    }

    private func end(_ result: Result<CLLocation, Error>) {
        guard let pending = activeRequest else { return }
        activeRequest = nil
        cleanup()
        pending.answer.resume(with: result)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { begin() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations places: [CLLocation]) { if let last = places.last { end(.success(last)) } }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { end(.failure(error)) }
}
