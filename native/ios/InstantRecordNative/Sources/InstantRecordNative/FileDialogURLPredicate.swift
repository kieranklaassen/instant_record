import Foundation

/// URL enablement predicate construction and style plan resolution for
/// `file-dialog-url-enabled`.
extension FileDialogModifiers {
    struct FileDialogURLEnabledSpec: Equatable, Sendable {
        let extensions: [String]
        let prefixes: [String]
        let contains: [String]
        let allowDirectories: Bool

        // Capture-free key paths on Sendable Foundation types (`URL`, `Bool`,
        // `String`). In Swift 5 mode with `-strict-concurrency=complete`,
        // SE-0418 (`InferSendableFromCaptures`) is disabled so key path
        // literals are not inferred as `Sendable`. `Sendable` is a `@_marker`
        // protocol with no runtime witness table, so these capture-free key
        // paths have identical layout to `any KeyPath<URL, T> & Sendable`.
        #if hasFeature(InferSendableFromCaptures)
        private nonisolated static let urlHasDirectoryPathKeyPath: any KeyPath<URL, Bool> & Sendable = \URL.hasDirectoryPath
        private nonisolated static let urlPathExtensionKeyPath: any KeyPath<URL, String> & Sendable = \URL.pathExtension
        private nonisolated static let urlLastPathComponentKeyPath: any KeyPath<URL, String> & Sendable = \URL.lastPathComponent
        #else
        private nonisolated static let urlHasDirectoryPathKeyPath = unsafeBitCast(
            \URL.hasDirectoryPath,
            to: (any KeyPath<URL, Bool> & Sendable).self
        )
        private nonisolated static let urlPathExtensionKeyPath = unsafeBitCast(
            \URL.pathExtension,
            to: (any KeyPath<URL, String> & Sendable).self
        )
        private nonisolated static let urlLastPathComponentKeyPath = unsafeBitCast(
            \URL.lastPathComponent,
            to: (any KeyPath<URL, String> & Sendable).self
        )
        #endif

        /// Builds an XPC-codable `Foundation.Predicate<URL>` using only
        /// standard Foundation predicate expressions.
        nonisolated func predicate() -> Predicate<URL> {
            let exactExtensions = FileDialogModifiers.asciiCaseVariants(for: self.extensions)
            let prefixes = self.prefixes
            let contains = self.contains
            let allowDirectories = self.allowDirectories
            let skipExt = exactExtensions.isEmpty
            let skipPrefix = prefixes.isEmpty
            let skipContains = contains.isEmpty
            let hasFileRules = !(skipExt && skipPrefix && skipContains)

            return Predicate<URL> { url in
                let urlArg = PredicateExpressions.build_Arg(url)
                let isDirectory = PredicateExpressions.build_KeyPath(
                    root: urlArg,
                    keyPath: Self.urlHasDirectoryPathKeyPath
                )
                let pathExtension = PredicateExpressions.build_KeyPath(
                    root: urlArg,
                    keyPath: Self.urlPathExtensionKeyPath
                )
                let lastPathComponent = PredicateExpressions.build_KeyPath(
                    root: urlArg,
                    keyPath: Self.urlLastPathComponentKeyPath
                )
                let matchesExt = PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Arg(skipExt),
                    rhs: PredicateExpressions.build_contains(
                        PredicateExpressions.build_Arg(exactExtensions),
                        pathExtension
                    )
                )
                let matchesPrefix = PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Arg(skipPrefix),
                    rhs: PredicateExpressions.build_contains(
                        PredicateExpressions.build_Arg(prefixes),
                        where: { prefix in
                            PredicateExpressions.build_starts(
                                lastPathComponent,
                                with: PredicateExpressions.build_Arg(prefix)
                            )
                        }
                    )
                )
                let matchesContains = PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Arg(skipContains),
                    rhs: PredicateExpressions.build_contains(
                        PredicateExpressions.build_Arg(contains),
                        where: { part in
                            PredicateExpressions.build_localizedStandardContains(
                                lastPathComponent,
                                PredicateExpressions.build_Arg(part)
                            )
                        }
                    )
                )
                let matchesFileRules = PredicateExpressions.build_Conjunction(
                    lhs: PredicateExpressions.build_Conjunction(
                        lhs: PredicateExpressions.build_Conjunction(
                            lhs: PredicateExpressions.build_Arg(hasFileRules),
                            rhs: matchesExt
                        ),
                        rhs: matchesPrefix
                    ),
                    rhs: matchesContains
                )
                return PredicateExpressions.build_Conditional(
                    isDirectory,
                    PredicateExpressions.build_Arg(allowDirectories),
                    matchesFileRules
                )
            }
        }
    }

    /// Resolves the winning `file-dialog-url-enabled` entry on a node so at
    /// most one `.fileDialogURLEnabled` attaches per node (last valid wins).
    struct FileDialogURLEnabledStylePlan: Equatable, Sendable {
        let spec: FileDialogURLEnabledSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileDialogURLEnabledStylePlan? {
            resolveLastValid(named: "file-dialog-url-enabled", in: list, parse: fileDialogURLEnabledSpec)
                .map { FileDialogURLEnabledStylePlan(spec: $0.spec, anchorIndex: $0.anchorIndex) }
        }
    }

    /// Precomputes exact, locale-independent ASCII case variants for validated
    /// extension tokens: all `2^k` combinations when `k <= 5` ASCII letters,
    /// and `[lower, upper, capitalized]` for longer tokens.
    nonisolated static func asciiCaseVariants(for extensions: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for token in extensions {
            let lowerBytes: [UInt8] = token.utf8.map { b in
                (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
            }
            var letterIndices: [Int] = []
            for (index, byte) in lowerBytes.enumerated() where byte >= 0x61 && byte <= 0x7A {
                letterIndices.append(index)
            }
            if letterIndices.count <= 5 {
                let total = 1 << letterIndices.count
                for mask in 0..<total {
                    var bytes = lowerBytes
                    for (bit, pos) in letterIndices.enumerated() where (mask & (1 << bit)) != 0 {
                        bytes[pos] -= 32
                    }
                    let variant = String(decoding: bytes, as: UTF8.self)
                    if seen.insert(variant).inserted {
                        result.append(variant)
                    }
                }
            } else {
                let lower = String(decoding: lowerBytes, as: UTF8.self)
                let upperBytes = lowerBytes.map { ($0 >= 0x61 && $0 <= 0x7A) ? ($0 - 32) : $0 }
                let upper = String(decoding: upperBytes, as: UTF8.self)
                var capBytes = lowerBytes
                if let firstLetter = letterIndices.first {
                    capBytes[firstLetter] -= 32
                }
                let capitalized = String(decoding: capBytes, as: UTF8.self)
                for variant in [lower, upper, capitalized] where seen.insert(variant).inserted {
                    result.append(variant)
                }
            }
        }
        return result
    }
}
