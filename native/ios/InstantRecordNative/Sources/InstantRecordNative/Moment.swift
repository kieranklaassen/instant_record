import Foundation

/// A moment the app wrote as ISO 8601, in the phone's language and time zone:
/// the time when it is today, or else the day.
enum Moment {
    private final class FallbackParsers: @unchecked Sendable {
        private let lock = NSLock()
        private let fractional: ISO8601DateFormatter = {
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return parser
        }()
        private let whole = ISO8601DateFormatter()

        func date(from iso8601: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            return fractional.date(from: iso8601) ?? whole.date(from: iso8601)
        }
    }

    private final class Formatters: @unchecked Sendable {
        private let lock = NSLock()
        private var sameDay = Date.FormatStyle(date: .omitted, time: .shortened)
        private var otherDay = Date.FormatStyle().month(.abbreviated).day()
        private var locale: Locale?
        private var timeZone: TimeZone?
        private var calendarID: Calendar.Identifier?
        private var dayStart = Date.distantFuture
        private var dayEnd = Date.distantPast

        func format(_ date: Date, now: Date, calendar: Calendar) -> String {
            lock.lock()
            defer { lock.unlock() }

            let resolvedLocale = calendar.locale ?? Locale.current
            let resolvedTimeZone = calendar.timeZone
            let resolvedCalendarID = calendar.identifier
            if resolvedLocale != locale || resolvedTimeZone != timeZone || resolvedCalendarID != calendarID {
                locale = resolvedLocale
                timeZone = resolvedTimeZone
                calendarID = resolvedCalendarID
                sameDay = Date.FormatStyle(date: .omitted, time: .shortened, locale: resolvedLocale, calendar: calendar, timeZone: resolvedTimeZone)
                otherDay = Date.FormatStyle(locale: resolvedLocale, calendar: calendar, timeZone: resolvedTimeZone).month(.abbreviated).day()
                dayStart = .distantFuture
                dayEnd = .distantPast
            }

            let isSameDay: Bool
            if now >= dayStart, now < dayEnd {
                isSameDay = date >= dayStart && date < dayEnd
            } else if let interval = calendar.dateInterval(of: .day, for: now) {
                dayStart = interval.start
                dayEnd = interval.end
                isSameDay = date >= interval.start && date < interval.end
            } else {
                isSameDay = calendar.isDate(date, inSameDayAs: now)
            }

            return isSameDay ? sameDay.format(date) : otherDay.format(date)
        }
    }

    private static let fallback = FallbackParsers()
    private static let formatters = Formatters()

    static func date(_ iso8601: String) -> Date? {
        if let parsed = parseASCII(iso8601) { return parsed }
        return fallback.date(from: iso8601)
    }

    static func written(_ iso8601: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(iso8601) else { return iso8601 }
        return formatters.format(date, now: now, calendar: calendar)
    }

    private static func parseASCII(_ iso8601: String) -> Date? {
        var text = iso8601
        return text.withUTF8 { bytes in
            let count = bytes.count
            guard count >= 20,
                  bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
                  bytes[10] == UInt8(ascii: "T"),
                  bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":")
            else { return nil }

            guard let year = digits4(bytes, at: 0),
                  let month = digits2(bytes, at: 5),
                  let day = digits2(bytes, at: 8),
                  let hour = digits2(bytes, at: 11),
                  let minute = digits2(bytes, at: 14),
                  let second = digits2(bytes, at: 17)
            else { return nil }

            guard year >= 1600,
                  (1...12).contains(month),
                  day >= 1, day <= daysInMonth(year: year, month: month),
                  hour <= 23, minute <= 59, second <= 59
            else { return nil }

            var index = 19
            var milliseconds = 0
            if index < count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                var fractionDigits = 0
                while index < count {
                    let b = bytes[index]
                    guard b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") else { break }
                    let d = Int(b - UInt8(ascii: "0"))
                    if fractionDigits == 0 {
                        milliseconds = d * 100
                    } else if fractionDigits == 1 {
                        milliseconds += d * 10
                    } else if fractionDigits == 2 {
                        milliseconds += d
                    }
                    fractionDigits += 1
                    index += 1
                }
                guard fractionDigits >= 1 && fractionDigits <= 9 else { return nil }
            }

            guard index < count else { return nil }
            let tzByte = bytes[index]
            let offsetSeconds: Int
            if tzByte == UInt8(ascii: "Z") || tzByte == UInt8(ascii: "z") {
                guard index + 1 == count else { return nil }
                offsetSeconds = 0
            } else if tzByte == UInt8(ascii: "+") || tzByte == UInt8(ascii: "-") {
                guard index + 6 == count, bytes[index + 3] == UInt8(ascii: ":") else { return nil }
                guard let tzHour = digits2(bytes, at: index + 1),
                      let tzMinute = digits2(bytes, at: index + 4),
                      tzHour <= 23, tzMinute <= 59
                else { return nil }
                let magnitude = tzHour * 3600 + tzMinute * 60
                offsetSeconds = tzByte == UInt8(ascii: "+") ? magnitude : -magnitude
            } else {
                return nil
            }

            let y = month <= 2 ? year - 1 : year
            let era = y / 400
            let yoe = y - era * 400
            let m = month > 2 ? month - 3 : month + 9
            let doy = (153 * m + 2) / 5 + day - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = Int64(era * 146097 + doe - 719468)
            let wholeSeconds = days * 86400 + Int64(hour * 3600 + minute * 60 + second - offsetSeconds)
            return Date(timeIntervalSince1970: Double(wholeSeconds) + Double(milliseconds) / 1000.0)
        }
    }

    @inline(__always)
    private static func digits2(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int) -> Int? {
        let a = bytes[i], b = bytes[i + 1]
        guard a >= UInt8(ascii: "0"), a <= UInt8(ascii: "9"),
              b >= UInt8(ascii: "0"), b <= UInt8(ascii: "9") else { return nil }
        return Int(a - UInt8(ascii: "0")) * 10 + Int(b - UInt8(ascii: "0"))
    }

    @inline(__always)
    private static func digits4(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int) -> Int? {
        guard let hi = digits2(bytes, at: i), let lo = digits2(bytes, at: i + 2) else { return nil }
        return hi * 100 + lo
    }

    @inline(__always)
    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: 31
        case 4, 6, 9, 11: 30
        case 2: ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        default: 0
        }
    }
}
