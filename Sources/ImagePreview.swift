import AppKit
import SwiftUI

#if !IMAGE_PREVIEW_TESTING
@main
#endif
struct ImagePreviewApp: App {
    @NSApplicationDelegateAdaptor(PhotoOpenDelegate.self) private var photoOpen
    @Environment(\.openWindow) private var openWindow
    @StateObject private var updates = ApplicationUpdates()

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
        .commands {
            PhotoCommands()
            UpdateCommands(updates: updates)
        }
        // Adds Settings… (⌘,) to the app menu.
        Settings {
            SettingsWindow()
        }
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

    // Closing the last window quits the app. It has nothing to do without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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
    /// The width the sidebar's divider takes in the layout. The rest of its grab area lies over its neighbors.
    private static let dividerLine: CGFloat = 1
    fileprivate static let gridPadding: CGFloat = 18
    fileprivate static let gridSpacing: CGFloat = 12

    var photoOpen: PhotoOpenDelegate? = nil
    @AppStorage("sidebarWidth") private var sidebarWidth = Self.defaultSidebar
    @AppStorage("previewHeight") private var previewHeight = Self.defaultPreview
    @Environment(\.displayScale) private var displayScale
    @FocusState private var keyboardFocus: Bool
    @FocusState private var searchFocus: Bool
    @State private var browser = Browser()
    @State private var openTarget = PhotoOpenTarget()
    @AppStorage("thumbnailWidth") private var thumbnailWidth = 162.0
    @State private var photoSheet: PhotoSheet?
    @State private var files = PhotoFileActions()
    @Environment(\.undoManager) private var undoManager
    @State private var pendingExport: URL?
    /// A command chosen in a sheet. It starts once the sheet is gone, so its result is never shown over the sheet.
    @State private var pendingWork: PendingWork?
    @State private var pendingMove: PendingMove?
    /// The Live Photo whose video plays in the viewer.
    @State private var livePlayback: LivePlayback?
    @State private var confirmingLocation: (prompt: PhotoFilePrompt, name: String)?
    @State private var locationBusy = false
    @State private var pendingTrash: [URL] = []
    @State private var loadingSlowly = false
    @State private var settledStatus = SettledStatus()

