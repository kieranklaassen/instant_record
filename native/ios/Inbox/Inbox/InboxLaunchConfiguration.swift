import Foundation

struct InboxLaunchConfiguration: Equatable, Sendable {
    static let defaultServer = "http://localhost:3000"
    static let defaultMember = "maya"
    static let defaultInbox = "support"

    let server: String
    let member: String
    let inbox: String
    let token: String

    static func resolve(
        defaults: UserDefaults = .standard,
        persistentDomainName: String? = nil,
        normalize: (String?) -> String?
    ) -> InboxLaunchConfiguration {
        let resolvedDomainName = (persistentDomainName
            ?? (defaults === UserDefaults.standard ? Bundle.main.bundleIdentifier : nil))
            .flatMap { $0.isEmpty ? nil : $0 }
        let persisted = resolvedDomainName.map { defaults.persistentDomain(forName: $0) ?? [:] }
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let fallback = normalize(defaultServer) ?? defaultServer

        func persistedObject(forKey key: String) -> Any? {
            if let persisted { return persisted[key] }
            if arguments[key] != nil { return nil }
            return defaults.object(forKey: key)
        }

        func persistedString(forKey key: String) -> String? {
            persistedObject(forKey: key) as? String
        }

        let storedServerObject = persistedObject(forKey: "server")
        let storedServerString = storedServerObject as? String
        let storedNormalizedServer = normalize(storedServerString)
        let storedMember = persistedString(forKey: "member")
        let storedInbox = persistedString(forKey: "inbox")
        let storedToken = persistedString(forKey: "token")

        let fallbackConfig = InboxLaunchConfiguration(
            server: fallback,
            member: storedMember ?? defaultMember,
            inbox: storedInbox ?? defaultInbox,
            token: ""
        )

        let resolvedServer: String
        let clearStoredToken: Bool

        if let rawGivenServer = arguments["server"] {
            guard let givenNormalized = normalize(rawGivenServer as? String) else {
                return fallbackConfig
            }

            let serverShadowed = persisted == nil
            let previousServer = storedServerObject == nil ? fallback : storedNormalizedServer
            defaults.set(givenNormalized, forKey: "server")
            resolvedServer = givenNormalized
            clearStoredToken = serverShadowed || previousServer != givenNormalized
        } else if storedServerObject != nil {
            guard let storedNormalizedServer else {
                defaults.set(fallback, forKey: "server")
                defaults.removeObject(forKey: "token")
                return fallbackConfig
            }
            if storedServerString != storedNormalizedServer {
                defaults.set(storedNormalizedServer, forKey: "server")
            }
            resolvedServer = storedNormalizedServer
            clearStoredToken = false
        } else {
            resolvedServer = fallback
            clearStoredToken = false
        }

        let member = persistLaunchString("member", from: arguments, into: defaults) ?? storedMember ?? defaultMember
        let inbox = persistLaunchString("inbox", from: arguments, into: defaults) ?? storedInbox ?? defaultInbox
        let token: String
        if let givenToken = persistLaunchString("token", from: arguments, into: defaults) {
            token = givenToken
        } else if clearStoredToken {
            defaults.removeObject(forKey: "token")
            token = ""
        } else {
            token = storedToken ?? ""
        }

        return InboxLaunchConfiguration(server: resolvedServer, member: member, inbox: inbox, token: token)
    }

    private static func persistLaunchString(
        _ key: String,
        from arguments: [String: Any],
        into defaults: UserDefaults
    ) -> String? {
        guard let value = arguments[key] as? String else { return nil }
        defaults.set(value, forKey: key)
        return value
    }
}
