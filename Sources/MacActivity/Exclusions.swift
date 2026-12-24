import AppKit
import SwiftUI

/// How much to record of an app or a private browser window.
enum TrackingRule: String, Codable, CaseIterable, Identifiable {
    case full
    case noTitle
    case ignore
    var id: Self { self }
}

/// Apps the user doesn't want tracked, or only without window titles.
@MainActor
final class Exclusions: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        let bundleID: String
        let name: String
        var rule: TrackingRule
        var id: String { bundleID }
    }

    static let shared = Exclusions()

    private let defaults: UserDefaults

    @Published var apps: [Entry] {
        didSet { defaults.set(try? JSONEncoder().encode(apps), forKey: "exclusions") }
    }
    @Published var privateWindows: TrackingRule {
        didSet { defaults.set(privateWindows.rawValue, forKey: "privateWindows") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        apps = defaults.data(forKey: "exclusions").flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        privateWindows = defaults.string(forKey: "privateWindows").flatMap(TrackingRule.init) ?? .ignore
    }

    func rule(for bundleID: String) -> TrackingRule {
        apps.first { $0.bundleID == bundleID }?.rule ?? .full
    }

    func add(bundleID: String, name: String) {
        guard !apps.contains(where: { $0.bundleID == bundleID }) else { return }
        apps.append(Entry(bundleID: bundleID, name: name, rule: .ignore))
        apps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
