import Foundation

/// A form of a page the library drew (instant_record_write_status), which its
/// own router has no route for: the gem's engine is not compiled.
struct WriteForm: Equatable, Sendable {
    let action: WriteAction
    let type: String
    let id: String
    let mutation: String
    let overrides: [String: String]
    let returnTo: String

    init?(path: String, mount: String, body: String) {
        let normalizedMount = LocalPages.normalizeMount(mount)
        let prefix = normalizedMount + "/sync_notices/writes/"
        guard path.hasPrefix(prefix), let action = WriteAction(rawValue: String(path.dropFirst(prefix.count))) else { return nil }
        var fields: [String: String] = [:]
        var overrides: [String: String] = [:]
        for item in HTTPText.decodeFormBody(body) {
            if item.name.hasPrefix("overrides["), item.name.hasSuffix("]") {
                let key = String(item.name.dropFirst("overrides[".count).dropLast())
                if !key.isEmpty { overrides[key] = item.value }
            } else {
                fields[item.name] = item.value
            }
        }
        guard let type = fields["record_type"], !type.isEmpty, let id = fields["record_id"], !id.isEmpty else { return nil }
        self.action = action
        self.type = type
        self.id = id
        mutation = fields["mutation_id"] ?? ""
        self.overrides = overrides
        returnTo = Self.safeReturnTo(fields["return_to"] ?? "/")
    }

    private static func safeReturnTo(_ back: String) -> String {
        guard back.hasPrefix("/"), !back.hasPrefix("//"), !back.contains("\\"),
              !back.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 || (0x80...0x9F).contains($0.value) || CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return "/"
        }
        return back
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func escapeCSSString(_ text: String) -> String {
        var out = "\""
        out.reserveCapacity(text.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\0": out += "\\fffd "
            case _ where scalar.value <= 0x1F || scalar.value == 0x7F:
                out += "\\" + String(scalar.value, radix: 16) + " "
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// What the page shows when the write could not be changed. HTML, which is
    /// all Turbo takes for a form's answer.
    func failure(_ problem: String) -> String {
        "<!doctype html><title>Not changed</title><p role=\"alert\">\(Self.escapeHTML(problem))</p><p><a href=\"\(Self.escapeHTML(returnTo))\">Back</a></p>"
    }

    /// The same for Turbo, beside the form, which keeps what was typed.
    func failureStream(_ problem: String) -> String {
        let form = "[data-write-type=\(Self.escapeCSSString(type))][data-write-id=\(Self.escapeCSSString(id))] form[data-write-action=\(Self.escapeCSSString(action.rawValue))]"
        return "<turbo-stream action=\"remove\" targets=\"\(Self.escapeHTML(form)) [data-write-failure]\"></turbo-stream>"
            + "<turbo-stream action=\"prepend\" targets=\"\(Self.escapeHTML(form))\"><template><p role=\"alert\" data-write-failure>\(Self.escapeHTML(problem))</p></template></turbo-stream>"
    }

    /// A page of the library's that shows a write still to be answered.
    static func shown(in page: String) -> Bool {
        page.contains("data-write-state=\"waiting\"") || page.contains("data-write-state=\"held\"")
    }
}
