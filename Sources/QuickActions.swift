import AppKit
import UniformTypeIdentifiers

/// Puts photos on a pasteboard as files. Finder pastes copies of them, and apps that take pictures paste the picture.
@MainActor
enum PhotoPasteboard {
    /// Hands out the bytes of one photo when an app asks for the picture itself. Nothing is read at copy time.
    private final class Bytes: NSObject, NSPasteboardItemDataProvider {
        let photo: URL

        init(_ photo: URL) { self.photo = photo }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            guard let data = try? Data(contentsOf: photo, options: .mappedIfSafe) else { return }
            item.setData(data, forType: type)
        }

        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
            MainActor.assumeIsolated { PhotoPasteboard.providers.removeAll { $0 === self } }
        }
    }

    private static var providers: [Bytes] = []

    static func write(_ photos: [URL], to pasteboard: NSPasteboard = .general) {
        guard !photos.isEmpty else { return }
        pasteboard.clearContents()
        providers.removeAll()
        let items = photos.map { photo in
            let item = NSPasteboardItem()
            item.setString(photo.absoluteString, forType: .fileURL)
            // One photo is also offered as a picture in its own format. A selection goes as files only,
            // which is what an app pasting several pictures reads.
            if photos.count == 1, let type = UTType(filenameExtension: photo.pathExtension), type.conforms(to: .image) {
                let bytes = Bytes(photo)
                providers.append(bytes)
                item.setDataProvider(bytes, forTypes: [NSPasteboard.PasteboardType(type.identifier)])
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}

/// The apps that can open a photo, for the Open With menu.
@MainActor
enum PhotoOpenWith {
    /// The default app first, then the others by name. This app is left out.
    static func applications(for photo: URL) -> [URL] {
        let workspace = NSWorkspace.shared
        let own = Bundle.main.bundleURL.standardizedFileURL
        let preferred = workspace.urlForApplication(toOpen: photo)?.standardizedFileURL
        var seen: Set<URL> = [own]
        var apps: [URL] = []
        if let preferred, seen.insert(preferred).inserted { apps.append(preferred) }
        let others = workspace.urlsForApplications(toOpen: photo)
            .map(\.standardizedFileURL)
            .filter { seen.insert($0).inserted }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        return apps + others
    }

    static func name(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    /// The submenu of the context menu. It asks the system for the apps when it opens, not on every right-click.
    static func menu(for photos: [URL]) -> NSMenu { LazyMenu(photos) }

    private final class LazyMenu: NSMenu, NSMenuDelegate {
        private let photos: [URL]
        private var filled = false

        init(_ photos: [URL]) {
            self.photos = photos
            super.init(title: "Open With")
            autoenablesItems = false
            delegate = self
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard !filled else { return }
            filled = true
            PhotoOpenWith.fill(menu, for: photos)
        }
    }

    /// The default app is first and set apart.
    static func fill(_ menu: NSMenu, for photos: [URL]) {
        guard let first = photos.first else { return }
        let apps = applications(for: first)
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: first)?.standardizedFileURL
        for app in apps {
            let item = OpenWithItem(name(app) + (app == preferred ? " (default)" : ""), app: app, photos: photos)
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
            if app == preferred, apps.count > 1 { menu.addItem(.separator()) }
        }
        if apps.isEmpty {
            let none = NSMenuItem(title: "No Other Apps", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
    }

    private final class OpenWithItem: NSMenuItem {
        private let app: URL
        private let photos: [URL]

        init(_ title: String, app: URL, photos: [URL]) {
            self.app = app
            self.photos = photos
            super.init(title: title, action: #selector(open), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        @objc private func open() {
            NSWorkspace.shared.open(photos, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// The Share item of the context menu. The picker lives as long as its menu item.
@MainActor
enum PhotoSharing {
    private static var picker: NSSharingServicePicker?

    static func menuItem(for photos: [URL]) -> NSMenuItem {
        let picker = NSSharingServicePicker(items: photos)
        self.picker = picker
        return picker.standardShareMenuItem
    }
}
