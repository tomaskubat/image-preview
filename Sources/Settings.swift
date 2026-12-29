import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Formats Image Preview opens, listed as one row of the Settings window.
struct FormatGroup: Identifiable, Equatable {
    let name: String
    let detail: String
    /// Uniform type identifiers, in the order the app declares them.
    let types: [String]

    var id: String { name }

    private static let common: [(name: String, detail: String, types: Set<String>)] = [
        ("JPEG", ".jpg, .jpeg", ["public.jpeg"]),
        ("PNG", ".png", ["public.png"]),
        ("HEIC", ".heic, .heif", ["public.heic", "public.heics", "public.heif"]),
        ("GIF", ".gif", ["com.compuserve.gif"]),
        ("TIFF", ".tif, .tiff", ["public.tiff"]),
        ("WebP", ".webp", ["org.webmproject.webp"]),
        ("AVIF", ".avif", ["public.avif", "public.avis"]),
    ]

    /// The types the app declares in its Info.plist. Launch Services offers the app for exactly these.
    static var declared: [String] {
        let documents = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        return documents.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
    }

    /// Sorts the declared types into rows. Each type lands in exactly one row, and a row without types is left out.
    static func groups(of declared: [String]) -> [FormatGroup] {
        var rest = declared
        var groups: [FormatGroup] = []
        for format in common {
            let types = rest.filter(format.types.contains)
            rest.removeAll(where: format.types.contains)
            if !types.isEmpty { groups.append(FormatGroup(name: format.name, detail: format.detail, types: types)) }
        }
        let raw = rest.filter { $0.hasSuffix("raw-image") }
        rest.removeAll { $0.hasSuffix("raw-image") }
        if !raw.isEmpty {
            groups.append(FormatGroup(
                name: "Camera RAW", detail: "\(raw.count) formats such as .dng, .cr3, .nef and .arw", types: raw
            ))
        }
        if !rest.isEmpty {
            groups.append(FormatGroup(
                name: "Other formats", detail: "\(rest.count) formats such as .psd, .bmp, .jp2 and .exr", types: rest
            ))
        }
        return groups
    }
}

/// What the Settings window asks Launch Services. Tests replace it, so they never change a default app.
struct DefaultAppSystem: @unchecked Sendable {
    /// The app that opens files of a type when they are double-clicked in Finder.
    var handler: (String) -> URL?
    /// Every app that offers to open a type.
    var handlers: (String) -> [URL]
    var setDefault: (URL, String) async throws -> Void
    var appID: (URL) -> String?
    var appName: (URL) -> String

    static let live = DefaultAppSystem(
        handler: { type in UTType(type).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } },
        handlers: { type in UTType(type).map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? [] },
        setDefault: { app, type in
            guard let type = UTType(type) else { throw CocoaError(.featureUnsupported) }
            try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
        },
        appID: { Bundle(url: $0)?.bundleIdentifier },
        appName: { app in
            let name = FileManager.default.displayName(atPath: app.path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
    )
}

/// An app offered in a row's menu.
struct AppChoice: Identifiable, Equatable {
    /// The bundle identifier. macOS remembers a default app by it, not by the app's location.
    let id: String
    let name: String
    let url: URL
    /// How many of the row's types the app opens.
    let opens: Int
}

/// The default apps of one row, as macOS reports them.
struct GroupDefaults: Identifiable, Equatable {
    let group: FormatGroup
    /// Apps that open at least one type of the row. Those that open the most come first.
    let choices: [AppChoice]
    /// The bundle identifier of the default app, when every type of the row has the same one.
    let current: String?
    /// How the types are split between default apps, when they differ.
    let shares: [AppChoice]
    /// The default app of each type macOS knows.
    let defaults: [String: String]
    /// The apps that open each type, by bundle identifier.
    let openers: [String: [String: URL]]
    /// How many of the row's types this macOS knows. An older system may lack a newer format.
    let known: Int

    var id: String { group.id }
}

struct DefaultAppChange: Equatable {
    /// Types whose default app macOS did not change.
    var failed: [String] = []
    /// The user declined when macOS asked for consent.
    var cancelled = false
}

enum DefaultApps {
    typealias Own = (id: String, url: URL)

    static var own: Own { (Bundle.main.bundleIdentifier ?? "", Bundle.main.bundleURL) }