    // This body reads no selection, rating or scroll request. The views that show them observe the browser themselves,
    // so moving through photos redraws those views and leaves the tree, the toolbar and the grid layout alone.
    var body: some View {
        GeometryReader { geometry in
            let sidebarLimit = max(174, min(440, geometry.size.width - 360))
            let sidebar = clamped(sidebarWidth, from: 174, through: sidebarLimit)
            let previewLimit = max(168, min(460, geometry.size.height - 132))
            let preview = clamped(previewHeight, from: 168, through: previewLimit)
            let gridWidth = geometry.size.width - sidebar - Self.dividerLine - 2 * Self.gridPadding
            let columnCount = max(1, Int((gridWidth + Self.gridSpacing) / (thumbnailWidth + Self.gridSpacing)))
            let cellWidth = (gridWidth - CGFloat(columnCount - 1) * Self.gridSpacing) / CGFloat(columnCount)
            let cellHeight = (cellWidth - 10) / 1.48 + 37
            let visibleRows = Int(geometry.size.height / (cellHeight + Self.gridSpacing)) + 1
            // Decode thumbnails no larger than the cell needs. They cost the same time but less memory.
            let thumbnailPixels = PhotoImages.thumbnailSizes.first { CGFloat($0) * 1.1 >= (cellWidth - 10) * displayScale }
                ?? PhotoImages.thumbnailSizes.last ?? 512

            ZStack {
                // The browser stays in place under the viewer, so closing the viewer shows the grid as it was
                // instead of building the tree, the preview and the grid again.
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        FolderTree(browser: browser, open: { browse($0, fromSidebar: true) }, movePhoto: { requestMove(of: $0, to: $1) })
                            .frame(maxHeight: .infinity)
                        PaneDivider(vertical: false, size: preview, resetSize: Self.defaultPreview) {
                            previewHeight = clamped($0, from: 168, through: previewLimit)
                        }
                        .frame(height: Self.dividerThickness)
                        SidebarPreview(
                            browser: browser, loadingSlowly: loadingSlowly, canPresent: canPresentPhotoSheet, actions: actions
                        )
                        .frame(height: preview)
                    }
                    .frame(width: sidebar)
                    .background(.regularMaterial)

                    PaneDivider(vertical: true, size: sidebar, resetSize: Self.defaultSidebar) {
                        sidebarWidth = clamped($0, from: 174, through: sidebarLimit)
                    }
                    .frame(width: Self.dividerThickness)
                    // The line sits on the sidebar's edge. Without this, a strip of the window's background shows beside it.
                    .padding(.horizontal, -(Self.dividerThickness - Self.dividerLine) / 2)
                    .zIndex(1)

                    VStack(spacing: 0) {
                        photoGrid(
                            columnCount: columnCount, cellHeight: cellHeight, visibleRows: visibleRows,
                            thumbnailPixels: thumbnailPixels
                        )
                        GridStatusBar(
                            browser: browser, loadingSlowly: loadingSlowly, settled: settledStatus,
                            thumbnailWidth: $thumbnailWidth, open: { browse($0) }
                        )
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($keyboardFocus)
                .onAppear { keyboardFocus = true }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space]) {
                    handleGridKey($0, columnCount: columnCount)
                }
                // The Delete key arrives as the system's delete command, not as a key press.
                .onDeleteCommand { requestTrash(browser.photos.filter(browser.selected.contains)) }
                // Edit > Copy and ⌘C while the grid has the keyboard.
                .onCommand(#selector(NSText.copy(_:))) {
                    if browser.session == nil { PhotoPasteboard.write(browser.photos.filter(browser.selected.contains)) }
                }
                .opacity(browser.session == nil ? 1 : 0)
                .allowsHitTesting(browser.session == nil)
                .accessibilityHidden(browser.session != nil)
                .onChange(of: browser.session == nil) { _, browsing in
                    if browsing { keyboardFocus = true }
                }
                if let session = browser.session {
                    PhotoViewer(
                        session: session, revision: browser.photoRevision, move: browser.moveViewer, close: browser.closeViewer,
                        organizationControls: viewerOrganizationControls(session.current),
                        liveVideo: livePlayback?.photo == session.current ? livePlayback?.video : nil,
                        liveFinished: { livePlayback = nil },
                        remembered: { PhotoImages.shared.cachedFrame($0, maxPixels: $1) }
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
                }
            }
        }
        .background {
            if let photoOpen { PhotoOpenWindowBridge(delegate: photoOpen, target: openTarget) }
            EditCommandScope(browser: browser, canPresent: canPresentPhotoSheet, actions: actions)
        }
        .overlay(alignment: .bottom) { FileProgressBanner(files: files) }
        .onChange(of: browser.viewedPhoto) { _, _ in livePlayback = nil }
        .onChange(of: undoManager, initial: true) { _, manager in
            files.browser = browser
            files.undoManager = manager
        }
        .navigationTitle(browser.viewedPhoto?.lastPathComponent ?? browser.folder.map(browser.folderName) ?? "Image Preview")
        .onChange(of: openTarget.photos, initial: true) { _, _ in openRequestedPhotos() }
        .onChange(of: canPresentPhotoSheet) { _, _ in openRequestedPhotos() }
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
            case let .resize(photos):
                PhotoResizeSheet(photos: photos) { request in
                    pendingWork = PendingWork { files.convert(request, name: "Resize", progress: "Resizing") }
                }
            case let .export(photos):
                PhotoExportSheet(photos: photos) { request in
                    pendingWork = PendingWork { files.convert(request, name: "Export", progress: "Exporting") }
                }
            case let .rename(photos):
                PhotoBatchRenameSheet(photos: photos) { base, start in
                    pendingWork = PendingWork { files.rename(photos, base: base, start: start) }
                }
            }
        }
        .alert(photoNotice?.title ?? "Photo Action Failed", isPresented: Binding(
            get: { photoNotice != nil },
            set: { if !$0 { photoNotice = nil } }
        ), presenting: photoNotice) { notice in
            if let revealed = notice.revealed {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([revealed]) }
                Button("Done", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { notice in
            Text(notice.message)
        }
        .confirmationDialog(trashTitle, isPresented: Binding(
            get: { !pendingTrash.isEmpty },
            set: { if !$0 { pendingTrash = [] } }
        ), titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { trash(pendingTrash) }
            Button("Cancel", role: .cancel) {}
        } message: {
            // A Live Photo is two files, and both go.
            let live = pendingTrash.contains { LivePhotoBadges.shared.known($0) == true }
            Text("Undo or Finder can put \(pendingTrash.count == 1 ? "it" : "them") back from the Trash."
                 + (live ? " The video of a Live Photo goes with its photo." : ""))
        }
        .confirmationDialog(
            "Move \(pendingMove?.photos.count ?? 0) photos to “\(pendingMove.map { browser.folderName($0.folder) } ?? "")”?",
            isPresented: Binding(get: { pendingMove != nil }, set: { if !$0 { pendingMove = nil } }),
            titleVisibility: .visible, presenting: pendingMove
        ) { move in
            Button("Move") {
                files.move(move.photos, to: move.folder)
                keyboardFocus = true
            }
            Button("Cancel", role: .cancel) {}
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
                ToolbarItem(placement: .primaryAction) {
                    SearchField(browser: browser, focus: $searchFocus) { keyboardFocus = true }
                    .disabled(browser.folder == nil)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Picker("Sort By", selection: Binding(get: { browser.sort }, set: { browser.setSort($0) })) {
                            ForEach(PhotoSort.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                        Picker("Order", selection: Binding(
                            get: { browser.showingAscending }, set: { browser.setAscending($0) }
                        )) {
                            Text(browser.sort.directions.ascending).tag(true)
                            Text(browser.sort.directions.descending).tag(false)
                        }
                        .pickerStyle(.inline)
                    } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                    .help("Sort photos")
                    PhotoRatingFilterMenu(filter: Binding(get: { browser.ratingFilter }, set: browser.setRatingFilter))
                        .disabled(browser.folder == nil || browser.isSearching)
                    Menu {
                        Toggle("Show Hidden Files", isOn: Binding(
                            get: { browser.showHidden }, set: { browser.setShowHidden($0) }
                        ))
                        Button("Show Samples") { browser.openSamples() }
                    } label: { Label("Locations", systemImage: "ellipsis.circle") }
                    .help("Location options")
                    toolbarButton("Open Folder", "folder") { chooseFolder() }
                        .keyboardShortcut("o", modifiers: .command)
                        .background {
                            // ⌘F puts the cursor in the search field.
                            Button("Search") { searchFocus = true }
                                .keyboardShortcut("f", modifiers: .command)
                                .hidden()
                        }
                    toolbarButton("Refresh", "arrow.clockwise", enabled: browser.folder != nil) { browser.refresh() }
                        .keyboardShortcut("r", modifiers: .command)
                    ViewPhotoButton(browser: browser)
                    EditPhotoButton(browser: browser, photo: nil, canPresent: canPresentPhotoSheet, actions: actions)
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
            } else if browser.isSearching, browser.photos.isEmpty {
                if browser.searchRunning {
                    ProgressView("Searching Subfolders")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search
                }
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
                PhotoGrid(
                    browser: browser, columnCount: columnCount, cellHeight: cellHeight, visibleRows: visibleRows,
                    pixels: thumbnailPixels, actions: actions
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// What the child views ask the window to do. Built on demand and never kept in the window's state:
    /// the closures hold that state, so storing them there would keep the window's browser alive after the window closes.
    private var actions: WindowActions {
        WindowActions(
            focusGrid: { keyboardFocus = true },
            edit: { editPhoto($0) },
            showInfo: { showPhotoInfo($0) },
            setRating: { setRating($0, for: $1) },
            changeLocation: { requestLocationChange(for: $0, isMove: $1) },
            contextMenu: { photoContextMenu($0) }
        )
    }

    private func viewerOrganizationControls(_ photo: URL) -> some View {
        HStack(spacing: 10) {
            LivePhotoButton(photo: photo, isPlaying: livePlayback?.photo == photo) { video in
                livePlayback = livePlayback == nil ? LivePlayback(photo: photo, video: video) : nil
            }
            PhotoRatingControl(browser: browser, photo: photo, actions: actions)
            EditPhotoButton(browser: browser, photo: photo, canPresent: canPresentPhotoSheet, actions: actions)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.small)
            PhotoActionButtons(browser: browser, photo: photo, canPresent: canPresentPhotoSheet, actions: actions)
        }
        .fixedSize()
    }

    private func canChangeLocation(of photo: URL) -> Bool {
        canPresentPhotoSheet && browser.canChangeLocation(of: photo)
    }

    private var canPresentPhotoSheet: Bool {
        photoSheet == nil && photoNotice == nil && pendingExport == nil && confirmingLocation == nil && !locationBusy
            && pendingTrash.isEmpty && pendingMove == nil && pendingWork == nil && !files.isBusy
    }

    /// What the window tells the user about a command on files. The commands themselves report here too.
    private var photoNotice: PhotoNotice? {
        get { files.notice }
        nonmutating set { files.notice = newValue }
    }

    /// The photos a command from the context menu covers: the selection when the photo is part of one.
    private func targets(of photo: URL) -> [URL] {
        guard browser.session == nil, browser.selected.count > 1, browser.selected.contains(photo) else { return [photo] }
        return browser.photos.filter(browser.selected.contains)
    }

    private func openRequestedPhotos() {
        guard canPresentPhotoSheet, !openTarget.photos.isEmpty else { return }
        let photos = openTarget.photos
        openTarget.photos.removeAll()
        browser.showOpenedPhotos(photos)
    }

    private func canEditPhoto(_ photo: URL?) -> Bool {
        canPresentPhotoSheet && browser.canEdit(photo)
    }

    private func editPhoto(_ photo: URL?) {
        guard let photo, canEditPhoto(photo) else { return }
        photoSheet = .edit(photo)
    }

    private var trashTitle: String {
        pendingTrash.count == 1
            ? "Move “\(pendingTrash[0].lastPathComponent)” to the Trash?"
            : "Move \(pendingTrash.count) photos to the Trash?"
    }

    /// Asks before anything goes to the Trash, from the context menu and from the Delete key alike.
    private func requestTrash(_ photos: [URL]) {
        guard canPresentPhotoSheet, browser.canTrash(photos) else { return }
        pendingTrash = photos
    }

    private func trash(_ photos: [URL]) {
        files.trash(photos)
        keyboardFocus = true
    }

    /// Copies the photos next to themselves, with their ratings. The grid shows the copies and selects the last.
    private func duplicate(_ photos: [URL]) {
        guard canPresentPhotoSheet, photos.allSatisfy(browser.canEdit) else { return }
        files.duplicate(photos)
        keyboardFocus = true
    }

    /// Asks for a folder and moves the selection there. Choosing the folder is the confirmation, and Undo takes it back.
    private func moveSelection(_ photos: [URL]) {
        guard canPresentPhotoSheet, browser.canMove(photos) else { return }
        let panel = NSOpenPanel()
        panel.title = "Move \(photos.count) Photos To Folder"
        panel.prompt = "Move"
        panel.directoryURL = photos[0].deletingLastPathComponent()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        files.move(photos, to: destination)
        keyboardFocus = true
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
        prepareLocationChange(for: photo) { selection in
            guard isMove else { return .rename(selection) }
            let panel = NSOpenPanel()
            panel.title = "Move Photo To Folder"
            panel.prompt = "Choose Folder"
            panel.directoryURL = photo.deletingLastPathComponent()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = false
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let destination = panel.url else { return nil }
            return .move(selection, to: destination)
        }
    }

    /// A photo dropped on a folder in the sidebar. It asks for the same confirmation as Move To.
    private func requestMove(of photo: URL, to destination: URL) {
        let photos = targets(of: photo)
        guard photos.count > 1 else { return prepareLocationChange(for: photo) { .move($0, to: destination) } }
        // A photo dragged out of a selection takes the selection with it.
        guard canPresentPhotoSheet, browser.canMove(photos) else { return }
        pendingMove = PendingMove(photos: photos, folder: destination)
    }

    private func prepareLocationChange(for photo: URL, prompt: @escaping (PhotoFileSelection) -> PhotoFilePrompt?) {
        guard canChangeLocation(of: photo) else { return }
        locationBusy = true
        Task {
            defer { locationBusy = false }
            do {
                let selection = try await browser.prepareLocationChange(for: photo)
                guard browser.canChangeLocation(of: photo), let prompt = prompt(selection) else { return }
                photoSheet = .location(prompt)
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
        if let work = pendingWork {
            pendingWork = nil
            work.start()
        }
        guard let confirmation = confirmingLocation else { return }
        confirmingLocation = nil
        switch confirmation.prompt {
        case let .rename(selection): files.rename(selection.url, to: confirmation.name, expecting: selection)
        case let .move(selection, destination): files.move([selection.url], to: destination, expecting: selection)
        }
    }

    private func photoContextMenu(_ photo: URL) -> NSMenu {
        if !browser.selected.contains(photo) { browser.select(photo) }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(PhotoContextMenuItem("View") { browser.show(photo) })
        if browser.isSearching {
            menu.addItem(PhotoContextMenuItem("Show in Folder") {
                browser.showInFolder(photo)
                keyboardFocus = true
            })
        }
        let edit = PhotoContextMenuItem("Edit") { editPhoto(photo) }
        edit.isEnabled = canEditPhoto(photo)
        menu.addItem(edit)
        // Resize, Export, Duplicate, Rename, Move and Trash cover the whole selection when the clicked photo is part of one.
        let chosen = targets(of: photo)
        let many = chosen.count > 1 ? " \(chosen.count) Photos" : ""
        let canConvert = canPresentPhotoSheet && chosen.allSatisfy(browser.canEdit)
        // Asked once for the menu. With thousands of photos selected each answer walks them all.
        let removable = canPresentPhotoSheet && browser.canTrash(chosen)
        let resize = PhotoContextMenuItem("Resize" + many) { if canConvert { photoSheet = .resize(chosen) } }
        let export = PhotoContextMenuItem("Export" + many) { if canConvert { photoSheet = .export(chosen) } }
        let duplicate = PhotoContextMenuItem("Duplicate" + many) { duplicate(chosen) }
        resize.isEnabled = canConvert
        export.isEnabled = canConvert
        // A sample lives inside the app, where no file is written.
        duplicate.isEnabled = canConvert && !EditExportLocation.current.isProtectedDirectory(photo.deletingLastPathComponent())
        menu.addItem(resize)
        menu.addItem(export)
        menu.addItem(duplicate)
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
        let copy = PhotoContextMenuItem("Copy" + many) { PhotoPasteboard.write(chosen) }
        copy.keyEquivalent = "c"
        menu.addItem(copy)
        menu.addItem(PhotoSharing.menuItem(for: chosen))
        menu.addItem(PhotoContextMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(chosen) })
        let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        openWith.submenu = PhotoOpenWith.menu(for: chosen)
        menu.addItem(openWith)
        menu.addItem(.separator())
        let rename: PhotoContextMenuItem
        let move: PhotoContextMenuItem
        if chosen.count > 1 {
            rename = PhotoContextMenuItem("Rename\(many)…") { if canPresentPhotoSheet { photoSheet = .rename(chosen) } }
            move = PhotoContextMenuItem("Move\(many) To…") { moveSelection(chosen) }
            rename.isEnabled = removable
        } else {
            rename = PhotoContextMenuItem("Rename…") { requestLocationChange(for: photo, isMove: false) }
            move = PhotoContextMenuItem("Move To…") { requestLocationChange(for: photo, isMove: true) }
            rename.isEnabled = canChangeLocation(of: photo)
        }
        move.isEnabled = rename.isEnabled
        menu.addItem(rename)
        menu.addItem(move)
        menu.addItem(.separator())
        let trash = PhotoContextMenuItem(chosen.count > 1 ? "Move \(chosen.count) Photos to Trash" : "Move to Trash") {
            requestTrash(chosen)
        }
        trash.isEnabled = removable
        menu.addItem(trash)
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

    private func browse(_ url: URL, fromSidebar: Bool = false) {
        browser.open(url, centerInTree: !fromSidebar)
        keyboardFocus = true
    }

    private func handleGridKey(_ press: KeyPress, columnCount: Int) -> KeyPress.Result {
        // The grid keeps the keyboard focus under the viewer, which handles its own keys.
        guard browser.session == nil, press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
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

/// What the window's child views ask the window to do. The closures reach the window through its state and
/// its browser, which stay the same for the life of the window, so any copy of them does the same thing.
private struct WindowActions {
    let focusGrid: () -> Void
    let edit: (URL?) -> Void
    let showInfo: (URL) -> Void
    let setRating: (PhotoRating, URL) -> Void
    let changeLocation: (_ photo: URL, _ isMove: Bool) -> Void
    let contextMenu: (URL) -> NSMenu
}

/// The thumbnail rows last requested ahead of scrolling. A reference, so updating it does not redraw the window.
@MainActor
private final class PrefetchedRows {
    private struct Window: Equatable {
        let first: Int
        let last: Int
        let pixels: Int
        let revision: Int
        let restore: Int
    }

    private var window: Window?

    /// Asks for the rows one screen above and two screens below the first visible row.
    func request(around row: Int, visibleRows: Int, columnCount: Int, pixels: Int, in browser: Browser) {
        let photos = browser.photos
        let first = min(photos.count, max(0, row - visibleRows) * columnCount)
        let start = min(photos.count, row * columnCount)
        let last = min(photos.count, (row + 2 * visibleRows) * columnCount)
        let rows = Window(first: first, last: last, pixels: pixels, revision: browser.photoRevision, restore: browser.gridRestoreID)
        guard rows != window else { return }
        window = rows
        PhotoImages.shared.prefetchThumbnails(Array(photos[start..<last]) + photos[first..<start].reversed(), maxPixels: pixels)
    }
}

/// The scrolling grid. It owns the scroll position, so scrolling and keyboard navigation redraw this view
/// and the cells on screen, and nothing else in the window.
private struct PhotoGrid: View {
    let browser: Browser
    let columnCount: Int
    let cellHeight: CGFloat
    let visibleRows: Int
    let pixels: Int
    let actions: WindowActions

    @State private var position = ScrollPosition()
    @State private var prefetched = PrefetchedRows()

    var body: some View {
        ScrollView {
            PhotoGridCells(browser: browser, columnCount: columnCount, cellHeight: cellHeight, pixels: pixels, actions: actions)
                .equatable()
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, offset in
            let rowHeight = cellHeight + BrowserWindow.gridSpacing
            let row = max(0, Int((offset - BrowserWindow.gridPadding + BrowserWindow.gridSpacing) / rowHeight))
            let first = row * columnCount
            if browser.photos.indices.contains(first) {
                browser.recordScroll(first: browser.photos[first], offset: offset - CGFloat(row) * rowHeight)
            }
            prefetched.request(around: row, visibleRows: visibleRows, columnCount: columnCount, pixels: pixels, in: browser)
        }
        // Applied in the same update as the new photos, so the grid never draws at the previous folder's offset.
        .onChange(of: browser.gridRestoreID, initial: true) {
            guard let target = browser.gridRestore, let index = browser.position(of: target.first) else {
                prefetched.request(around: 0, visibleRows: visibleRows, columnCount: columnCount, pixels: pixels, in: browser)
                return
            }
            let row = index / columnCount
            prefetched.request(around: row, visibleRows: visibleRows, columnCount: columnCount, pixels: pixels, in: browser)
            let offset = CGFloat(row) * (cellHeight + BrowserWindow.gridSpacing) + target.offset
            if browser.gridRevealOnly {
                if row == 0 { position.scrollTo(edge: .top) }
                else { position.scrollTo(id: target.first) }
            } else if offset <= 0 {
                position.scrollTo(edge: .top)
            } else {
                position.scrollTo(y: offset)
            }
        }
        .accessibilityLabel("Photos")
    }
}

/// The cells of the grid. Equatable, so a change of the scroll position above does not rebuild the list of photos.
private struct PhotoGridCells: View, Equatable {
    let browser: Browser
    let columnCount: Int
    let cellHeight: CGFloat
    let pixels: Int
    let actions: WindowActions

    // The actions are left out: every copy of them does the same thing, see WindowActions.
    nonisolated static func == (old: PhotoGridCells, new: PhotoGridCells) -> Bool {
        old.browser === new.browser && old.columnCount == new.columnCount && old.cellHeight == new.cellHeight
            && old.pixels == new.pixels
    }

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: BrowserWindow.gridSpacing), count: columnCount),
            spacing: BrowserWindow.gridSpacing
        ) {
            ForEach(browser.photos, id: \.self) { photo in
                PhotoThumbnail(browser: browser, url: photo, cellHeight: cellHeight, pixels: pixels, actions: actions)
                    .equatable()
            }
        }
        .scrollTargetLayout()
        .padding(BrowserWindow.gridPadding)
    }
}

private struct PhotoThumbnail: View, Equatable {
    let browser: Browser
    let url: URL
    let cellHeight: CGFloat
    let pixels: Int
    let actions: WindowActions

    // The actions are left out: every copy of them does the same thing, see WindowActions.
    nonisolated static func == (old: PhotoThumbnail, new: PhotoThumbnail) -> Bool {
        old.browser === new.browser && old.url == new.url && old.cellHeight == new.cellHeight && old.pixels == new.pixels
    }

    var body: some View {
        let selected = browser.selected.contains(url)
        let active = browser.active == url
        let rating = browser.rating(of: url)

        VStack(spacing: 6) {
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
                .overlay(alignment: .topLeading) {
                    // Only a HEIC or JPEG can be the still of a Live Photo, so other cells ask nothing.
                    if LivePhoto.mayBeLive(url) {
                        LivePhotoBadge(photo: url, revision: browser.photoRevision).padding(5)
                    }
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
            ThumbnailClickArea(photo: url, imageHeight: cellHeight - 37, mouseDown: { event in
                browser.clickPhoto(url, count: event.clickCount, modifiers: event.modifierFlags)
                if browser.session == nil { actions.focusGrid() }
            }, contextMenu: { actions.contextMenu(url) }, dragImage: {
                PhotoImages.shared.cachedThumbnail(url, maxPixels: pixels)
            }, dragChanged: { browser.draggedPhoto = $0 })
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityValue(rating.title)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { browser.select(url); actions.focusGrid() }
        .accessibilityAction(named: Text("View Photo")) { browser.show(url) }
        .accessibilityAction(named: Text("Edit Photo")) { actions.edit(url) }
    }
}

private struct SidebarPreview: View {
    let browser: Browser
    let loadingSlowly: Bool
    let canPresent: Bool
    let actions: WindowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text(browser.active == nil ? "Preview" : "Preview:")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if let url = browser.active {
                    Text(url.lastPathComponent)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.lastPathComponent)
                }
                Spacer(minLength: 0)
            }
            if let url = browser.active {
                HStack(spacing: 5) {
                    PhotoSummaryText(photo: url, revision: browser.photoRevision)
                    Spacer(minLength: 0)
                    PhotoInfoButton(photo: url, canPresent: canPresent, actions: actions)
                        .photoActionStyle()
                }
                PhotoView(url: url, maxPixels: 960, showsErrorMessage: true, revision: browser.photoRevision)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(.rect(cornerRadius: 4))
                PhotoRatingControl(browser: browser, photo: url, actions: actions)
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
        .overlay {
            // A right-click anywhere in the pane opens the menu of the photo, the same one its thumbnail has.
            if let url = browser.active {
                ContextMenuArea { actions.contextMenu(url) }
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Opens a context menu on a right-click or a Control-click and lets every other click through to the views under it.
private struct ContextMenuArea: NSViewRepresentable {
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> MenuView { MenuView() }
    func updateNSView(_ view: MenuView, context: Context) { view.makeMenu = menu }

    final class MenuView: NSView {
        var makeMenu: () -> NSMenu = { NSMenu() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let controlClick = event.type == .leftMouseDown && event.modifierFlags.contains(.control)
            return event.type == .rightMouseDown || controlClick ? super.hitTest(point) : nil
        }

        override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

        override func mouseDown(with event: NSEvent) {
            NSMenu.popUpContextMenu(makeMenu(), with: event, for: self)
        }
    }
}

private struct PhotoRatingControl: View {
    let browser: Browser
    let photo: URL
    let actions: WindowActions

    var body: some View {
        PhotoStarRating(rating: browser.rating(of: photo)) { actions.setRating($0, photo) }
    }
}

/// The format and the size of a photo on one line. It reads them itself, so a new selection redraws this line only.
private struct PhotoSummaryText: View {
    let photo: URL
    let revision: Int

    @State private var summary: (request: Request, text: String)?

    var body: some View {
        let request = Request(photo: photo, revision: revision)
        // The line of the previous photo stays for the moment the read takes, so the text does not blink
        // on every arrow key.
        Text(summary?.text ?? " ")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityLabel(summary?.request == request ? summary?.text ?? "" : "")
            .task(id: request) {
                // The size and the kind are inside the file. A photo that is kept online is not downloaded to show them.
                if isPlaceholder(photo) {
                    summary = (request, "In iCloud, not downloaded")
                    return
                }
                let metadata = await PhotoMetadata.read(photo)
                guard !Task.isCancelled else { return }
                summary = (request, metadata?.summary ?? "")
            }
    }

    private struct Request: Equatable {
        let photo: URL
        let revision: Int
    }
}

private struct PhotoInfoButton: View {
    let photo: URL
    let canPresent: Bool
    let actions: WindowActions

    var body: some View {
        Button { actions.showInfo(photo) } label: {
            Label("Photo Info", systemImage: "info.circle")
        }
        .disabled(!canPresent)
        .help("Photo Info")
        .accessibilityLabel("Photo Info")
    }
}

private struct PhotoActionsMenu: View {
    let browser: Browser
    let photo: URL
    let canPresent: Bool
    let actions: WindowActions

    var body: some View {
        let canChangeLocation = canPresent && browser.canChangeLocation(of: photo)
        Menu {
            Button("Rename…") { actions.changeLocation(photo, false) }
                .disabled(!canChangeLocation)
            Button("Move To…") { actions.changeLocation(photo, true) }
                .disabled(!canChangeLocation)
        } label: {
            Label("Photo Actions", systemImage: "ellipsis.circle")
        }
        .help("Photo Actions")
        .accessibilityLabel("Photo Actions")
    }
}

private struct PhotoActionButtons: View {
    let browser: Browser
    let photo: URL
    let canPresent: Bool
    let actions: WindowActions

    var body: some View {
        HStack(spacing: 6) {
            PhotoInfoButton(photo: photo, canPresent: canPresent, actions: actions)
            PhotoActionsMenu(browser: browser, photo: photo, canPresent: canPresent, actions: actions)
        }
        .photoActionStyle()
    }
}

private extension View {
    /// The small borderless icon style of the photo action controls.
    func photoActionStyle() -> some View {
        labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlSize(.small)
            .fixedSize()
    }
}

private struct ViewPhotoButton: View {
    let browser: Browser

    var body: some View {
        Button { browser.show() } label: { Label("View Photo", systemImage: "arrow.up.left.and.arrow.down.right") }
            .disabled(browser.active == nil)
            .help("View Photo")
            .accessibilityLabel("View Photo")
    }
}

private struct EditPhotoButton: View {
    let browser: Browser
    /// The photo to edit, or nil for the photo that is active in the grid.
    let photo: URL?
    let canPresent: Bool
    let actions: WindowActions

    var body: some View {
        let target = photo ?? browser.active
        Button { actions.edit(target) } label: { Label("Edit Photo", systemImage: "pencil") }
            .disabled(!(canPresent && browser.canEdit(target)))
            .help("Edit Photo")
            .accessibilityLabel("Edit Photo")
            .accessibilityIdentifier("browser.editPhoto")
    }
}

/// Publishes the Edit Photo menu command for the photo that is viewed or active.
private struct EditCommandScope: View {
    let browser: Browser
    let canPresent: Bool
    let actions: WindowActions

    var body: some View {
        let photo = browser.viewedPhoto ?? browser.active
        Color.clear
            .focusedSceneValue(\.editPhoto, EditPhotoCommand(enabled: canPresent && browser.canEdit(photo)) {
                // Read when the command runs, so a selection made just before the shortcut is the one edited.
                actions.edit(browser.viewedPhoto ?? browser.active)
            })
    }
}

/// The status text of the last folder that finished loading. The window keeps it, so it outlives the status bar
/// while the viewer is open, and it is shown during a short load.
@MainActor
private final class SettledStatus {
    var text = ""
}

/// The one bar under the grid: the path of the folder on the left, the photo count and the thumbnail size on the right.
private struct GridStatusBar: View {
    let browser: Browser
    let loadingSlowly: Bool
    let settled: SettledStatus
    @Binding var thumbnailWidth: Double
    let open: (URL) -> Void

    var body: some View {
        let path = browser.folder.map(browser.path(to:)) ?? []
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                // A path that fits starts at the left edge. A longer one scrolls and opens at its end,
                // so the open folder is in view.
                ViewThatFits(in: .horizontal) {
                    pathRow(path)
                    ScrollView(.horizontal) { pathRow(path) }
                        .scrollIndicators(.hidden)
                        .defaultScrollAnchor(.trailing)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Folder Path")
                Text(browser.loading && !loadingSlowly ? settled.text : status)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "photo").accessibilityHidden(true)
                Slider(value: $thumbnailWidth, in: 105...265)
                    .frame(width: 88)
                    .accessibilityLabel("Thumbnail Size")
            }
            .foregroundStyle(.secondary)
            .font(.caption)
            .padding(.trailing, 10)
            .frame(height: 29)
        }
        .background(.bar)
        .onChange(of: status, initial: true) { _, status in
            if !browser.loading { settled.text = status }
        }
    }

    private func pathRow(_ path: [URL]) -> some View {
        HStack(spacing: 5) {
            ForEach(path, id: \.self) { component in
                if component != path.first {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                }
                Button {
                    open(component)
                } label: {
                    Label(browser.folderName(component), systemImage: "folder")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .foregroundStyle(component == browser.folder ? .primary : .secondary)
                .accessibilityLabel("Open \(browser.folderName(component))")
            }
        }
        .padding(.leading, 10)
    }

    private var status: String {
        if browser.loading { return "Loading…" }
        if browser.isSearching {
            let shown = browser.photos.count
            let total = browser.searchTotal
            let matches = total > shown ? "\(shown) of \(total) matches" : "\(shown) \(shown == 1 ? "match" : "matches")"
            let more = browser.searchRunning ? "  ·  searching…" : browser.searchTruncated ? "  ·  not every subfolder searched" : ""
            let selected = browser.selected.count
            // The folder of the selected match, since a match can be anywhere under the open folder.
            let place = browser.active.map { "  ·  " + browser.folderName(folderURL($0.deletingLastPathComponent())) } ?? ""
            return matches + more + (selected > 1 ? "  ·  \(selected) selected" : place)
        }
        let count = browser.photos.count
        let total = browser.folderPhotoCount
        let selected = browser.selected.count
        let quantity = browser.ratingFilter == .all ? "\(count)" : "\(count) of \(total)"
        return "\(quantity) \(total == 1 ? "photo" : "photos")" + (selected > 0 ? "  ·  \(selected) selected" : "")
    }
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

private enum PhotoSheet: Identifiable {
    case info(URL)
    case location(PhotoFilePrompt)
    case edit(URL)
    case resize([URL])
    case export([URL])
    case rename([URL])

    var id: String {
        switch self {
        case let .info(url): "Info \(url.absoluteString)"
        case let .location(prompt): prompt.id
        case let .edit(url): "Edit \(url.absoluteString)"
        case let .resize(photos): "Resize \(photos.count) \(photos[0].absoluteString)"
        case let .export(photos): "Export \(photos.count) \(photos[0].absoluteString)"
        case let .rename(photos): "Rename \(photos.count) \(photos[0].absoluteString)"
        }
    }
}

/// A command a sheet handed to the window, to start when the sheet has closed.
private struct PendingWork {
    let start: () -> Void
}

/// The search field of the toolbar. It reads the search text itself, so typing redraws this field and not the window.
private struct SearchField: View {
    let browser: Browser
    var focus: FocusState<Bool>.Binding
    /// Gives the keyboard back to the grid.
    let done: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search Names", text: Binding(get: { browser.searchText }, set: { browser.setSearch($0) }))
                .textFieldStyle(.plain)
                .focused(focus)
                .onSubmit(done)
                .onExitCommand {
                    browser.setSearch("")
                    done()
                }
                .accessibilityLabel("Search Names in This Folder and Its Subfolders")
            if !browser.searchText.isEmpty {
                Button {
                    browser.setSearch("")
                    done()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 190, height: 26)
        .help("Search photo names in this folder and its subfolders")
    }
}

/// A Live Photo and the video that plays over it.
private struct LivePlayback {
    let photo: URL
    let video: URL
}

/// Photos dropped on a folder, waiting for the user's confirmation.
private struct PendingMove {
    let photos: [URL]
    let folder: URL
}

/// Shows how far a command on several photos is, with a way to stop it. It is its own view,
/// so each finished photo redraws this banner and not the window.
private struct FileProgressBanner: View {
    let files: PhotoFileActions

    var body: some View {
        if let progress = files.progress {
            HStack(spacing: 10) {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 140)
                Text("\(progress.title) \(min(progress.done + 1, progress.total)) of \(progress.total)")
                    .monospacedDigit()
                Button("Stop") { files.stop() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(.separator) }
            .padding(.bottom, 40)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(progress.title) \(progress.done) of \(progress.total) photos")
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
    let photo: URL
    /// The height of the picture at the top of the cell, which the dragged image covers.
    let imageHeight: CGFloat
    let mouseDown: (NSEvent) -> Void
    let contextMenu: () -> NSMenu
    let dragImage: () -> CGImage?
    /// Called with the photo when a drag starts and with nil when it ends.
    let dragChanged: (URL?) -> Void

    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) {
        view.photo = photo
        view.imageHeight = imageHeight
        view.onMouseDown = mouseDown
        view.contextMenu = contextMenu
        view.dragImage = dragImage
        view.dragChanged = dragChanged
    }

    final class ClickView: NSView, NSDraggingSource {
        private static let inset: CGFloat = 5
        private static let dragDistance: CGFloat = 4

        var photo: URL?
        var imageHeight: CGFloat = 0
        var onMouseDown: (NSEvent) -> Void = { _ in }
        var contextMenu: () -> NSMenu = { NSMenu() }
        var dragImage: () -> CGImage? = { nil }
        var dragChanged: (URL?) -> Void = { _ in }
        private var pressed: NSEvent?

        override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

        override func mouseDown(with event: NSEvent) {
            pressed = nil
            if event.modifierFlags.contains(.control) {
                NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
            } else {
                // A double-click opens the viewer, so only a single press can start a drag.
                if event.clickCount == 1 { pressed = event }
                onMouseDown(event)
            }
        }

        override func mouseUp(with event: NSEvent) { pressed = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let pressed, let photo else { return }
            let start = pressed.locationInWindow
            let distance = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
            guard distance >= Self.dragDistance else { return }
            self.pressed = nil

            let image = dragImage().map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                ?? NSWorkspace.shared.icon(forFile: photo.path)
            let item = NSDraggingItem(pasteboardWriter: photo as NSURL)
            item.setDraggingFrame(dragFrame(for: image.size), contents: image)
            dragChanged(photo)
            beginDraggingSession(with: [item], event: pressed, source: self)
        }

        /// The picture's place in the cell: fitted into the area above the file name.
        private func dragFrame(for size: NSSize) -> NSRect {
            let height = min(imageHeight, bounds.height - 2 * Self.inset)
            let area = NSRect(
                x: Self.inset, y: isFlipped ? Self.inset : bounds.height - Self.inset - height,
                width: bounds.width - 2 * Self.inset, height: height
            )
            guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return bounds }
            let scale = min(area.width / size.width, area.height / size.height)
            let fitted = NSSize(width: size.width * scale, height: size.height * scale)
            return NSRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
        }

        // Dropping a photo in another app copies it, so the original stays and the Trash refuses it.
        // Inside the app a folder in the sidebar takes the drop as a move, which the window confirms first.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : .move
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragChanged(nil)
        }
    }
}

private func clamped(_ value: CGFloat, from lower: CGFloat, through upper: CGFloat) -> CGFloat {
    min(max(value, lower), upper)
}
