import AppKit
import SwiftUI

#if !IMAGE_PREVIEW_TESTING
@main
#endif
struct ImagePreviewApp: App {
    @NSApplicationDelegateAdaptor(PhotoOpenDelegate.self) private var photoOpen
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = photoOpen.setInitialWindowAction(openWindow)
        WindowGroup("Image Preview", id: PhotoOpenDelegate.windowID) {
            BrowserWindow(photoOpen: photoOpen)
                .frame(minWidth: 720, minHeight: 450)
        }
        // PhotoOpenDelegate handles each Finder batch and chooses its browser window.
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1120, height: 740)
        .windowToolbarStyle(.unified)
        .commands { PhotoCommands() }
    }
}

@MainActor
final class PhotoOpenDelegate: NSObject, NSApplicationDelegate {
    static let windowID = "browser"

    private let targets = NSMapTable<NSWindow, PhotoOpenTarget>.weakToWeakObjects()
    private let openWork = BrowserWork(name: "Finder documents", concurrency: 1, qualityOfService: .userInitiated)
    private var validation: Task<Void, Never>?
    private var pendingPhotos: [URL] = []
    private var openWindow: OpenWindowAction?
    private var openingWindow = false

    func application(_ application: NSApplication, open urls: [URL]) {
        let previous = validation
        validation = Task { [weak self, openWork] in
            await previous?.value
            guard let photos = await openWork.run({ _ in openedPhotoURLs(urls) }), !photos.isEmpty else { return }
            self?.deliver(photos, in: application)
        }
    }

    private func deliver(_ photos: [URL], in application: NSApplication) {
        let candidates = [application.keyWindow, application.mainWindow].compactMap { $0 }
            + application.orderedWindows + application.windows.filter(\.isMiniaturized)
        for window in candidates {
            guard let target = targets.object(forKey: window) else { continue }
            target.photos.append(contentsOf: photos)
            if window.isMiniaturized { window.deminiaturize(nil) }
            if window.attachedSheet == nil { window.makeKeyAndOrderFront(nil) }
            else { window.orderFront(nil) }
            return
        }

        // On launch SwiftUI creates the first window. After all windows close, open one on demand.
        pendingPhotos.append(contentsOf: photos)
        openBrowserIfNeeded()
    }

    func setInitialWindowAction(_ action: OpenWindowAction) {
        guard openWindow == nil else { return }
        openWindow = action
        openBrowserIfNeeded()
    }

    private func openBrowserIfNeeded() {
        guard !pendingPhotos.isEmpty else { return }
        if !openingWindow, let openWindow {
            openingWindow = true
            openWindow(id: Self.windowID)
        }
    }

    func attach(_ target: PhotoOpenTarget, to window: NSWindow, openWindow: OpenWindowAction) {
        targets.setObject(target, forKey: window)
        self.openWindow = openWindow
        openingWindow = false
        target.photos.append(contentsOf: pendingPhotos)
        pendingPhotos.removeAll()
    }

    func detach(_ window: NSWindow) { targets.removeObject(forKey: window) }
}

@Observable @MainActor
final class PhotoOpenTarget {
    var photos: [URL] = []
}

private struct PhotoOpenWindowBridge: NSViewRepresentable {
    let delegate: PhotoOpenDelegate
    let target: PhotoOpenTarget
    @Environment(\.openWindow) private var openWindow

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(delegate: delegate, target: target, openWindow: openWindow)
    }

    func updateNSView(_ view: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        private let delegate: PhotoOpenDelegate
        private let target: PhotoOpenTarget
        private let openWindow: OpenWindowAction
        private weak var registeredWindow: NSWindow?

        init(delegate: PhotoOpenDelegate, target: PhotoOpenTarget, openWindow: OpenWindowAction) {
            self.delegate = delegate
            self.target = target
            self.openWindow = openWindow
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let registeredWindow { delegate.detach(registeredWindow) }
            registeredWindow = window
            if let window { delegate.attach(target, to: window, openWindow: openWindow) }
        }
    }
}

struct BrowserWindow: View {
    private static let defaultSidebar: Double = 224
    private static let defaultPreview: Double = 248
    private static let dividerThickness: CGFloat = 9
    private static let gridPadding: CGFloat = 18
    private static let gridSpacing: CGFloat = 12

