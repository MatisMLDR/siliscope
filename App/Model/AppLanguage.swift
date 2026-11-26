import AppKit

/// The interface language: the Mac's, or English or French for Siliscope alone. The choice is saved in
/// Siliscope's own `AppleLanguages`, which macOS reads at launch, so it takes effect after a relaunch.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case french = "fr"

    var id: Self { self }

    private static let key = "AppleLanguages"

    /// Only Siliscope's own domain counts: the global domain holds the Mac's language list.
    static var current: AppLanguage {
        guard let domain = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: domain)?[key] as? [String],
              let first = languages.first else { return .system }
        return allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }

    /// "English" and "Français" stay in their own language, so they can be found from either one.
    var label: String {
        switch self {
        case .system: String(localized: "Same as macOS")
        case .english: "English"
        case .french: "Français"
        }
    }

    /// Saves the choice, then starts Siliscope again once this instance has quit.
    @MainActor
    func applyAndRelaunch() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else {
            UserDefaults.standard.set([rawValue], forKey: Self.key)
        }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$2\"",
                              "sh", "\(getpid())", Bundle.main.bundlePath]
        do {
            try relaunch.run()
        } catch {
            return
        }
        NSApp.terminate(nil)
    }
}
