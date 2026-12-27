import Foundation

enum Fmt {
    /// The interface's language, not the Mac's region: "3.63 GHz" in English, "3,63 GHz" in French.
    /// Without a localized bundle (the swiftc checks), English.
    static let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    private static let gigabyte = 1024.0 * 1024.0 * 1024.0

    /// `0.123` → "12%"; `scale` 18: `0.5` → "900%" (summed over the cores).
    static func percent(_ fraction: Double, scale: Int = 1) -> String {
        let value = (fraction * 100 * Double(max(scale, 1))).rounded()
        let number = value < 1000 ? "\(Int(value))" : rpm(value)
        return String(localized: "\(number)%", comment: "A percentage")
    }

    /// Percent of one core, already in points: `123.4` → "123.4%"
    static func corePercent(_ value: Double) -> String {
        let number = String(format: "%.1f", locale: locale, value)
        return String(localized: "\(number)%", comment: "A percentage")
    }

    static func bytes(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / gigabyte
        if gigabytes >= 1 {
            return gigabytesLabel(String(format: "%.1f", locale: locale, gigabytes))
        }
        return megabytesLabel(String(format: "%.0f", locale: locale, gigabytes * 1024))
    }

    /// Disk capacities in decimal units, as Finder shows them: "245 GB", "1.2 TB"
    static func storage(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1e9
        if gigabytes >= 1000 {
            let number = String(format: "%.1f", locale: locale, gigabytes / 1000)
            return String(localized: "\(number) TB", comment: "Terabytes")
        }
        if gigabytes >= 1 {
            return gigabytesLabel(String(format: "%.0f", locale: locale, gigabytes))
        }
        return megabytesLabel(String(format: "%.0f", locale: locale, gigabytes * 1000))
    }

    /// Installed RAM: "16 GB"
    static func wholeGigabytes(_ bytes: UInt64) -> String {
        gigabytesLabel("\(Int((Double(bytes) / gigabyte).rounded()))")
    }

    private static func gigabytesLabel(_ number: String) -> String {
        String(localized: "\(number) GB", comment: "Gigabytes")
    }

    private static func megabytesLabel(_ number: String) -> String {
        String(localized: "\(number) MB", comment: "Megabytes")
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        let (days, hours, mins) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        if days > 0 { return String(localized: "\(days)d \(hours)h", comment: "Days and hours") }
        if hours > 0 { return String(localized: "\(hours)h \(mins)m", comment: "Hours and minutes") }
        return String(localized: "\(mins) min", comment: "Minutes")
    }

    /// Time observed throttled: "45 s", then as `uptime`: "12 min", "1h 5m"
    static func observedDuration(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return String(localized: "\(Int(max(seconds, 0))) s", comment: "Seconds") }
        return uptime(seconds)
    }

    static func temperature(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return String(localized: "Unavailable") }
        return "\(Int(celsius.rounded())) °C"
    }

    /// Made once: the panel formats several numbers on every reading.
    /// Never changed after its setup, so it can be read from several threads.
    private static let decimal: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    /// Fan speed: "2,317" (revolutions per minute, unit shown apart)
    static func rpm(_ value: Double) -> String {
        decimal.string(from: NSNumber(value: value.rounded())) ?? "\(Int(value.rounded()))"
    }

    static func frequency(_ megahertz: Double?) -> String {
        guard let megahertz, megahertz.isFinite, megahertz > 0 else { return "—" }
        return String(format: "%.2f GHz", locale: locale, megahertz / 1000)
    }

    /// Frequency against its maximum, unit said once: "3.63 / 4.61 GHz"
    static func frequency(_ megahertz: Double?, of maximum: Double) -> String {
        guard let megahertz, megahertz.isFinite, megahertz > 0 else { return frequency(nil) }
        return String(format: "%.2f / %.2f GHz", locale: locale, megahertz / 1000, maximum / 1000)
    }

    /// Signed storage change: "+1.2 GB", "−420 MB", "0 MB"
    static func signedStorageDelta(_ bytes: Int64) -> String {
        if bytes == 0 { return megabytesLabel("0") }
        let sign = bytes > 0 ? "+" : "−"
        let absGB = Double(bytes.magnitude) / 1e9
        if absGB >= 1000 {
            let number = String(format: "%.2f", locale: locale, absGB / 1000)
            return sign + String(localized: "\(number) TB", comment: "Terabytes")
        }
        if absGB >= 1 {
            let number = String(format: "%.1f", locale: locale, absGB)
            return sign + gigabytesLabel(number)
        }
        let number = String(format: "%.0f", locale: locale, absGB * 1000)
        return sign + megabytesLabel(number)
    }

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("Hm")
        return f
    }()

    private static let timeWithSecondsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("Hms")
        return f
    }()

    private static let weekdayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("E Hm")
        return f
    }()

    private static let dayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("d MMM Hm")
        return f
    }()

    static func historyAxisTime(_ timestamp: TimeInterval, range: HistoryRange) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        switch range {
        case .fifteenMinutes, .oneHour, .sixHours, .twentyFourHours:
            return shortTimeFormatter.string(from: date)
        case .sevenDays:
            return weekdayTimeFormatter.string(from: date)
        }
    }

    static func historyTooltipTime(_ timestamp: TimeInterval, range: HistoryRange) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        switch range {
        case .fifteenMinutes, .oneHour:
            return timeWithSecondsFormatter.string(from: date)
        case .sixHours, .twentyFourHours:
            return shortTimeFormatter.string(from: date)
        case .sevenDays:
            return dayTimeFormatter.string(from: date)
        }
    }
}
