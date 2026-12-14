import Foundation

/// Spec parsers and token/path validation helpers for `FileDialogModifiers`.
extension FileDialogModifiers {
    nonisolated static func isTrimmedSingleLine(_ raw: String) -> Bool {
        !raw.isEmpty
            && !FocusScopeAndClipboardModifiers.containsNewline(raw)
            && raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw
    }

    private nonisolated static func parseDollarLocal(_ raw: String) -> String? {
        guard raw.hasPrefix("$") else { return nil }
        let local = String(raw.dropFirst())
        guard !local.isEmpty, !local.contains(where: \.isWhitespace) else { return nil }
        return local
    }

    nonisolated static func isSafePathComponent(_ name: String) -> Bool {
        guard name != ".", name != ".." else { return false }
        return isValidFilenameFragment(name)
    }

    private nonisolated static func isValidExtensionToken(_ token: String) -> Bool {
        guard let first = token.unicodeScalars.first, isASCIIAlphaNum(first) else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            isASCIIAlphaNum(scalar) || scalar == "_" || scalar == "-" || scalar == "+"
        }
    }

    private nonisolated static func isASCIIAlphaNum(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    private nonisolated static func isValidFilenameFragment(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        for scalar in token.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || scalar == "/" || scalar == "\\" || scalar == ":" {
                return false
            }
        }
        return !FocusScopeAndClipboardModifiers.containsNewline(token)
    }

    private nonisolated static func parseUniqueFilenameFragments(_ items: [Substring]) -> [String]? {
        var result: [String] = []
        var seen: Set<String> = []
        result.reserveCapacity(items.count)
        for item in items {
            let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidFilenameFragment(token), seen.insert(token).inserted else { return nil }
            result.append(token)
        }
        return result
    }

    /// Parses `"$<presented>; <types>; <action>"` or
    /// `"$<presented>; <types>; single|multiple; <action>"`.
    nonisolated static func fileImporterSpec(_ raw: String) -> FileImporterSpec? {
        guard isTrimmedSingleLine(raw) else { return nil }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 3 || segments.count == 4 else { return nil }

        guard let presented = parseDollarLocal(segments[0].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        let rawTypes = segments[1].split(separator: ",", omittingEmptySubsequences: false)
        guard !rawTypes.isEmpty else { return nil }
        var contentTypes: [FileContentType] = []
        var seenTypes: Set<FileContentType> = []
        contentTypes.reserveCapacity(rawTypes.count)
        for item in rawTypes {
            let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = FileContentType.parseImport(token),
                  seenTypes.insert(parsed).inserted else {
                return nil
            }
            contentTypes.append(parsed)
        }

        let allowsMultiple: Bool
        let actionRaw: Substring
        if segments.count == 4 {
            let mode = segments[2].trimmingCharacters(in: .whitespacesAndNewlines)
            switch mode {
            case "multiple": allowsMultiple = true
            case "single": allowsMultiple = false
            default: return nil
            }
            actionRaw = segments[3]
        } else {
            allowsMultiple = false
            actionRaw = segments[2]
        }

        let action = actionRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }

        return FileImporterSpec(
            presented: presented,
            contentTypes: contentTypes,
            allowsMultipleSelection: allowsMultiple,
            action: action
        )
    }

    /// Parses `"$<presented>; $<content>; <type>; <action>"` or
    /// `"$<presented>; $<content>; <type>; <filename>; <action>"`.
    nonisolated static func fileExporterSpec(_ raw: String) -> FileExporterSpec? {
        guard isTrimmedSingleLine(raw) else { return nil }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 4 || segments.count == 5 else { return nil }

        guard let presented = parseDollarLocal(segments[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let contentLocal = parseDollarLocal(segments[1].trimmingCharacters(in: .whitespacesAndNewlines)),
              let contentType = FileContentType.parseExport(segments[2].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        let defaultFilename: String?
        let actionRaw: Substring
        if segments.count == 5 {
            let filename = segments[3].trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafePathComponent(filename) else { return nil }
            defaultFilename = filename
            actionRaw = segments[4]
        } else {
            defaultFilename = nil
            actionRaw = segments[3]
        }

        let action = actionRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }

        return FileExporterSpec(
            presented: presented,
            contentLocal: contentLocal,
            contentType: contentType,
            defaultFilename: defaultFilename,
            action: action
        )
    }

    /// Parses `"$<presented>; <sandbox-path-or-$local>; <action>"`.
    nonisolated static func fileMoverSpec(_ raw: String) -> FileMoverSpec? {
        guard isTrimmedSingleLine(raw) else { return nil }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }

        guard let presented = parseDollarLocal(segments[0].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        let sourceRaw = segments[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let source: FileMoverSource
        if sourceRaw.hasPrefix("$") {
            guard let local = parseDollarLocal(sourceRaw) else { return nil }
            source = .local(local)
        } else {
            guard let sandboxPath = SandboxFilePath.parse(sourceRaw) else { return nil }
            source = .path(sandboxPath)
        }

        let action = segments[2].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }

        return FileMoverSpec(presented: presented, source: source, action: action)
    }

    /// Parses semicolon-separated URL filter clauses (`ext:`, `prefix:`,
    /// `contains:`, and `directories`).
    nonisolated static func fileDialogURLEnabledSpec(_ raw: String) -> FileDialogURLEnabledSpec? {
        guard isTrimmedSingleLine(raw) else { return nil }
        let clauses = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard !clauses.isEmpty else { return nil }

        var extensions: [String] = []
        var prefixes: [String] = []
        var contains: [String] = []
        var allowDirectories = false
        var seenClauses: Set<String> = []

        for clause in clauses {
            let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            if trimmed == "directories" {
                guard seenClauses.insert("directories").inserted else { return nil }
                allowDirectories = true
                continue
            }

            guard let colon = trimmed.firstIndex(of: ":") else { return nil }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, seenClauses.insert(key).inserted else { return nil }

            let items = body.split(separator: ",", omittingEmptySubsequences: false)
            guard !items.isEmpty else { return nil }

            switch key {
            case "ext":
                var seen: Set<String> = []
                for item in items {
                    let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isValidExtensionToken(token) else { return nil }
                    let lowered = token.lowercased()
                    guard seen.insert(lowered).inserted else { return nil }
                    extensions.append(lowered)
                }
            case "prefix":
                guard let parsed = parseUniqueFilenameFragments(items) else { return nil }
                prefixes.append(contentsOf: parsed)
            case "contains":
                guard let parsed = parseUniqueFilenameFragments(items) else { return nil }
                contains.append(contentsOf: parsed)
            default:
                return nil
            }
        }

        guard allowDirectories || !extensions.isEmpty || !prefixes.isEmpty || !contains.isEmpty else {
            return nil
        }

        return FileDialogURLEnabledSpec(
            extensions: extensions,
            prefixes: prefixes,
            contains: contains,
            allowDirectories: allowDirectories
        )
    }
}