    static func read(_ groups: [FormatGroup], system: DefaultAppSystem, own: Own) -> [GroupDefaults] {
        var ids: [URL: String?] = [:]
        func id(of app: URL) -> String? {
            if let known = ids[app] { return known }
            let id = app.standardizedFileURL == own.url.standardizedFileURL ? own.id : system.appID(app)
            ids[app] = id
            return id
        }
        return groups.map { group in
            var defaults: [String: String] = [:]
            var openers: [String: [String: URL]] = [:]
            var first: [String: URL] = [:]
            var counts: [String: Int] = [:]
            for type in group.types {
                var apps: [String: URL] = [:]
                // The system lists its preferred copy of an app first. Later copies of the same app are skipped.
                for app in system.handlers(type) {
                    guard let id = id(of: app), apps[id] == nil else { continue }
                    apps[id] = id == own.id ? own.url : app
                }
                if let app = system.handler(type), let id = id(of: app) {
                    defaults[type] = id
                    if apps[id] == nil { apps[id] = id == own.id ? own.url : app }
                }
                for (id, app) in apps {
                    counts[id, default: 0] += 1
                    if first[id] == nil { first[id] = app }
                }
                openers[type] = apps
            }
            func choice(_ id: String, opens: Int) -> AppChoice? {
                first[id].map { AppChoice(id: id, name: system.appName($0), url: $0, opens: opens) }
            }
            func ordered(_ choices: [AppChoice]) -> [AppChoice] {
                choices.sorted {
                    $0.opens != $1.opens ? $0.opens > $1.opens : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
            let used = Set(defaults.values)
            let known = openers.values.filter { !$0.isEmpty }.count
            let shared = used.count == 1 && defaults.count == known
            let shares = used.count > 1
                ? ordered(used.compactMap { id in choice(id, opens: defaults.values.filter { $0 == id }.count) })
                : []
            return GroupDefaults(
                group: group, choices: ordered(counts.compactMap { choice($0.key, opens: $0.value) }),
                current: shared ? used.first : nil, shares: shares, defaults: defaults, openers: openers, known: known
            )
        }
    }

    /// Makes an app the default for every type of the row it opens. The other types keep their app.
    static func set(_ app: String, for state: GroupDefaults, system: DefaultAppSystem) async -> DefaultAppChange {
        var change = DefaultAppChange()
        for type in state.group.types {
            guard let url = state.openers[type]?[app], state.defaults[type] != app else { continue }
            do {
                try await system.setDefault(url, type)
                if system.handler(type).flatMap(system.appID) != app { change.failed.append(type) }
            } catch let error as CocoaError where error.code == .userCancelled {
                // One refusal answers for the rest of the row. Asking again for each type would be thirty questions.
                change.cancelled = true
                break
            } catch {
                change.failed.append(type)
            }
        }
        return change
    }
}

@MainActor
@Observable
final class SystemIntegration {
    private(set) var rows: [GroupDefaults] = []
    private(set) var working = false
    var failure: String?

    let own: DefaultApps.Own
    private let groups: [FormatGroup]
    private let system: DefaultAppSystem

    init(
        groups: [FormatGroup] = FormatGroup.groups(of: FormatGroup.declared), system: DefaultAppSystem = .live,
        own: DefaultApps.Own = DefaultApps.own
    ) {
        self.groups = groups
        self.system = system
        self.own = own
    }

    /// Whether this app is already the default for everything it opens.
    var ownsAll: Bool { !rows.isEmpty && rows.allSatisfy { $0.current == own.id } }

    func refresh() async {
        let (groups, system, own) = (groups, system, own)
        rows = await Task.detached { DefaultApps.read(groups, system: system, own: own) }.value
    }

    func choose(_ app: String, for row: GroupDefaults) async {
        await change([row], to: app)
    }

    func useForAll() async {
        await change(rows, to: own.id)
    }

    private func change(_ rows: [GroupDefaults], to app: String) async {
        guard !working else { return }
        working = true
        defer { working = false }
        var failed: [String] = []
        for row in rows {
            let change = await DefaultApps.set(app, for: row, system: system)
            failed += change.failed
            if change.cancelled { break }
        }
        await refresh()
        if !failed.isEmpty { failure = Self.message(for: failed) }
    }

    static func message(for failed: [String]) -> String {
        let names = failed.map { UTType($0)?.localizedDescription ?? $0 }
        let listed = names.prefix(4).joined(separator: ", ")
        let more = names.count > 4 ? " and \(names.count - 4) more" : ""
        return "macOS kept the current app for \(listed)\(more). You can change it in Finder with Get Info > Open with > Change All."
    }
}

struct SettingsWindow: View {
    var body: some View {
        TabView {
            Tab("System integration", systemImage: "arrow.up.forward.app") {
                SystemIntegrationPane()
            }
        }
        .frame(width: 560, height: 690)
    }
}

struct SystemIntegrationPane: View {
    @State private var model = SystemIntegration()

    var body: some View {
        Form {
            Section {
                ForEach(model.rows) { row in
                    LabeledContent {
                        Picker(row.group.name, selection: selection(of: row)) {
                            if row.current == nil {
                                Text(row.choices.isEmpty ? "No App" : "Multiple Apps").tag("")
                                Divider()
                            }
                            ForEach(row.choices) { app in
                                Label {
                                    Text(app.opens == row.known ? app.name : "\(app.name) (\(app.opens) of \(row.known))")
                                } icon: {
                                    Image(nsImage: Self.icon(of: app.url))
                                }
                                .tag(app.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 230, alignment: .trailing)
                        .disabled(model.working || row.choices.isEmpty)
                    } label: {
                        Text(row.group.name)
                        Text(Self.detail(of: row))
                    }
                }
            } header: {
                Text("Default app for opening")
            } footer: {
                Text(footer)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent {
                    Button("Use for All Formats") { Task { await model.useForAll() } }
                        .disabled(model.working || model.ownsAll || model.rows.isEmpty)
                } label: {
                    Text(ownName)
                    Text(model.ownsAll ? "Already opens every format in the list." : "Opens every format in the list.")
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.refresh() }
        // The default app can change in Finder while this window is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .alert("Default App Not Changed", isPresented: Binding(
            get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.failure ?? "")
        }
    }

    private var ownName: String { DefaultAppSystem.live.appName(model.own.url) }

    private var footer: String {
        let general = "macOS opens a photo with the default app of its format when you double-click it in Finder."
        let path = model.own.url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard !path.hasPrefix("/Applications/"), !path.hasPrefix(home + "/Applications/") else { return general }
        return general + " This copy of \(ownName) is not in the Applications folder. macOS remembers the app and not"
            + " its location, so photos may open in another copy."
    }

    private func selection(of row: GroupDefaults) -> Binding<String> {
        Binding(
            get: { row.current ?? "" },
            set: { app in if !app.isEmpty, app != row.current { Task { await model.choose(app, for: row) } } }
        )
    }

    private static func detail(of row: GroupDefaults) -> String {
        guard !row.shares.isEmpty else { return row.group.detail }
        return row.shares.map { "\($0.name) opens \($0.opens)" }.joined(separator: ", ")
    }

    private static func icon(of app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