    var photoOpen: PhotoOpenDelegate? = nil
    @AppStorage("sidebarWidth") private var sidebarWidth = Self.defaultSidebar
    @AppStorage("previewHeight") private var previewHeight = Self.defaultPreview
    @Environment(\.displayScale) private var displayScale
    @FocusState private var keyboardFocus: Bool
    @State private var browser = Browser()
    @State private var openTarget = PhotoOpenTarget()
    @State private var thumbnailWidth = 162.0
    @State private var gridPosition = ScrollPosition()
    @State private var photoSheet: PhotoSheet?
    @State private var photoNotice: PhotoNotice?
    @State private var pendingExport: URL?
    @State private var confirmingLocation: (prompt: PhotoFilePrompt, name: String)?
    @State private var locationBusy = false
    @State private var loadingSlowly = false
    @State private var settledStatus = ""
    @State private var prefetched = PrefetchedRows()

    var body: some View {
        GeometryReader { geometry in
            let sidebarLimit = max(174, min(440, geometry.size.width - 360))
            let sidebar = clamped(sidebarWidth, from: 174, through: sidebarLimit)
            let previewLimit = max(168, min(460, geometry.size.height - 132))
            let preview = clamped(previewHeight, from: 168, through: previewLimit)
            let gridWidth = geometry.size.width - sidebar - Self.dividerThickness - 2 * Self.gridPadding
            let columnCount = max(1, Int((gridWidth + Self.gridSpacing) / (thumbnailWidth + Self.gridSpacing)))
            let cellWidth = (gridWidth - CGFloat(columnCount - 1) * Self.gridSpacing) / CGFloat(columnCount)
            let cellHeight = (cellWidth - 10) / 1.48 + 37
            let visibleRows = Int(geometry.size.height / (cellHeight + Self.gridSpacing)) + 1
            // Decode thumbnails no larger than the cell needs. They cost the same time but less memory.
            let thumbnailPixels = PhotoImages.thumbnailSizes.first { CGFloat($0) * 1.1 >= (cellWidth - 10) * displayScale }
                ?? PhotoImages.thumbnailSizes.last ?? 512

            ZStack {
                if let session = browser.session {
                    PhotoViewer(
                        session: session, revision: browser.photoRevision, move: browser.moveViewer, close: browser.closeViewer,
                        organizationControls: viewerOrganizationControls(session.current)
                    ) { url, request in
                        switch request {
                        case .display(let maxPixels):
                            await PhotoImages.shared.image(url, maxPixels: maxPixels, purpose: .viewer)
                        case .prefetch(let maxPixels):
                            await PhotoImages.shared.image(url, maxPixels: maxPixels, purpose: .prefetch)
                        case .original:
                            await PhotoImages.shared.image(url, maxPixels: nil, purpose: .viewer)
                        }
                    }
                } else {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            FolderTree(browser: browser) { browse($0) }
                                .frame(maxHeight: .infinity)
                            PaneDivider(vertical: false, size: preview, resetSize: Self.defaultPreview) {
                                previewHeight = clamped($0, from: 168, through: previewLimit)
                            }
                            .frame(height: Self.dividerThickness)
                            sidebarPreview.frame(height: preview)
                        }
                        .frame(width: sidebar)
                        .background(.regularMaterial)

                        PaneDivider(vertical: true, size: sidebar, resetSize: Self.defaultSidebar) {
                            sidebarWidth = clamped($0, from: 174, through: sidebarLimit)
                        }
                        .frame(width: Self.dividerThickness)

                        VStack(spacing: 0) {
                            photoGrid(
                                columnCount: columnCount, cellHeight: cellHeight, visibleRows: visibleRows,
                                thumbnailPixels: thumbnailPixels
                            )
                            pathBar
                            statusBar
                        }
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($keyboardFocus)
                    .onAppear { keyboardFocus = true }
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space]) {
                        handleGridKey($0, columnCount: columnCount)
                    }
                }
            }
        }
        .background {
            if let photoOpen { PhotoOpenWindowBridge(delegate: photoOpen, target: openTarget) }
        }
        .navigationTitle(browser.viewedPhoto?.lastPathComponent ?? browser.folder.map(browser.folderName) ?? "Image Preview")
        .onChange(of: openTarget.photos, initial: true) { _, _ in openRequestedPhotos() }
        .onChange(of: canPresentPhotoSheet) { _, _ in openRequestedPhotos() }
        .focusedSceneValue(\.editPhoto, EditPhotoCommand(enabled: canEditPhoto(currentPhoto)) { editPhoto(currentPhoto) })
        .sheet(item: $photoSheet, onDismiss: photoSheetDismissed) { sheet in
            switch sheet {
            case let .info(photo):
                VStack(spacing: 0) {
                    PhotoMetadataInspector(photo: photo, revision: browser.photoRevision)
                    HStack {
                        Spacer()
                        Button("Done") { photoSheet = nil }
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding([.horizontal, .bottom], 16)
                }
            case let .location(prompt):
                PhotoFileConfirmation(prompt: prompt, cancel: { photoSheet = nil }) { name in
                    confirmingLocation = (prompt, name)
                    photoSheet = nil
                }
            case let .edit(photo):
                PhotoEditor(url: photo) { pendingExport = $0 }
            }
        }
        .alert(photoNotice?.title ?? "Photo Action Failed", isPresented: Binding(
            get: { photoNotice != nil },
            set: { if !$0 { photoNotice = nil } }
        ), presenting: photoNotice) { notice in
            if case let .exported(copy) = notice {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
                Button("Done", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { notice in
            Text(notice.message)
        }
        .task(id: browser.loading) {
            // A folder that lists within a moment replaces the grid directly, without a spinner in between.
            guard browser.loading else {
                loadingSlowly = false
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { loadingSlowly = true }
        }
        .onChange(of: status, initial: true) { _, status in
            if !browser.loading { settledStatus = status }
        }
        .onDisappear { browser.saveState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            browser.saveState()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { notification in
            browser.updateVolumes(changed: notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            browser.updateVolumes(changed: notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)
        }
        .toolbar {
            if browser.session == nil {
                ToolbarItemGroup(placement: .navigation) {
                    toolbarButton("Back", "chevron.left", enabled: browser.canGoBack) { browser.historyStep(-1) }
                    toolbarButton("Forward", "chevron.right", enabled: browser.canGoForward) { browser.historyStep(1) }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Picker("Sort by Name", selection: Binding(
                            get: { browser.showingAscending }, set: { browser.setAscending($0) }
                        )) {
                            Text("Name A to Z").tag(true)
                            Text("Name Z to A").tag(false)
                        }
                    } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                    .help("Sort photos")
                    PhotoRatingFilterMenu(filter: Binding(get: { browser.ratingFilter }, set: browser.setRatingFilter))
                        .disabled(browser.folder == nil)
                    Menu {
                        Toggle("Show Hidden Files", isOn: Binding(
                            get: { browser.showHidden }, set: { browser.setShowHidden($0) }
                        ))
                        Button("Show Samples") { browser.openSamples() }
                    } label: { Label("Locations", systemImage: "ellipsis.circle") }
                    .help("Location options")
                    toolbarButton("Open Folder", "folder") { chooseFolder() }
                        .keyboardShortcut("o", modifiers: .command)
                    toolbarButton("Refresh", "arrow.clockwise", enabled: browser.folder != nil) { browser.refresh() }
                        .keyboardShortcut("r", modifiers: .command)
                    toolbarButton("View Photo", "arrow.up.left.and.arrow.down.right", enabled: browser.active != nil) { browser.show() }
                    editButton(browser.active)
                }
            }
        }
    }

    private func toolbarButton(_ name: String, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(name, systemImage: symbol) }
            .disabled(!enabled)
            .help(name)
            .accessibilityLabel(name)
    }

    private var sidebarPreview: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text("Preview").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let url = browser.active { photoActionButtons(url) }
            }
            if let url = browser.active {
                PhotoView(url: url, maxPixels: 960, showsErrorMessage: true, revision: browser.photoRevision)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(.rect(cornerRadius: 4))
                Text(url.lastPathComponent).lineLimit(1).font(.callout.weight(.medium))
                ratingControl(url)
            } else if browser.loading, !loadingSlowly {
                Color.clear
            } else {
                Text("No Photo Selected")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }

    private func photoGrid(columnCount: Int, cellHeight: CGFloat, visibleRows: Int, thumbnailPixels: Int) -> some View {
        Group {
            if browser.loading {
                if loadingSlowly {
                    ProgressView("Loading Photos")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            } else if let error = browser.folderError {
                ContentUnavailableView("Couldn’t Open Folder", systemImage: "folder.badge.questionmark", description: Text(error))
            } else if browser.ratingFilter != .all, !browser.hasRatingSnapshot {
                ProgressView("Loading Ratings")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if browser.ratingFilter != .all, let error = browser.ratingError {
                ContentUnavailableView {
                    Label("Ratings Unavailable", systemImage: "star.slash")
                } description: {
                    Text(error)
                } actions: {
                    Button("Clear Filter") { browser.setRatingFilter(.all) }
                }
            } else if browser.photos.isEmpty, browser.folderPhotoCount > 0 {
                ContentUnavailableView {
                    Label("No Matching Photos", systemImage: "line.3.horizontal.decrease")
                } description: {
                    Text(browser.ratingFilter.title)
                } actions: {
                    Button("Clear Filter") { browser.setRatingFilter(.all) }
                }
            } else if browser.photos.isEmpty {
                ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle", description: Text(browser.folder == nil ? "Choose a folder in the sidebar." : "This folder contains no photos."))
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: Self.gridSpacing), count: columnCount),
                        spacing: Self.gridSpacing
                    ) {
                        ForEach(browser.photos, id: \.self) { photo in
                            thumbnail(photo, cellHeight: cellHeight, pixels: thumbnailPixels)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(Self.gridPadding)
                }
                .scrollPosition($gridPosition)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, geometry.contentOffset.y + geometry.contentInsets.top)
                } action: { _, offset in
                    let rowHeight = cellHeight + Self.gridSpacing
                    let row = max(0, Int((offset - Self.gridPadding + Self.gridSpacing) / rowHeight))
                    let position = row * columnCount
                    if browser.photos.indices.contains(position) {
                        browser.recordScroll(first: browser.photos[position], offset: offset - CGFloat(row) * rowHeight)
                    }
                    prefetchThumbnails(around: row, visibleRows: visibleRows, columnCount: columnCount, pixels: thumbnailPixels)
                }
                // Applied in the same update as the new photos, so the grid never draws at the previous folder's offset.
                .onChange(of: browser.gridRestoreID, initial: true) {
                    guard let target = browser.gridRestore, let position = browser.position(of: target.first) else {
                        prefetchThumbnails(around: 0, visibleRows: visibleRows, columnCount: columnCount, pixels: thumbnailPixels)
                        return
                    }
                    let row = position / columnCount
                    prefetchThumbnails(around: row, visibleRows: visibleRows, columnCount: columnCount, pixels: thumbnailPixels)
                    let offset = CGFloat(row) * (cellHeight + Self.gridSpacing) + target.offset
                    if browser.gridRevealOnly {
                        if row == 0 { gridPosition.scrollTo(edge: .top) }
                        else { gridPosition.scrollTo(id: target.first) }
                    } else if offset <= 0 {
                        gridPosition.scrollTo(edge: .top)
                    } else {
                        gridPosition.scrollTo(y: offset)
                    }
                }
                .accessibilityLabel("Photos")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// Asks for the rows one screen above and two screens below the first visible row.
    private func prefetchThumbnails(around row: Int, visibleRows: Int, columnCount: Int, pixels: Int) {
        let photos = browser.photos
        let first = min(photos.count, max(0, row - visibleRows) * columnCount)
        let start = min(photos.count, row * columnCount)
        let last = min(photos.count, (row + 2 * visibleRows) * columnCount)
        let rows = PrefetchedRows.Window(
            first: first, last: last, pixels: pixels, revision: browser.photoRevision, restore: browser.gridRestoreID
        )
        guard rows != prefetched.window else { return }
        prefetched.window = rows
        PhotoImages.shared.prefetchThumbnails(Array(photos[start..<last]) + photos[first..<start].reversed(), maxPixels: pixels)
    }

    private func thumbnail(_ url: URL, cellHeight: CGFloat, pixels: Int) -> some View {
        let selected = browser.selected.contains(url)
        let active = browser.active == url
        let rating = browser.rating(of: url)

        return VStack(spacing: 6) {
            PhotoView(url: url, maxPixels: pixels, thumbnail: true, revision: browser.photoRevision)
                .frame(maxWidth: .infinity)
                .frame(height: cellHeight - 37)
                .background(.quaternary.opacity(0.35))
                .clipShape(.rect(cornerRadius: 4))
                .overlay {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 2)
                }
                .overlay(alignment: .topTrailing) {
                    PhotoRatingBadge(rating: rating).padding(5)
                }
            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
                .frame(height: 17)
                .foregroundStyle(active ? Color.white : .primary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(active ? Color.accentColor : .clear, in: .rect(cornerRadius: 4))
        }
        .padding(5)
        .frame(maxWidth: .infinity)
        .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 7))
        .overlay {
            ThumbnailClickArea(mouseDown: { event in
                browser.clickPhoto(url, count: event.clickCount, modifiers: event.modifierFlags)
                if browser.session == nil { keyboardFocus = true }
            }, contextMenu: { photoContextMenu(url) })
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityValue(rating.title)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { browser.select(url); keyboardFocus = true }
        .accessibilityAction(named: Text("View Photo")) { browser.show(url) }
        .accessibilityAction(named: Text("Edit Photo")) { editPhoto(url) }
    }

    private var pathBar: some View {
        VStack(spacing: 0) {
            Divider()
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(path, id: \.self) { component in
                        if component != path.first {
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        Button {
                            browse(component)
                        } label: {
                            Label(browser.folderName(component), systemImage: "folder")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(component == browser.folder ? .primary : .secondary)
                        .accessibilityLabel("Open \(browser.folderName(component))")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 25)
            }
            .scrollIndicators(.hidden)
            .font(.caption)
        }
        .background(.bar)
        .accessibilityLabel("Folder Path")
    }

    private var path: [URL] {
        guard let folder = browser.folder else { return [] }
        return browser.path(to: folder)
    }

    private var statusBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Spacer()
                Text(browser.loading && !loadingSlowly ? settledStatus : status)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                Image(systemName: "photo").accessibilityHidden(true)
                Slider(value: $thumbnailWidth, in: 105...265)
                    .frame(width: 88)
                    .accessibilityLabel("Thumbnail Size")
            }
            .foregroundStyle(.secondary)
            .font(.caption)
            .padding(.horizontal, 10)
            .frame(height: 29)
        }
        .background(.bar)
    }

    private var status: String {
        if browser.loading { return "Loading…" }
        let count = browser.photos.count
        let total = browser.folderPhotoCount
        let selected = browser.selected.count
        let quantity = browser.ratingFilter == .all ? "\(count)" : "\(count) of \(total)"
        return "\(quantity) \(total == 1 ? "photo" : "photos")" + (selected > 0 ? "  ·  \(selected) selected" : "")
    }

    private func viewerOrganizationControls(_ photo: URL) -> some View {
        HStack(spacing: 10) {
            ratingControl(photo)
            editButton(photo)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.small)
            photoActionButtons(photo)
        }
        .fixedSize()
    }

    private func ratingControl(_ photo: URL) -> some View {
        PhotoStarRating(rating: browser.rating(of: photo)) { setRating($0, for: photo) }
    }

    private func photoActionButtons(_ photo: URL) -> some View {
        HStack(spacing: 6) {
            Button { showPhotoInfo(photo) } label: {
                Label("Photo Info", systemImage: "info.circle")
            }
            .disabled(!canPresentPhotoSheet)
            .help("Photo Info")
            .accessibilityLabel("Photo Info")

            Menu {
                Button("Rename…") { requestLocationChange(for: photo, isMove: false) }
                    .disabled(!canChangeLocation(of: photo))
                Button("Move To…") { requestLocationChange(for: photo, isMove: true) }
                    .disabled(!canChangeLocation(of: photo))
            } label: {
                Label("Photo Actions", systemImage: "ellipsis.circle")
            }
            .help("Photo Actions")
            .accessibilityLabel("Photo Actions")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
    }

    private func canChangeLocation(of photo: URL) -> Bool {
        canPresentPhotoSheet && browser.canChangeLocation(of: photo)
    }

    private var currentPhoto: URL? { browser.viewedPhoto ?? browser.active }

    private var canPresentPhotoSheet: Bool {
        photoSheet == nil && photoNotice == nil && pendingExport == nil && confirmingLocation == nil && !locationBusy
    }

    private func openRequestedPhotos() {
        guard canPresentPhotoSheet, !openTarget.photos.isEmpty else { return }
        let photos = openTarget.photos
        openTarget.photos.removeAll()
        browser.showOpenedPhotos(photos)
    }

    private func canEditPhoto(_ photo: URL?) -> Bool {
        guard canPresentPhotoSheet, let photo else { return false }
        return browser.viewedPhoto.map { $0 == photo } ?? (browser.position(of: photo) != nil)
    }

    private func editButton(_ photo: URL?) -> some View {
        toolbarButton("Edit Photo", "pencil", enabled: canEditPhoto(photo)) { editPhoto(photo) }
            .accessibilityIdentifier("browser.editPhoto")
    }

    private func editPhoto(_ photo: URL?) {
        guard let photo, canEditPhoto(photo) else { return }
        photoSheet = .edit(photo)
    }

    private func showPhotoInfo(_ photo: URL) {
        guard canPresentPhotoSheet else { return }
        photoSheet = .info(photo)
    }

    private func setRating(_ rating: PhotoRating, for photo: URL) {
        Task {
            do {
                try await browser.setRating(rating, for: photo)
            } catch {
                photoNotice = .failure(error.localizedDescription)
            }
            if browser.session == nil { keyboardFocus = true }
        }
    }

    private func requestLocationChange(for photo: URL, isMove: Bool) {
        guard canChangeLocation(of: photo) else { return }
        locationBusy = true
        Task {
            defer { locationBusy = false }
            do {
                let selection = try await browser.prepareLocationChange(for: photo)
                guard browser.canChangeLocation(of: photo) else { return }
                if isMove {
                    let panel = NSOpenPanel()
                    panel.title = "Move Photo To Folder"
                    panel.prompt = "Choose Folder"
                    panel.directoryURL = photo.deletingLastPathComponent()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = false
                    panel.allowsMultipleSelection = false
                    guard panel.runModal() == .OK, let destination = panel.url else { return }
                    photoSheet = .location(.move(selection, to: destination))
                } else {
                    photoSheet = .location(.rename(selection))
                }
            } catch {
                photoNotice = .failure(error.localizedDescription)
            }
        }
    }

    private func photoSheetDismissed() {
        if browser.session == nil { keyboardFocus = true }
        if let copy = pendingExport {
            pendingExport = nil
            browser.didExportCopy(copy)
            photoNotice = .exported(copy)
        }
        guard let confirmation = confirmingLocation else { return }
        confirmingLocation = nil
        locationBusy = true
        Task {
            defer { locationBusy = false }
            do {
                try await browser.confirmLocationChange(confirmation.prompt, name: confirmation.name)
            } catch {
                photoNotice = .failure(error.localizedDescription)
            }
        }
    }

    private func photoContextMenu(_ photo: URL) -> NSMenu {
        if !browser.selected.contains(photo) { browser.select(photo) }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(PhotoContextMenuItem("View Photo") { browser.show(photo) })
        let edit = PhotoContextMenuItem("Edit Photo") { editPhoto(photo) }
        edit.isEnabled = canEditPhoto(photo)
        menu.addItem(edit)
        let info = PhotoContextMenuItem("Photo Info") { showPhotoInfo(photo) }
        info.isEnabled = canPresentPhotoSheet
        menu.addItem(info)

        let ratingMenu = NSMenu(title: "Rating")
        ratingMenu.autoenablesItems = false
        for rating in PhotoRating.allCases {
            let item = PhotoContextMenuItem(rating.title) { setRating(rating, for: photo) }
            item.state = rating == browser.rating(of: photo) ? .on : .off
            ratingMenu.addItem(item)
        }
        let ratingItem = NSMenuItem(title: "Rating", action: nil, keyEquivalent: "")
        ratingItem.submenu = ratingMenu
        menu.addItem(ratingItem)
        menu.addItem(.separator())
        let rename = PhotoContextMenuItem("Rename…") { requestLocationChange(for: photo, isMove: false) }
        let move = PhotoContextMenuItem("Move To…") { requestLocationChange(for: photo, isMove: true) }
        rename.isEnabled = canChangeLocation(of: photo)
        move.isEnabled = rename.isEnabled
        menu.addItem(rename)
        menu.addItem(move)
        return menu
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Open Folder"
        panel.prompt = "Open"
        panel.directoryURL = browser.folder
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        browse(chosen)
    }

    private func browse(_ url: URL) {
        browser.open(url)
        keyboardFocus = true
    }

    private func handleGridKey(_ press: KeyPress, columnCount: Int) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        let modifiers: NSEvent.ModifierFlags = press.modifiers.contains(.shift) ? .shift : []
        switch press.key {
        case .leftArrow: browser.moveSelection(-1, modifiers: modifiers)
        case .rightArrow: browser.moveSelection(1, modifiers: modifiers)
        case .upArrow: browser.moveSelection(-columnCount, modifiers: modifiers)
        case .downArrow: browser.moveSelection(columnCount, modifiers: modifiers)
        case .return, .space:
            if press.phase == .down { browser.show() }
        default: return .ignored
        }
        return .handled
    }
}

