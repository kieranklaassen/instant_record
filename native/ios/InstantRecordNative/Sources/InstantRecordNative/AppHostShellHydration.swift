import Foundation

extension AppHost {
    private enum ShellPromotion {
        case promoted
        case rolledBack
        case unavailable(String)
    }

    private static let sqliteHeader = Data("SQLite format 3\0".utf8)
    // What SQLite keeps beside a database file.
    private static let companions = ["-wal", "-shm", "-journal"]

    func hydrateFromShell(_ store: Store, fingerprint: String, syncEpoch: UInt64, then: @escaping @Sendable (Outcome) -> Void) {
        guard let encodedFingerprint = Self.queryValue(fingerprint) else {
            return run(store, allowShell: false, syncEpoch: syncEpoch, then: then)
        }
        let grantAddress = "\(store.endpoint)/shell?fingerprint=\(encodedFingerprint)"
        let grantRequest = "GET \(grantAddress)\n"
        // On the engine's thread: no shell, so the rows are asked for.
        let bootstrap: @Sendable () -> Void = {
            guard self.isCurrentSync(store: store, epoch: syncEpoch) else {
                return then(Outcome(stale: true))
            }
            self.run(store, allowShell: false, syncEpoch: syncEpoch, then: then)
        }
        let fallbackToBootstrap: @Sendable () -> Void = {
            if !self.thread.run(bootstrap) {
                then(Outcome(stale: true))
            }
        }
        network.async {
            // Whose shell it is follows from the account's headers.
            guard Origin.validatedEndpoint(store.endpoint) != nil,
                  HTTPHeader.isAddress(grantAddress)
            else {
                fallbackToBootstrap()
                return
            }
            let grantAnswer = Self.withHeaders(grantRequest, store.headers).map(self.exchange) ?? Transport.offline
            let grantReply = Reply(grantAnswer)
            if grantReply.status == 0 {
                let enqueued = self.thread.run {
                    guard self.isCurrentSync(store: store, epoch: syncEpoch) else {
                        return then(Outcome(stale: true))
                    }
                    then(Outcome(offline: true))
                }
                if !enqueued { then(Outcome(stale: true)) }
                return
            }
            guard grantReply.status == 200,
                  let grant = Self.object(grantReply.body),
                  let filePath = grant["path"] as? String,
                  Self.isValidShellGrantPath(filePath, endpoint: store.endpoint),
                  let cursor = grant["cursor"] as? Int,
                  cursor >= 0,
                  let downloadAddress = store.headers.isEmpty ? store.endpoint + filePath : Self.withHeaders(store.endpoint + filePath + "\n", store.headers),
                  let fetched = self.download(downloadAddress),
                  fetched.status == 200,
                  fetched.data.count >= Self.sqliteHeader.count,
                  fetched.data.prefix(Self.sqliteHeader.count) == Self.sqliteHeader
            else {
                fallbackToBootstrap()
                return
            }
            let expectedIdentity = grant["identity"] as? String ?? ""
            let staged = store.database + ".shell.\(UUID().uuidString).tmp"
            let stagedURL = URL(fileURLWithPath: staged)
            do {
                try FileManager.default.createDirectory(at: stagedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fetched.data.write(to: stagedURL, options: .atomic)
            } catch {
                Self.removeSQLiteFiles(atPath: staged)
                fallbackToBootstrap()
                return
            }
            let enqueued = self.thread.run {
                let giveUp = {
                    Self.removeSQLiteFiles(atPath: staged)
                    bootstrap()
                }
                guard self.isCurrentSync(store: store, epoch: syncEpoch), self.position()["bootstrap"] == "needed", self.pending() == 0 else { return giveUp() }
                // The file is about to be another.
                self.lender.letGo()
                guard self.engine.open(database: staged) else { return giveUp() }
                let state = self.position()
                let validCursor = state["bootstrap"] == "ready" && Int(state["cursor"] ?? "") == cursor
                let validIdentity = expectedIdentity.isEmpty || state["identity"] == expectedIdentity
                guard validCursor && validIdentity else {
                    if self.engine.open(database: store.database) {
                        self.clearRetainedStagedShell()
                        return giveUp()
                    }
                    let message = self.unavailableMessage(
                        context: "Could not reopen local database after rejecting shell",
                        engineError: self.engine.error()
                    )
                    self.enterUnavailable(message, retainingStagedShell: staged, then: then)
                    return
                }
                switch self.promoteShell(staged: staged, to: store.database) {
                case .promoted:
                    self.clearRetainedStagedShell()
                    self.draw(recordsChanged: false, epoch: syncEpoch)
                    self.widgetsChanged(epoch: syncEpoch)
                    DispatchQueue.main.async {
                        guard self.isCurrentSyncEpoch(syncEpoch) else { return }
                        MainActor.assumeIsolated { Code.clearCache() }
                        self.replaced?()
                    }
                    // Hydrated and drawn; schedule an immediate catch-up pass from the shell's cursor.
                    then(Outcome(ok: true, pending: self.pending(), outdated: true, nextRelease: self.nextRelease()))
                case .rolledBack:
                    self.clearRetainedStagedShell()
                    return bootstrap()
                case .unavailable(let message):
                    self.enterUnavailable(message, retainingStagedShell: staged, then: then)
                }
            }
            if !enqueued {
                Self.removeSQLiteFiles(atPath: staged)
                then(Outcome(stale: true))
            }
        }
    }

    static func isValidShellGrantPath(_ filePath: String, endpoint: String) -> Bool {
        guard let parsedEndpoint = Origin.validatedEndpoint(endpoint),
              HTTPHeader.isAddress(filePath),
              !filePath.contains("#")
        else { return false }

        let parts = filePath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = parts[0]
        guard pathPart == "/shell/file" || pathPart.hasPrefix("/shell/file/"),
              Origin.hasSafePathSegments(pathPart)
        else { return false }

        if parts.count == 2 {
            let queryPart = parts[1]
            guard !queryPart.contains("\\"),
                  Origin.decodeValidatedPercentEncoding(queryPart) != nil
            else { return false }
        }

        let address = endpoint + filePath
        guard let parsedDownload = Origin.validatedComponents(for: address, allowQuery: true),
              parsedDownload.components.percentEncodedPath == parsedEndpoint.components.percentEncodedPath + String(pathPart),
              parsedDownload.url.fragment == nil,
              parsedDownload.origin == parsedEndpoint.origin
        else { return false }

        return true
    }

    private func promoteShell(staged: String, to target: String) -> ShellPromotion {
        let fm = FileManager.default
        let backup = target + ".shell-backup.\(UUID().uuidString).tmp"
        let allSuffixes = [""] + Self.companions
        var backedUp: [String] = []
        var backupCompleted = false

        func undoRestored(_ restored: [String]) {
            for suffix in restored.reversed() {
                let source = target + suffix
                let destination = backup + suffix
                if fm.fileExists(atPath: source) {
                    try? fm.moveItem(atPath: source, toPath: destination)
                }
            }
        }

        func restoreBackup() -> Error? {
            if backupCompleted {
                do {
                    // Remove the copied target file and any newly created target companions
                    // before putting the original database and its companions back.
                    for suffix in allSuffixes {
                        let path = target + suffix
                        if fm.fileExists(atPath: path) {
                            try fm.removeItem(atPath: path)
                        }
                    }
                } catch {
                    return error
                }
            }
            var restored: [String] = []
            do {
                for suffix in backedUp {
                    try fm.moveItem(atPath: backup + suffix, toPath: target + suffix)
                    restored.append(suffix)
                }
                return nil
            } catch {
                undoRestored(restored)
                return error
            }
        }

        func rollback(primaryError: String) -> ShellPromotion {
            if let restoreError = restoreBackup() {
                return .unavailable(unavailableMessage(
                    context: "Could not restore local database after shell promotion failed",
                    detail: restoreError.localizedDescription,
                    engineError: primaryError
                ))
            }
            guard engine.open(database: target) else {
                return .unavailable(unavailableMessage(
                    context: "Could not reopen local database after shell promotion failed",
                    detail: primaryError,
                    engineError: engine.error()
                ))
            }
            Self.removeSQLiteFiles(atPath: staged)
            return .rolledBack
        }

        do {
            for suffix in allSuffixes {
                let source = target + suffix
                if fm.fileExists(atPath: source) {
                    try fm.moveItem(atPath: source, toPath: backup + suffix)
                    backedUp.append(suffix)
                }
            }
            backupCompleted = true
            // Copy rather than move so `staged` remains on disk if `engine.open(target)`
            // fails and `NativeDatabase.open` rescues back to the previously open path.
            try fm.copyItem(atPath: staged, toPath: target)
            #if DEBUG
            if backedUp.contains("") { DevelopmentEngine.carry(from: backup, to: target) }
            #endif
            guard engine.open(database: target) else {
                return rollback(primaryError: engine.error())
            }
            Self.removeSQLiteFiles(atPath: staged)
            if !backedUp.isEmpty { Self.removeSQLiteFiles(atPath: backup) }
            return .promoted
        } catch {
            return rollback(primaryError: error.localizedDescription)
        }
    }

    private func enterUnavailable(_ message: String, retainingStagedShell staged: String, then: @escaping @Sendable (Outcome) -> Void) {
        lender.letGo()
        if let previous = retainedStagedShell, previous != staged {
            Self.removeSQLiteFiles(atPath: previous)
        }
        retainedStagedShell = staged
        databaseState = .unavailable(message)
        let epochs = advanceStoreTransitionEpochs()
        DispatchQueue.main.async {
            guard self.isCurrentStoreEpoch(epochs.storeEpoch) else { return }
            self.stream.stop()
            self.fetchingFirst = false
            self.say(message)
            self.status.syncError = message
        }
        then(Outcome(ok: true, error: message, syncEpoch: epochs.syncEpoch))
    }

    func clearRetainedStagedShell() {
        guard let staged = retainedStagedShell else { return }
        retainedStagedShell = nil
        Self.removeSQLiteFiles(atPath: staged)
    }

    private func unavailableMessage(context: String, detail: String? = nil, engineError: String) -> String {
        let trimmedEngine = engineError.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEngine.isEmpty { return "\(context): \(trimmedEngine)" }
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedDetail.isEmpty { return "\(context): \(trimmedDetail)" }
        return "\(context)."
    }

    static func removeSQLiteFiles(atPath path: String) {
        let fm = FileManager.default
        for suffix in [""] + companions {
            try? fm.removeItem(atPath: path + suffix)
        }
    }
}
