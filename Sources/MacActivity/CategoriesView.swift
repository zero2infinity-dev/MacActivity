import SwiftUI

/// Window for editing the categories and what goes into them.
struct CategoriesView: View {
    @EnvironmentObject private var tracker: Tracker
    @ObservedObject private var store = CategoryStore.shared
    @ViewState private var apps: [AppUsage] = []
    @ViewState private var deleting: ActivityCategory?
    @ViewState private var confirmReset = false

    var body: some View {
        Form {
            Section {
                ForEach($store.set.categories) { $category in
                    HStack(spacing: 8) {
                        ColorMenu(name: category.name, selection: $category.color)
                        TextField("Name", text: $category.name).labelsHidden()
                        RemoveButton(name: category.name) { deleting = category }
                    }
                }
                Button("Add Category") { store.set.addCategory() }
            } header: {
                Text("Categories")
            }

            Section {
                ForEach($store.set.rules) { $rule in
                    HStack(spacing: 8) {
                        Picker("Match", selection: $rule.match) {
                            Text("Website").tag(CategoryRule.Match.site)
                            Text("Title contains").tag(CategoryRule.Match.title)
                        }
                        .labelsHidden()
                        .fixedSize()
                        TextField("Text", text: $rule.text, prompt: Text(rule.match == .site ? "example.com" : "Text")).labelsHidden()
                        if rule.match == .title {
                            Picker("Applies to", selection: $rule.scope) {
                                Text("Any app").tag(CategoryRule.anyApp)
                                Text("Web browsers").tag(CategoryRule.browsers)
                                Divider()
                                ForEach(apps) { Text($0.app).tag(key($0)) }
                                if isUnknown(rule.scope) { Text(rule.scope).tag(rule.scope) }
                            }
                            .labelsHidden()
                            .frame(width: 150, alignment: .trailing)
                        }
                        Picker("Category", selection: $rule.category) { categoryOptions }
                            .labelsHidden()
                            .frame(width: 150, alignment: .trailing)
                        RemoveButton(name: "rule \(rule.text)") { store.set.rules.removeAll { $0.id == rule.id } }
                    }
                }
                Button("Add Rule") {
                    store.set.rules.append(.site("", category: store.set.categories.first?.id ?? ""))
                }
                .disabled(store.set.categories.isEmpty)
            } header: {
                Text("Rules")
            } footer: {
                caption("Matching websites (including their subdomains) and windows go into the rule's category instead of their app's. If several rules match, the first one counts.")
            }

            Section {
                ForEach(apps) { app in
                    HStack(spacing: 8) {
                        AppIcon(bundleID: app.bundleID, size: 20)
                        Text(app.app).lineLimit(1)
                        Spacer()
                        Picker("Category for \(app.app)", selection: assignment(key(app))) {
                            Text("Automatic (\(store.set.labels[store.set.automatic(for: key(app))] ?? ""))").tag(String?.none)
                            Divider()
                            ForEach(store.set.categories) { Text(store.set.labels[$0.id] ?? "").tag(Optional($0.id)) }
                            Divider()
                            Text(CategorySet.noneName).tag(Optional(CategorySet.none))
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            } header: {
                Text("Apps")
            } footer: {
                caption("Most used first. Changes also apply to activity already recorded.")
            }

            Section {
                Button("Restore Defaults…", role: .destructive) { confirmReset = true }
                    .disabled(store.set == .standard)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 620, idealWidth: 660, minHeight: 400, idealHeight: 700)
        .onAppear { apps = tracker.db.allApps() }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            presenting: deleting) { category in
            Button("Delete Category", role: .destructive) { store.set.remove(category.id) }
        } message: { _ in
            Text("Its rules are removed and its apps go back to automatic. Recorded activity is kept.")
        }
        .confirmationDialog("Restore the default categories?", isPresented: $confirmReset) {
            Button("Restore Defaults", role: .destructive) { store.set = .standard }
        } message: {
            Text("Your own categories, app choices and rules are removed. Recorded activity is kept.")
        }
    }

    private var categoryOptions: some View {
        ForEach(store.set.categories) { Text(store.set.labels[$0.id] ?? "").tag($0.id) }
    }

    private func key(_ app: AppUsage) -> String { CategorySet.key(bundleID: app.bundleID, app: app.app) }

    /// A rule for an app whose activity has since been deleted.
    private func isUnknown(_ scope: String) -> Bool {
        scope != CategoryRule.anyApp && scope != CategoryRule.browsers && !apps.contains { key($0) == scope }
    }

    private func assignment(_ key: String) -> Binding<String?> {
        Binding { store.set.apps[key] } set: { store.set.apps[key] = $0 }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

private struct ColorMenu: View {
    static let names = ["Blue", "Orange", "Green", "Pink", "Purple", "Teal", "Yellow", "Red", "Indigo", "Mint", "Brown"]
    let name: String
    @Binding var selection: Int
    @ViewState private var picking = false

    var body: some View {
        Button { picking = true } label: { swatch(selection) }
            .buttonStyle(.plain)
            .help("Change colour")
            .accessibilityLabel("Colour of \(name)")
            .popover(isPresented: $picking, arrowEdge: .bottom) {
                HStack(spacing: 8) {
                    ForEach(Report.palette.indices, id: \.self) { i in
                        Button {
                            selection = i
                            picking = false
                        } label: {
                            swatch(i).overlay(Circle().inset(by: -3).strokeBorder(Color.primary, lineWidth: i == selection ? 1.5 : 0))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.names[i])
                    }
                }
                .padding(12)
            }
    }

    private func swatch(_ i: Int) -> some View {
        Circle().fill(Report.palette.indices.contains(i) ? Report.palette[i] : Report.otherColor)
            .frame(width: 16, height: 16)
            .contentShape(Circle())
    }
}

private struct RemoveButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Remove")
        .accessibilityLabel("Remove \(name)")
    }
}
