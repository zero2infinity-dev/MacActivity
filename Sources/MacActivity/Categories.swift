import AppKit
import os
import SwiftUI

struct ActivityCategory: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    /// Index into `Report.palette`.
    var color: Int
}

/// Puts windows whose title contains `text` into a category, whatever the app's own category is.
struct TitleRule: Codable, Identifiable, Equatable {
    static let anyApp = "*"
    static let browsers = "browsers"

    var id = UUID()
    var text: String
    /// `anyApp`, `browsers` or an app key.
    var scope: String
    var category: String
}

/// The user's categories, and what belongs in them.
struct CategorySet: Codable, Equatable {
    /// Stands for "no category", both in reports and as an app's assignment.
    static let none = ""
    static let noneName = "Uncategorised"

    var categories: [ActivityCategory]
    /// App key → category. Apps not listed here get their automatic category.
    var apps: [String: String] = [:]
    /// The first match wins.
    var rules: [TitleRule]

    static let standard = CategorySet(
        categories: [
            ActivityCategory(id: "development", name: "Development", color: 0),
            ActivityCategory(id: "browsing", name: "Browsing", color: 1),
            ActivityCategory(id: "productivity", name: "Productivity", color: 2),
            ActivityCategory(id: "communication", name: "Communication", color: 4),
            ActivityCategory(id: "design", name: "Design", color: 6),
            ActivityCategory(id: "entertainment", name: "Entertainment", color: 7),
            ActivityCategory(id: "utilities", name: "Utilities", color: 5),
        ],
        rules: [
            TitleRule(text: "GitHub", scope: TitleRule.browsers, category: "development"),
            TitleRule(text: "Gmail", scope: TitleRule.browsers, category: "communication"),
            TitleRule(text: "WhatsApp", scope: TitleRule.browsers, category: "communication"),
            TitleRule(text: "YouTube", scope: TitleRule.browsers, category: "entertainment"),
            TitleRule(text: "Netflix", scope: TitleRule.browsers, category: "entertainment"),
        ]
    )

    /// Apps are told apart by bundle identifier; the few without one, by name.
    static func key(bundleID: String, app: String) -> String { bundleID.isEmpty ? app : bundleID }

    func category(app: String, bundleID: String, title: String) -> String {
        let key = Self.key(bundleID: bundleID, app: app)
        if !title.isEmpty {
            for rule in rules where !rule.text.isEmpty && exists(rule.category) {
                let applies = rule.scope == TitleRule.anyApp || rule.scope == key
                    || rule.scope == TitleRule.browsers && AutomaticCategory.browsers.contains(key)
                if applies, title.range(of: rule.text, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    return rule.category
                }
            }
        }
        if let chosen = apps[key] { return exists(chosen) ? chosen : Self.none }
        return automatic(for: key)
    }

    func automatic(for key: String) -> String {
        let id = AutomaticCategory.category(for: key)
        return exists(id) ? id : Self.none
    }

    /// Names by category, made unique because charts identify their series by name.
    var labels: [String: String] {
        var labels = [Self.none: Self.noneName]
        var used: Set = [Self.noneName]
        for c in categories {
            let trimmed = c.name.trimmingCharacters(in: .whitespaces)
            let name = trimmed.isEmpty ? "Untitled" : trimmed
            var label = name, n = 2
            while !used.insert(label).inserted {
                label = "\(name) \(n)"
                n += 1
            }
            labels[c.id] = label
        }
        return labels
    }

    func color(of id: String) -> Color {
        guard let c = categories.first(where: { $0.id == id }), Report.palette.indices.contains(c.color) else { return Report.otherColor }
        return Report.palette[c.color]
    }

    /// Whether both sort all activity the same way, so differ at most in names and colours.
    func classifiesLike(_ other: CategorySet) -> Bool {
        apps == other.apps && rules == other.rules && Set(categories.map(\.id)) == Set(other.categories.map(\.id))
    }

    mutating func remove(_ id: String) {
        categories.removeAll { $0.id == id }
        rules.removeAll { $0.category == id }
        apps = apps.filter { $0.value != id }
    }

    mutating func addCategory() {
        let used = Set(categories.map(\.color))
        let color = Report.palette.indices.first { !used.contains($0) } ?? categories.count % Report.palette.count
        categories.append(ActivityCategory(id: UUID().uuidString, name: "New Category", color: color))
    }

    private func exists(_ id: String) -> Bool { categories.contains { $0.id == id } }
}

@MainActor
final class CategoryStore: ObservableObject {
    static let shared = CategoryStore()