/// The thumbnail rows last requested ahead of scrolling. A reference, so updating it does not redraw the window.
private final class PrefetchedRows {
    struct Window: Equatable {
        let first: Int
        let last: Int
        let pixels: Int
        let revision: Int
        let restore: Int
    }

    var window: Window?
}

private struct EditPhotoCommand {
    let enabled: Bool
    let perform: () -> Void
}

private struct EditPhotoFocusKey: FocusedValueKey {
    typealias Value = EditPhotoCommand
}

private extension FocusedValues {
    var editPhoto: EditPhotoCommand? {
        get { self[EditPhotoFocusKey.self] }
        set { self[EditPhotoFocusKey.self] = newValue }
    }
}

private struct PhotoCommands: Commands {
    @FocusedValue(\.editPhoto) private var editPhoto

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("Edit Photo") { editPhoto?.perform() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(editPhoto?.enabled != true)
        }
    }
}

private enum PhotoNotice {
    case failure(String)
    case exported(URL)

    var title: String {
        switch self {
        case .failure: "Photo Action Failed"
        case .exported: "Copy Exported"
        }
    }

    var message: String {
        switch self {
        case let .failure(message): message
        case let .exported(copy): copy.path
        }
    }
}

private enum PhotoSheet: Identifiable {
    case info(URL)
    case location(PhotoFilePrompt)
    case edit(URL)

    var id: String {
        switch self {
        case let .info(url): "Info \(url.absoluteString)"
        case let .location(prompt): prompt.id
        case let .edit(url): "Edit \(url.absoluteString)"
        }
    }
}

private final class PhotoContextMenuItem: NSMenuItem {
    private let performAction: () -> Void

    init(_ title: String, performAction: @escaping () -> Void) {
        self.performAction = performAction
        super.init(title: title, action: nil, keyEquivalent: "")
        target = self
        action = #selector(runAction)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @objc private func runAction() { performAction() }
}

private struct ThumbnailClickArea: NSViewRepresentable {
    let mouseDown: (NSEvent) -> Void
    let contextMenu: () -> NSMenu

    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) {
        view.onMouseDown = mouseDown
        view.contextMenu = contextMenu
    }

    final class ClickView: NSView {
        var onMouseDown: (NSEvent) -> Void = { _ in }
        var contextMenu: () -> NSMenu = { NSMenu() }

        override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
            } else {
                onMouseDown(event)
            }
        }
    }
}

private func clamped(_ value: CGFloat, from lower: CGFloat, through upper: CGFloat) -> CGFloat {
    min(max(value, lower), upper)
}
