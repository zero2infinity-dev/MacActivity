import AppKit
import os
import SwiftUI

struct ActivityCategory: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    /// Index into `Report.palette`.
    var color: Int
}

/// Puts a website, or windows whose title contains some text, into a category, whatever the
/// app's own category is.
struct CategoryRule: Codable, Identifiable, Equatable {
    enum Match: String, Codable {
        case title
        case site
    }

    static let anyApp = "*"
    static let browsers = "browsers"

    var id = UUID()
    var match = Match.title
    /// Part of a title, or a website, which includes its subdomains.
    var text: String
    /// `anyApp`, `browsers` or an app key. Only for titles.
    var scope = anyApp
    var category: String

    static func site(_ site: String, category: String) -> CategoryRule {
        CategoryRule(match: .site, text: site, category: category)
    }
}

extension CategoryRule {
    /// Rules saved before websites were tracked have no `match`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        match = try c.decodeIfPresent(Match.self, forKey: .match) ?? .title
        text = try c.decode(String.self, forKey: .text)
        scope = try c.decode(String.self, forKey: .scope)
        category = try c.decode(String.self, forKey: .category)
    }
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
    var rules: [CategoryRule]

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
            .site("github.com", category: "development"),
            .site("localhost", category: "development"),
            CategoryRule(text: "GitHub", scope: CategoryRule.browsers, category: "development"),
            CategoryRule(text: "Gmail", scope: CategoryRule.browsers, category: "communication"),
            CategoryRule(text: "WhatsApp", scope: CategoryRule.browsers, category: "communication"),
            CategoryRule(text: "YouTube", scope: CategoryRule.browsers, category: "entertainment"),
            CategoryRule(text: "Netflix", scope: CategoryRule.browsers, category: "entertainment"),
        ]
    )

    /// Apps are told apart by bundle identifier; the few without one, by name.
    static func key(bundleID: String, app: String) -> String { bundleID.isEmpty ? app : bundleID }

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

    /// The category of the rule for exactly this website, if there is one.
    func assignment(ofSite site: String) -> String? {
        rules.first { $0.match == .site && $0.text == site }?.category
    }

    /// Goes before all other rules, so that it takes effect.
    mutating func assign(site: String, to category: String?) {
        rules.removeAll { $0.match == .site && $0.text == site }
        if let category { rules.insert(.site(site, category: category), at: 0) }
    }

    mutating func addCategory() {
        let used = Set(categories.map(\.color))
        let color = Report.palette.indices.first { !used.contains($0) } ?? categories.count % Report.palette.count
        categories.append(ActivityCategory(id: UUID().uuidString, name: "New Category", color: color))
    }

    private func exists(_ id: String) -> Bool { categories.contains { $0.id == id } }
}

/// Applies a `CategorySet`. Everything that doesn't depend on the window is worked out up front.
struct CategoryClassifier {
    private struct Rule {
        let category: String
        /// A website, or nil for a title rule.
        let site: [UInt8]?
        let title: TextMatcher
        let scope: String

        func matches(key: String, isBrowser: Bool, title: FoldedText, site: String) -> Bool {
            if let wanted = self.site {
                guard !site.isEmpty else { return false }
                // Without a port, the rule covers all of them.
                let shown = wanted.contains(UInt8(ascii: ":")) ? site.utf8[...] : site.utf8.prefix { $0 != UInt8(ascii: ":") }
                guard shown.count > wanted.count else { return shown.elementsEqual(wanted) }
                return shown.suffix(wanted.count).elementsEqual(wanted) && shown.dropLast(wanted.count).last == UInt8(ascii: ".")
            }
            guard scope == CategoryRule.anyApp || scope == key
                    || scope == CategoryRule.browsers && isBrowser else { return false }
            return self.title.matches(title)
        }
    }

    private let set: CategorySet
    private let ids: Set<String>
    private let rules: [Rule]

    init(_ set: CategorySet) {
        self.set = set
        let ids = Set(set.categories.map(\.id))
        self.ids = ids
        rules = set.rules.compactMap { rule in
            let text = rule.text.trimmingCharacters(in: .whitespaces)
            guard ids.contains(rule.category), !text.isEmpty else { return nil }
            var site: [UInt8]?
            if rule.match == .site {
                // People may well paste a whole address.
                let wanted = WebSite.site(of: text.contains("://") ? text : "https://" + text)
                guard !wanted.isEmpty else { return nil }
                site = Array(wanted.utf8)
            }
            return Rule(category: rule.category, site: site, title: TextMatcher(text), scope: rule.scope)
        }
    }

    /// The category a rule puts this window in, if any does.
    func ruled(key: String, title: String, site: String) -> String? {
        guard !rules.isEmpty else { return nil }
        let title = FoldedText(title), isBrowser = AutomaticCategory.browsers.contains(key)
        return rules.first { $0.matches(key: key, isBrowser: isBrowser, title: title, site: site) }?.category
    }

    /// The category of an app's windows that no rule applies to.
    func category(ofApp key: String) -> String {
        if let chosen = set.apps[key] { return ids.contains(chosen) ? chosen : CategorySet.none }
        return set.automatic(for: key)
    }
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
        "com.google.Chrome.dev", "com.google.Chrome.canary", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.operasoftware.Opera",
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
