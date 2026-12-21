import Foundation

extension HTTPText {
    static func parseSetCookie(_ header: String, now: Date = Date()) -> (name: String, value: String, expired: Bool)? {
        let parts = header.split(separator: ";", omittingEmptySubsequences: false)
        guard let pair = parts.first?.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false), pair.count == 2 else { return nil }
        let name = trimASCIIWhitespace(pair[0])
        let value = trimASCIIWhitespace(pair[1])
        guard isValidCookieName(name), isValidCookieValue(value) else { return nil }
        var maxAgeExpired: Bool?
        var expiresDate: Date?
        for attribute in parts.dropFirst() {
            let field = attribute.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard field.count == 2 else { continue }
            let attrName = trimASCIIWhitespace(field[0]).lowercased()
            let attrValue = trimASCIIWhitespace(field[1])
            if attrName == "max-age" {
                if let expired = parseCookieMaxAge(attrValue) {
                    maxAgeExpired = expired
                }
            } else if attrName == "expires" {
                if let date = parseHTTPDate(attrValue) {
                    expiresDate = date
                }
            }
        }
        let expired: Bool
        if let maxAgeExpired {
            expired = maxAgeExpired
        } else if let expiresDate {
            expired = expiresDate <= now
        } else {
            expired = false
        }
        return (name: name, value: value, expired: expired)
    }

    private static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static let httpWeekdays: Set<String> = [
        "mon", "tue", "wed", "thu", "fri", "sat", "sun",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    private static let httpMonths: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    private static func trimASCIIWhitespace(_ raw: Substring) -> String {
        var scalars = raw.unicodeScalars[...]
        while let first = scalars.first, first.value == 0x20 || first.value == 0x09 { scalars = scalars.dropFirst() }
        while let last = scalars.last, last.value == 0x20 || last.value == 0x09 { scalars = scalars.dropLast() }
        return String(scalars)
    }

    private static func isValidCookieName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return !name.unicodeScalars.contains { scalar in
            let value = scalar.value
            if value <= 0x20 || value == 0x7F || scalar == "=" || scalar == ";" { return true }
            return value >= 0x80 && CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }

    private static func isValidCookieValue(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { isAllowedHeaderScalar($0, allowTab: false) }
    }

    private static func parseCookieMaxAge(_ raw: String) -> Bool? {
        guard !raw.isEmpty else { return nil }
        let negative = raw.first == "-"
        let digits = negative ? raw.dropFirst() : raw[...]
        guard !digits.isEmpty, digits.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
            return nil
        }
        if negative { return true }
        return digits.unicodeScalars.allSatisfy { $0.value == 0x30 }
    }

    private static func parseHTTPDate(_ raw: String) -> Date? {
        let trimmed = trimASCIIWhitespace(raw[...])
        guard !trimmed.isEmpty else { return nil }

        let day: Int
        let month: Int
        let year: Int
        let timeString: Substring

        if let comma = trimmed.firstIndex(of: ",") {
            let weekday = trimASCIIWhitespace(trimmed[..<comma]).lowercased()
            guard httpWeekdays.contains(weekday) else { return nil }
            let rest = trimmed[trimmed.index(after: comma)...].split(whereSeparator: { $0 == " " || $0 == "\t" })
            let dayPart: Substring
            let monthPart: Substring
            let yearPart: Substring
            let zonePart: Substring
            if rest.count == 5 {
                (dayPart, monthPart, yearPart, timeString, zonePart) = (rest[0], rest[1], rest[2], rest[3], rest[4])
            } else if rest.count == 3 {
                let dateParts = rest[0].split(separator: "-", omittingEmptySubsequences: false)
                guard dateParts.count == 3 else { return nil }
                (dayPart, monthPart, yearPart, timeString, zonePart) = (dateParts[0], dateParts[1], dateParts[2], rest[1], rest[2])
            } else {
                return nil
            }
            let zone = zonePart.uppercased()
            guard zone == "GMT" || zone == "UTC" else { return nil }
            guard let parsedDay = parseASCIIDigits(dayPart, minLength: 1, maxLength: 2),
                  let parsedMonth = httpMonths[monthPart.lowercased()],
                  let parsedYear = parseHTTPYear(yearPart) else { return nil }
            (day, month, year) = (parsedDay, parsedMonth, parsedYear)
        } else {
            let fields = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 5 else { return nil }
            guard httpWeekdays.contains(fields[0].lowercased()),
                  let parsedMonth = httpMonths[fields[1].lowercased()],
                  let parsedDay = parseASCIIDigits(fields[2], minLength: 1, maxLength: 2),
                  let parsedYear = parseASCIIDigits(fields[4], minLength: 4, maxLength: 4) else { return nil }
            (day, month, year, timeString) = (parsedDay, parsedMonth, parsedYear, fields[3])
        }

        let hms = timeString.split(separator: ":", omittingEmptySubsequences: false)
        guard hms.count == 3,
              let hour = parseASCIIDigits(hms[0], minLength: 2, maxLength: 2),
              let minute = parseASCIIDigits(hms[1], minLength: 2, maxLength: 2),
              let second = parseASCIIDigits(hms[2], minLength: 2, maxLength: 2),
              year >= 1601,
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...59).contains(second) else { return nil }

        var components = DateComponents()
        components.calendar = utcGregorian
        components.timeZone = utcGregorian.timeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard components.isValidDate else { return nil }
        return components.date
    }

    private static func parseASCIIDigits(_ raw: Substring, minLength: Int, maxLength: Int) -> Int? {
        let scalars = raw.unicodeScalars
        guard scalars.count >= minLength, scalars.count <= maxLength else { return nil }
        var value = 0
        for scalar in scalars {
            guard scalar.value >= 0x30, scalar.value <= 0x39 else { return nil }
            value = value * 10 + Int(scalar.value - 0x30)
        }
        return value
    }

    private static func parseHTTPYear(_ raw: Substring) -> Int? {
        let count = raw.unicodeScalars.count
        if count == 4 {
            return parseASCIIDigits(raw, minLength: 4, maxLength: 4)
        }
        if count == 2, let twoDigit = parseASCIIDigits(raw, minLength: 2, maxLength: 2) {
            return twoDigit >= 70 ? 1900 + twoDigit : 2000 + twoDigit
        }
        return nil
    }
}