    private let defaults: UserDefaults

    @Published var set: CategorySet {
        didSet { defaults.set(try? JSONEncoder().encode(set), forKey: "categories") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        set = defaults.data(forKey: "categories").flatMap { try? JSONDecoder().decode(CategorySet.self, from: $0) } ?? .standard
    }
}

/// The standard category an app gets until the user picks one: from a short list of
/// well-known apps, else from the App Store category the app itself declares.
enum AutomaticCategory {
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
        "com.google.Chrome.canary", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "org.mozilla.firefox", "company.thebrowser.Browser", "company.thebrowser.dia", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "com.duckduckgo.macos.browser", "com.kagi.kagimacOS",
    ]

    private static let known: [String: String] = [
        "com.apple.Terminal": "development", "com.googlecode.iterm2": "development", "com.apple.dt.Xcode": "development",
        "com.apple.iphonesimulator": "development", "com.apple.ScriptEditor2": "development",
        "com.microsoft.VSCode": "development", "com.todesktop.230313mzl4w4u92": "development",
        "com.anthropic.claudefordesktop": "development", "com.electron.dockerdesktop": "development",
        "com.docker.docker": "development", "org.jkiss.dbeaver.core.product": "development",
        "com.sublimetext.4": "development", "com.mitchellh.ghostty": "development", "dev.warp.Warp-Stable": "development",
        "com.github.GitHubClient": "development",
        "com.apple.mail": "communication", "com.apple.MobileSMS": "communication", "com.apple.FaceTime": "communication",
        "com.tinyspeck.slackmacgap": "communication", "com.microsoft.teams2": "communication",
        "com.microsoft.Outlook": "communication", "us.zoom.xos": "communication", "com.hnc.Discord": "communication",
        "net.whatsapp.WhatsApp": "communication", "ru.keepcoder.Telegram": "communication",
        "org.whispersystems.signal-desktop": "communication",
        "com.apple.iCal": "productivity", "com.apple.Notes": "productivity", "com.apple.reminders": "productivity",
        "com.apple.TextEdit": "productivity", "com.apple.Preview": "productivity", "com.apple.freeform": "productivity",
        "com.apple.iWork.Pages": "productivity", "com.apple.iWork.Numbers": "productivity",
        "com.apple.iWork.Keynote": "productivity", "com.apple.Pages": "productivity", "com.apple.Numbers": "productivity",
        "com.apple.Keynote": "productivity", "com.microsoft.Word": "productivity", "com.microsoft.Excel": "productivity",
        "com.microsoft.Powerpoint": "productivity", "md.obsidian": "productivity", "notion.id": "productivity",
        "com.bardsoftware.ganttproject": "productivity",
        "com.figma.Desktop": "design", "com.apple.Photos": "design",
        "com.apple.iMovieApp": "design", "com.apple.FinalCut": "design",
        "com.spotify.client": "entertainment", "com.apple.Music": "entertainment", "com.apple.TV": "entertainment",
        "com.apple.podcasts": "entertainment", "com.apple.iBooksX": "entertainment",
        "com.apple.QuickTimePlayerX": "entertainment", "com.colliderli.iina": "entertainment", "org.videolan.vlc": "entertainment",
        "com.apple.finder": "utilities", "com.raspberrypi.rpi-imager": "utilities", "local.macactivity.MacActivity": "utilities",
    ]

    private static let declared: [String: String] = [
        "developer-tools": "development",
        "productivity": "productivity", "business": "productivity", "finance": "productivity",
        "education": "productivity", "reference": "productivity",
        "social-networking": "communication",
        "graphics-design": "design", "photography": "design",
        "video": "entertainment", "music": "entertainment", "entertainment": "entertainment",
        "games": "entertainment", "sports": "entertainment",
        "news": "browsing",
        "utilities": "utilities",
    ]

    /// Finding an app on disk is slow enough to do only once. Reports are built off the main thread.
    private static let cache = OSAllocatedUnfairLock(initialState: [String: String]())

    static func category(for key: String) -> String {
        if browsers.contains(key) { return "browsing" }
        if let id = known[key] { return id }
        if let cached = cache.withLock({ $0[key] }) { return cached }
        let id = declaredCategory(of: key) ?? (key.hasPrefix("com.apple.") ? "utilities" : CategorySet.none)
        cache.withLock { $0[key] = id }
        return id
    }

    private static func declaredCategory(of bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let type = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String else { return nil }
        let name = type.replacingOccurrences(of: "public.app-category.", with: "")
        return name.hasSuffix("-games") ? "entertainment" : declared[name]
    }
}
