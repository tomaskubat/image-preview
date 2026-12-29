import AppKit
import SwiftUI

struct GridLocation: Codable, Equatable {
    let first: URL
    let offset: Double
}

@Observable @MainActor
final class Browser {
    var roots: [URL]
    var children: [URL: [URL]] = [:]
    var expanded: Set<URL> = []
    /// The folder whose row the tree brings to its middle once the row is listed.
    /// A folder opened from the sidebar itself is not asked for: its row is under the pointer.
    private(set) var treeCenterTarget: URL?
    var folder: URL?
    var photos: [URL] = []
    var selected: Set<URL> = []
    var active: URL?
    var anchor: URL?
    private(set) var session: ViewerSession? {
        didSet {
            if openedPhotoFolder != openedPhotoFolder(in: oldValue) { reloadOpenedPhotoRatings() }
        }
    }
    var folderError: String?
    var loading = false
    private(set) var showHidden: Bool
    private(set) var gridRestore: GridLocation?
    private(set) var gridRestoreID = 0
    private(set) var gridRevealOnly = false
    private(set) var photoRevision = 0
    private(set) var ratingFilter: PhotoRatingFilter = .all
    private(set) var ratingError: String?
    private(set) var hasRatingSnapshot = false
    private var folderRatings = FolderRatings()
    private var openedPhotoRatings = FolderRatings()
    private var allPhotos: [URL] = []
    private var ascending: Bool
    private(set) var sort: PhotoSort
    /// The photos of the loaded folder in name order, as the listing gives them.
    @ObservationIgnored private var listedPhotos: [URL] = []
    /// The last ordering that was computed, so a return to that folder needs no second pass over its files.
    @ObservationIgnored private var orderMemo: (folder: URL, sort: PhotoSort, listed: [URL], ordered: [URL])?
    @ObservationIgnored private var sortRequest: Task<Void, Never>?

    /// The text of the search field. While it holds a word, the grid shows the photos under the open folder,
    /// subfolders included, whose names contain every word.
    private(set) var searchText = ""
    /// The search is still reading folders, so more matches may come.
    private(set) var searchRunning = false
    /// How many names match. The grid shows at most `searchLimit` of them.
    private(set) var searchTotal = 0
    private(set) var searchTruncated = false
    /// The ratings of search results by the path of the photo. Only rated photos are kept.
    private var searchRatings: [String: PhotoRating] = [:]
    /// The paths whose ratings have been read, rated or not.
    @ObservationIgnored private var searchRatingsRead: Set<String> = []
    @ObservationIgnored private var searchRatingsTask: Task<Void, Never>?
    /// Reads the names again after files changed under the open folder. One walk runs at a time.
    @ObservationIgnored private var indexRefresh: Task<Void, Never>?
    @ObservationIgnored private var indexWalkStarted = false
    @ObservationIgnored private var indexRefreshAgain = false
    @ObservationIgnored private var indexWalkTime = Duration.zero
    @ObservationIgnored private var ratingsTask: Task<Void, Never>?
    @ObservationIgnored private var refreshRunning = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var refreshAgainSelecting: String?
    @ObservationIgnored private var batchRemembered = false
    @ObservationIgnored private var batchReplacements: [String: [URL: URL?]] = [:]
    @ObservationIgnored private var samplePrefixes: [String] = []
    nonisolated static let searchLimit = 10_000
    @ObservationIgnored private var searchIndex: PhotoNameIndex?
    /// The grid holds search results at the moment, not the listing of the folder.
    @ObservationIgnored private var showsSearchResults = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private let searchWork = BrowserWork(name: "Image Preview search", concurrency: 1, qualityOfService: .userInitiated)

    /// Stored, so the views that only ask whether a search is shown are not redrawn on every keystroke.
    private(set) var isSearching = false

    private func setSearchText(_ text: String) {
        searchText = text
        let searching = !PhotoNameIndex.tokens(text).isEmpty
        if searching != isSearching { isSearching = searching }
    }

    /// Forgets what a search read once it is no longer shown. A large index is given back as well.
    private func endSearch() {
        searchTask?.cancel()
        searchRatingsTask?.cancel()
        searchRunning = false
        if !searchRatings.isEmpty { searchRatings = [:] }
        searchRatingsRead = []
        if let index = searchIndex, index.count > 200_000 {
            index.cancel()
            searchIndex = nil
        }
    }
    @ObservationIgnored private let sortWork = BrowserWork(name: "Image Preview sorting", concurrency: 1, qualityOfService: .userInitiated)
    private var diskName = "Startup Disk"
    private var volumeNames: [URL: String] = [:]
    private var revealedChildren: [URL: URL] = [:]
    private var history: [URL] = []
    private var historyIndex = -1

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let organization: PhotoOrganization
    @ObservationIgnored private let organizationOrigin = UUID()
    @ObservationIgnored private var organizationUpdates: Task<Void, Never>?
    @ObservationIgnored private var ratingRequestID = 0
    @ObservationIgnored private var openedPhotoRatingRequest: Task<Void, Never>?
    @ObservationIgnored private var ratingFilters: [URL: PhotoRatingFilter] = [:]
    // Ratings last read for a folder. They are shown at once on a return and replaced when the store answers.
    @ObservationIgnored private var ratingMemories: [URL: FolderRatings] = [:]
    @ObservationIgnored private let listings = FolderListings()
    @ObservationIgnored private let volumeWork = BrowserWork(name: "Image Preview volumes", concurrency: 1, qualityOfService: .utility)
    @ObservationIgnored private let treeWork = BrowserWork(name: "Image Preview folder tree", concurrency: 2, qualityOfService: .utility)
    @ObservationIgnored private var folderRequest: Task<Void, Never>?
    @ObservationIgnored private var exportRefresh: Task<Void, Never>?
    @ObservationIgnored private var volumesRequest: Task<Void, Never>?
    @ObservationIgnored private var pendingVolumeChanges: Set<URL> = []
    @ObservationIgnored private var volumesKnown = false
    @ObservationIgnored private var childTasks: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var gridLocation: GridLocation?
    @ObservationIgnored private var lastGridClick: (photo: URL, files: Set<URL>, active: URL?, anchor: URL?)?
    @ObservationIgnored private var memories: [URL: Selection] = [:]
    @ObservationIgnored private var openedPhotoReveal: (folder: URL, selection: Selection)?
    @ObservationIgnored private var photoIndices: [URL: Int] = [:]
    @ObservationIgnored private var loadedFolder: URL?
    @ObservationIgnored private var launchFolder: URL?
    @ObservationIgnored private let disk = URL(fileURLWithPath: "/", isDirectory: true)
    @ObservationIgnored private let samples: URL?
    @ObservationIgnored private let moveToTrash: @Sendable (URL) throws -> URL
    @ObservationIgnored private var batchDepth = 0
    @ObservationIgnored private var batchNeedsReload = false
    @ObservationIgnored private let watchesFolder: Bool
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watchedFolder: URL?
    /// The name of the photo to select once the grid lists it, set by a command that creates or removes files.
    @ObservationIgnored private var pendingSelection: String?

    #if IMAGE_PREVIEW_TESTING
    /// Tests change fixture files between their steps, so they turn watching on where they test it.
    nonisolated static let watchesFoldersByDefault = false
    #else
    nonisolated static let watchesFoldersByDefault = true
    #endif
    @ObservationIgnored private static let stateKey = "BrowserWindowState"
    @ObservationIgnored private static let favoritesKey = "FavoriteFolders"

    /// Folders the user keeps at hand above the tree, in the order they were added.
    private(set) var favorites: [URL] = []
    /// The photo being dragged out of the grid. A folder row accepts a drop only while this is set,
    /// so a file dragged in from another app is never moved.
    @ObservationIgnored var draggedPhoto: URL? {
        didSet {
            // Decided once when the drag starts. The folder rows ask on every move of the pointer.
            dragCanMove = draggedPhoto.map { photo in
                session == nil && selected.count > 1 && selected.contains(photo)
                    ? canMove(photos.filter(selected.contains)) : canChangeLocation(of: photo)
            } ?? false
        }
    }
    @ObservationIgnored private var dragCanMove = false

    private struct Selection: Codable {
        let files: Set<URL>
        let active: URL?
        let anchor: URL?
        let gridLocation: GridLocation?

        func replacing(_ source: URL, with destination: URL?) -> Selection { replacing([source: destination]) }

        /// Renames or drops many photos in one pass over the selection.
        func replacing(_ changes: [URL: URL?]) -> Selection {
            func replacement(_ photo: URL) -> URL? {
                if let change = changes[photo] { return change }
                return photo
            }
            return Selection(
                files: Set(files.compactMap(replacement)),
                active: active.flatMap(replacement),
                anchor: anchor.flatMap(replacement),
                gridLocation: gridLocation.flatMap { location in
                    replacement(location.first).map { GridLocation(first: $0, offset: location.offset) }
                }
            )
        }
    }

    private struct WindowState: Codable {
        let folder: URL?
        let selection: Selection?
        let ascending: Bool
        let showHidden: Bool
        var sort: PhotoSort?
    }

    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex + 1 < history.count }
    var showingAscending: Bool { ascending }
    var viewedPhoto: URL? { session?.current }
    var folderPhotoCount: Int { allPhotos.count }

    init(
        defaults: UserDefaults = .standard,
        samples: URL? = Bundle.main.resourceURL?.appendingPathComponent("Samples", isDirectory: true),
        organization: PhotoOrganization? = nil,
        moveToTrash: @escaping @Sendable (URL) throws -> URL = { try SystemTrash.move($0) },
        watchesFolder: Bool = Browser.watchesFoldersByDefault
    ) {
        self.moveToTrash = moveToTrash
        self.watchesFolder = watchesFolder
        let testMode = defaults.bool(forKey: "ImagePreviewTestMode")
        let defaults = testMode ? nil : defaults
        self.defaults = defaults
        self.samples = samples.map(folderURL)
        if let samples = self.samples {
            // Every spelling a path into the samples can have, worked out once.
            var prefixes: Set<String> = []
            for path in [organizationPath(samples), samples.path, samples.standardizedFileURL.path] {
                let lower = path.lowercased().hasSuffix("/") ? path.lowercased() : path.lowercased() + "/"
                prefixes.insert(lower)
                if lower.hasPrefix("/private/") { prefixes.insert(String(lower.dropFirst("/private".count))) }
            }
            samplePrefixes = Array(prefixes)
        }
        self.organization = organization ?? PhotoOrganization.shared(testMode: testMode)

        let restored = defaults?.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(WindowState.self, from: $0) }
        ascending = restored?.ascending ?? true
        sort = restored?.sort ?? .name
        showHidden = restored?.showHidden ?? false
        roots = [disk] + [self.samples].compactMap { $0 }
        favorites = (defaults?.stringArray(forKey: Self.favoritesKey) ?? []).map { folderURL(URL(fileURLWithPath: $0)) }

        organizationUpdates = Task { [weak self, organization = self.organization, organizationOrigin] in
            for await update in await organization.changes() where update.origin != organizationOrigin {
                guard let self, !Task.isCancelled else { return }
                await self.applyOrganizationChange(update.change)
            }
        }
        reveal(FileManager.default.homeDirectoryForCurrentUser)
        if let location = restored?.folder {
            let location = folderURL(location)
            memories[location] = restored?.selection
            launchFolder = location
            open(location)
        } else if let samples = self.samples {
            open(samples.appendingPathComponent("Mountains", isDirectory: true))
        }
        updateVolumes()
    }

    deinit {
        organizationUpdates?.cancel()
        openedPhotoRatingRequest?.cancel()
    }

    func folderName(_ url: URL) -> String {
        if url == disk { return diskName }
        return volumeNames[url] ?? url.lastPathComponent
    }

    var visibleFolders: [(url: URL, depth: Int)] {
        let rootSet = Set(roots)
        var result: [(url: URL, depth: Int)] = []
        func append(_ url: URL, depth: Int) {
            result.append((url, depth))
            guard expanded.contains(url) else { return }
            for child in treeChildren(of: url) where !rootSet.contains(child) {
                append(child, depth: depth + 1)
            }
        }
        for root in roots { append(root, depth: 0) }
        return result
    }

    func canExpand(_ url: URL) -> Bool {
        children[url]?.isEmpty != true || revealedChildren[url] != nil
    }

    private func treeChildren(of url: URL) -> [URL] {
        let folders = children[url] ?? []
        guard let revealed = revealedChildren[url], !folders.contains(revealed) else { return folders }
        return (folders + [revealed]).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    func path(to directory: URL) -> [URL] {
        let components = folderURL(directory).pathComponents
        var path: [URL] = []
        for end in components.indices.reversed() {
            let component = URL(fileURLWithPath: NSString.path(withComponents: Array(components[...end])), isDirectory: true)
            path.append(component)
            if roots.contains(component) { break }
        }
        return path.reversed()
    }

    func toggle(_ url: URL) {
        // The tree stays where the person put it.
        treeCenterTarget = nil
        if expanded.remove(url) != nil {
            for key in Array(childTasks.keys) where path(to: key).contains(url) {
                childTasks.removeValue(forKey: key)?.cancel()
            }
        } else {
            expanded.insert(url)
            for item in visibleFolders where expanded.contains(item.url) { loadChildren(item.url) }
        }
    }

    /// The tree has shown the folder's row in its middle.
    func treeCentered(_ url: URL) {
        if treeCenterTarget == url { treeCenterTarget = nil }
    }

    private func reveal(_ directory: URL) {
        for parent in path(to: folderURL(directory)).dropLast() {
            expanded.insert(parent)
            loadChildren(parent)
        }
    }

    private func loadChildren(_ url: URL) {
        guard children[url] == nil, childTasks[url] == nil else { return }
        let includeHidden = showHidden
        childTasks[url] = Task { [weak self, treeWork] in
            let folders = await treeWork.run { isCancelled in
                (try? FolderContents.read(url, includeHidden: includeHidden, includePhotos: false, isCancelled: isCancelled))?.folders
            }
            guard !Task.isCancelled, let self else { return }
            self.childTasks.removeValue(forKey: url)
            if let folders {
                self.children[url] = folders
                guard self.expanded.contains(url) else { return }
                for child in folders where self.expanded.contains(child) && !self.roots.contains(child) {
                    self.loadChildren(child)
                }
            }
        }
    }

    private func invalidateVolume(_ url: URL) {
        let prefix = url.path.hasSuffix("/") ? url.path : url.path + "/"
        func belongsToVolume(_ item: URL) -> Bool {
            item == url || item.path.hasPrefix(prefix)
        }
        listings.invalidate(under: url)
        for key in Array(children.keys) where belongsToVolume(key) {
            children.removeValue(forKey: key)
        }
        for key in Array(childTasks.keys) where belongsToVolume(key) {
            childTasks.removeValue(forKey: key)?.cancel()
        }
        if let folder, belongsToVolume(folder) {
            folderRequest?.cancel()
            revealedChildren.removeAll()
        }
    }

    func updateVolumes(changed notificationURL: URL? = nil) {
        if let notificationURL {
            let url = folderURL(notificationURL)
            pendingVolumeChanges.insert(url)
            invalidateVolume(url)
        }
        volumesRequest?.cancel()
        volumesRequest = Task { [weak self, volumeWork] in
            let volumes = await volumeWork.run { _ in
                let keys: [URLResourceKey] = [.volumeNameKey]
                let disk = URL(fileURLWithPath: "/", isDirectory: true)
                let name = (try? disk.resourceValues(forKeys: Set(keys)))?.volumeName
                let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
                let entries = urls.compactMap { url -> (URL, String)? in
                    let canonical = folderURL(url)
                    guard canonical != disk else { return nil }
                    return (canonical, (try? url.resourceValues(forKeys: Set(keys)))?.volumeName ?? url.lastPathComponent)
                }
                return (name, entries.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending })
            }
            guard !Task.isCancelled, let self, let volumes else { return }
            self.diskName = volumes.0 ?? "Startup Disk"
            let previous = Set(self.volumeNames.keys)
            self.volumeNames = Dictionary(volumes.1, uniquingKeysWith: { first, _ in first })
            self.roots = [self.disk] + self.volumeNames.keys.sorted {
                self.folderName($0).localizedStandardCompare(self.folderName($1)) == .orderedAscending
            }.filter { $0 != self.samples } + [self.samples].compactMap { $0 }
            // The first scan only learns which volumes exist. Treating them as changed would reload a folder that just opened.
            let appeared = self.volumesKnown ? previous.symmetricDifference(self.volumeNames.keys) : []
            if !self.volumesKnown, self.folderError != nil {
                self.refresh()
            } else if !self.volumesKnown, let folder = self.folder {
                // That folder was revealed while only the startup disk was a root.
                // On another volume its place in the tree now starts at the volume.
                self.reveal(folder)
                if self.loadedFolder == folder { self.revealInTree(folder) }
            }
            self.volumesKnown = true
            let changedVolumes = appeared.union(self.pendingVolumeChanges)
            self.pendingVolumeChanges.removeAll()
            for volume in changedVolumes { self.invalidateVolume(volume) }
            if !changedVolumes.isEmpty {
                let mountDirectory = URL(fileURLWithPath: "/Volumes", isDirectory: true)
                self.childTasks.removeValue(forKey: mountDirectory)?.cancel()
                self.children.removeValue(forKey: mountDirectory)
                if self.expanded.contains(mountDirectory) { self.loadChildren(mountDirectory) }
            }
            for root in self.roots where changedVolumes.contains(root) && self.expanded.contains(root) {
                self.loadChildren(root)
            }
            if let folder = self.folder,
               changedVolumes.contains(where: { folder == $0 || folder.path.hasPrefix($0.path + "/") }) {
                self.refresh()
            }
        }
    }

    func setShowHidden(_ value: Bool) {
        guard value != showHidden else { return }
        showHidden = value
        for task in childTasks.values { task.cancel() }
        childTasks.removeAll()
        children.removeAll()
        for directory in roots where expanded.contains(directory) { loadChildren(directory) }
        refresh()
        saveState()
    }

    func openSamples() {
        guard let samples else { return }
        open(samples.appendingPathComponent("Mountains", isDirectory: true))
    }

    func refresh() {
        guard let folder else { return }
        if expanded.contains(folder) {
            childTasks.removeValue(forKey: folder)?.cancel()
            children.removeValue(forKey: folder)
        }
        open(folder, record: false, force: true, keepViewer: session?.isExternal == true)
    }

    func didExportCopy(_ copy: URL) { didChangeFiles(in: copy.deletingLastPathComponent()) }

    /// A copy made next to its photo. The grid shows it and selects it, as Finder does with a duplicate.
    func didDuplicate(as copy: URL) { didChangeFiles(in: copy.deletingLastPathComponent(), selecting: copy.lastPathComponent) }

    /// Whether these photos can go to the Trash: they are listed in the grid and are not bundled samples.
    func canTrash(_ photos: [URL]) -> Bool {
        session == nil && !photos.isEmpty && photos.allSatisfy { photoIndices[$0] != nil && !isSample($0) }
    }

    /// Whether a command may move or rename these photos together. The rules are those of the Trash.
    func canMove(_ photos: [URL]) -> Bool { canTrash(photos) }

    /// A file in the Trash and the place it was taken from, which is what putting it back needs.
    struct TrashedFile: Sendable {
        let original: URL
        let trashed: URL
    }

    /// What a step on several files did, and the first reason one of them was left out.
    struct FileOutcome<Item: Sendable>: Sendable {
        var done: [Item] = []
        var failure: String?
    }

    /// Moves the photos to the Trash, where Finder can put them back. The grid then selects the photo that followed them.
    func trash(_ doomed: [URL]) async -> FileOutcome<TrashedFile> {
        guard canTrash(doomed) else { return FileOutcome() }
        let gone = Set(doomed)
        let positions = doomed.compactMap { photoIndices[$0] }
        let following = positions.max().flatMap { last in photos[(last + 1)...].first { !gone.contains($0) } }
        let preceding = positions.min().flatMap { first in photos[..<first].last { !gone.contains($0) } }
        return await trashFiles(doomed, withVideos: true, selecting: (following ?? preceding)?.lastPathComponent)
    }

    /// Moves any files to the Trash, also ones the grid does not list, such as a copy that an undo takes back.
    /// With `withVideos` the video of a Live Photo goes with its photo.
    func trashFiles(_ doomed: [URL], withVideos: Bool = false, selecting: String? = nil) async -> FileOutcome<TrashedFile> {
        let outcome = await Task.detached(priority: .userInitiated) { [moveToTrash] in
            var outcome = FileOutcome<TrashedFile>()
            for photo in doomed {
                do {
                    let video = withVideos ? LivePhoto.video(of: photo) : nil
                    outcome.done.append(TrashedFile(original: photo, trashed: try moveToTrash(photo)))
                    if let video { outcome.done.append(TrashedFile(original: video, trashed: try moveToTrash(video))) }
                } catch {
                    outcome.failure = outcome.failure ?? error.localizedDescription
                }
            }
            return outcome
        }.value
        filesChanged(in: doomed.map { $0.deletingLastPathComponent() }, selecting: selecting)
        return outcome
    }

    /// Puts files back where they were taken from. A place that is taken again is left alone.
    func restore(_ files: [TrashedFile]) async -> FileOutcome<URL> {
        let outcome = await Task.detached(priority: .userInitiated) {
            var outcome = FileOutcome<URL>()
            for file in files {
                do {
                    try moveWithoutReplacing(file.trashed, to: file.original)
                    outcome.done.append(file.original)
                } catch {
                    outcome.failure = outcome.failure ?? error.localizedDescription
                }
            }
            return outcome
        }.value
        filesChanged(in: files.map { $0.original.deletingLastPathComponent() }, selecting: outcome.done.first?.lastPathComponent)
        return outcome
    }

    /// Puts `replacement` in the place of `photo` and moves `photo` to the Trash. Returns where the photo went,
    /// so the two can be swapped back. The photo stays if the replacement cannot take its place.
    func replace(_ photo: URL, with replacement: URL) async throws -> TrashedFile {
        let rating = rating(of: photo)
        let displaced = try await Task.detached(priority: .userInitiated) { [moveToTrash] in
            let trashed = try moveToTrash(photo)
            do {
                try moveWithoutReplacing(replacement, to: photo)
            } catch {
                try? moveWithoutReplacing(trashed, to: photo)
                throw error
            }
            return TrashedFile(original: photo, trashed: trashed)
        }.value
        // The rating belongs to the photo, whichever file now stands for it.
        if rating != .unrated { try? await setRating(rating, for: photo) }
        listings.invalidate(under: photo.deletingLastPathComponent())
        photoRevision += 1
        return displaced
    }

    /// Moves or renames a photo. Its rating goes with it and other windows hear of the change.
    /// The video of a Live Photo follows under the photo's new name. If it cannot, the photo goes back.
    /// `expecting` is the file as the user saw it when confirming. A file that changed since is left alone.
    /// Returns the move of the video, so an undo takes back exactly the files this step moved and does not
    /// look for a video again in the place the photo went to.
    @discardableResult
    func relocate(
        _ photo: URL, to destination: URL, expecting: PhotoFileSelection? = nil, takingVideo: Bool = true
    ) async throws -> (from: URL, to: URL)? {
        let video = takingVideo ? await Task.detached(priority: .userInitiated) { LivePhoto.video(of: photo) }.value : nil
        try await relocateFile(photo, to: destination, expecting: expecting)
        guard let video else { return nil }
        let videoDestination = destination.deletingPathExtension().appendingPathExtension(video.pathExtension)
        do {
            try await relocateFile(video, to: videoDestination)
        } catch {
            try? await relocateFile(destination, to: photo)
            throw PhotoOrganizationError.livePhotoVideo
        }
        return (video, videoDestination)
    }

    private func relocateFile(_ file: URL, to destination: URL, expecting: PhotoFileSelection? = nil) async throws {
        let selection: PhotoFileSelection
        if let expecting {
            selection = expecting
        } else {
            selection = try await organization.selectFile(file)
        }
        let folder = destination.deletingLastPathComponent()
        let change: PhotoLocationChange
        if organizationPath(file.deletingLastPathComponent()) == organizationPath(folder) {
            // The new name without the file's own extension. A name with a dot in it is not cut at that dot.
            let name = destination.lastPathComponent
            let suffix = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
            let stem = suffix.isEmpty ? name : name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : PhotoFileSelection.nameStem(of: destination)
            change = try await organization.rename(selection, to: stem, origin: organizationOrigin)
        } else {
            guard file.lastPathComponent == destination.lastPathComponent else { throw PhotoOrganizationError.unavailable }
            change = try await organization.move(selection, to: folder, origin: organizationOrigin)
        }
        await applyOrganizationChange(.location(change))
    }

    /// Runs a step on many files and reads the folder once at its end, not after each file.
    func batch<Result>(_ work: () async throws -> Result) async rethrows -> Result {
        batchDepth += 1
        defer {
            batchDepth -= 1
            if batchDepth == 0 {
                // The remembered selections follow all the moved photos in one pass, not once per photo.
                for (path, changes) in batchReplacements {
                    for directory in Array(memories.keys) where organizationPath(directory) == path {
                        memories[directory] = memories[directory]?.replacing(changes)
                    }
                }
                batchReplacements = [:]
                batchRemembered = false
                if batchNeedsReload, let folder {
                    batchNeedsReload = false
                    loadedFolder = nil
                    pendingSelection = nil
                    open(folder, record: false, force: true)
                }
            }
        }
        return try await work()
    }

    /// Files appeared or went away in these folders. The grid is read again if it shows one of them.
    func filesChanged(in directories: [URL], selecting: String? = nil) {
        var seen: Set<String> = []
        for directory in directories where seen.insert(organizationPath(directory)).inserted {
            didChangeFiles(in: directory, selecting: selecting)
        }
    }

    /// Reads the open folder again after files in `directory` changed. The selection is kept,
    /// or moves to the photo named `selecting` when the folder lists it.
    private func didChangeFiles(in directory: URL, selecting: String? = nil) {
        let destination = folderURL(directory)
        listings.invalidate(under: destination)
        LivePhotoBadges.shared.forget()
        if isSearching, loadedFolder != nil {
            // The results may hold files of any subfolder. The names are read again, and the results stay
            // on screen until the new ones are complete.
            if let selecting { pendingSelection = selecting }
            searchTreeChanged()
            return
        }
        guard let folder,
              organizationPath(folder.resolvingSymlinksInPath()) == organizationPath(destination.resolvingSymlinksInPath()) else { return }

        // The watcher may read the folder before this request does, so the photo to select waits
        // for whichever read lists it first.
        if let selecting { pendingSelection = selecting }
        // A read that is under way finishes, and one more follows it. Starting over on every event would
        // never finish while files keep arriving, as during a long copy into the folder.
        if refreshRunning {
            refreshAgain = true
            refreshAgainSelecting = selecting ?? refreshAgainSelecting
            return
        }
        refreshRunning = true
        let includeHidden = showHidden
        let currentRequest = folderRequest
        exportRefresh = Task { [weak self] in
            await currentRequest?.value
            await self?.readAgain(folder, includeHidden: includeHidden, selecting: selecting)
            guard let self else { return }
            self.refreshRunning = false
            guard self.refreshAgain else { return }
            let next = self.refreshAgainSelecting
            self.refreshAgain = false
            self.refreshAgainSelecting = nil
            if !Task.isCancelled { self.didChangeFiles(in: folder, selecting: next) }
        }
    }

    private func readAgain(_ folder: URL, includeHidden: Bool, selecting: String?) async {
        guard !Task.isCancelled else { return }
        let result = await listings.read(folder, includeHidden: includeHidden, force: true)
        guard !Task.isCancelled, loadedFolder == folder, !isSearching, case let .success(contents) = result else { return }
        let ordered = await order(contents.photos, in: folder)
        guard !Task.isCancelled, loadedFolder == folder, !isSearching else { return }
        let selection = currentSelection
        children[folder] = contents.folders
        listedPhotos = contents.photos
        allPhotos = ascending ? ordered : ordered.reversed()
        let matching = filteredPhotos
        let target = pendingSelection.flatMap { name in matching.first { $0.lastPathComponent == name } }
        let changed = matching != photos
        if changed {
            lastGridClick = nil
            replacePhotos(matching)
            if target == nil { restoreSelection(selection) }
        }
        if let target {
            pendingSelection = nil
            select(target)
            scrollTarget = target
        } else if selecting != nil, pendingSelection == selecting {
            // The command's own read did not find its photo, so it is not coming.
            pendingSelection = nil
        }
        if changed || target != nil { saveState() }
    }

    /// Files changed somewhere under the open folder. While a search is shown, the names are read again in the
    /// background and swapped in when complete, so the results, the selection and the scroll position stay.
    private func searchTreeChanged() {
        guard isSearching, searchIndex != nil, let root = loadedFolder else {
            // Nothing on screen comes from the index, so the next search simply reads the names again.
            indexRefresh?.cancel()
            indexRefresh = nil
            searchIndex?.cancel()
            searchIndex = nil
            return
        }
        if indexRefresh != nil {
            // A walk that has started may have passed the changed folder already, so another follows it.
            if indexWalkStarted { indexRefreshAgain = true }
            return
        }
        indexWalkStarted = false
        indexRefreshAgain = false
        let hidden = showHidden
        // A tree that changes all the time, such as a home folder, is not walked back to back.
        let pause = max(Duration.milliseconds(400), indexWalkTime * 2)
        indexRefresh = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self else { return }
            self.indexWalkStarted = true
            let started = ContinuousClock.now
            let fresh = PhotoNameIndex(root: root, includeHidden: hidden)
            while !fresh.isComplete {
                try? await Task.sleep(for: .milliseconds(40))
                if Task.isCancelled {
                    fresh.cancel()
                    return
                }
            }
            self.indexWalkTime = ContinuousClock.now - started
            self.indexRefresh = nil
            self.searchIndex?.cancel()
            guard self.isSearching, self.loadedFolder == root, self.showHidden == hidden else {
                fresh.cancel()
                self.searchIndex = nil
                return
            }
            self.searchIndex = fresh
            self.runSearch(keepingResults: true)
            if self.indexRefreshAgain { self.searchTreeChanged() }
        }
    }

    /// Follows the files of the folder the grid shows, so a change made in another app appears without Refresh.
    private func watch(_ folder: URL?) {
        guard watchesFolder, folder != watchedFolder else { return }
        watchedFolder = folder
        watcher = folder.flatMap { folder in
            FolderWatcher(folder) { [weak self] change in
                Task { @MainActor [weak self] in self?.folderChanged(change, in: folder) }
            }
        }
    }

    private func folderChanged(_ change: FolderChange, in directory: URL) {
        guard loadedFolder == directory, folder == directory else { return }
        if batchDepth > 0 {
            // A command on many files reads the folder once when it ends, not for every file it moves.
            if change.listing { batchNeedsReload = true }
            return
        }
        // The index of names is out of date.
        if change.listing || change.deeper { searchTreeChanged() }
        if change.listing, !isSearching {
            // A folder that went away is read through the normal path, which reports it as unavailable.
            if FileManager.default.fileExists(atPath: directory.path) { didChangeFiles(in: directory) } else { refresh() }
        }
        // A rating given in another program is an attribute of the file. Only the files that were written are read.
        if !change.attributes.isEmpty {
            Task { [weak self, organization] in
                guard let changes = try? await organization.ratings(in: directory, named: change.attributes) else { return }
                self?.showRatings(changes, in: directory)
            }
        }
        // A photo written in place keeps its row in the grid and is drawn again from the new file.
        if !change.modified.isEmpty, photos.contains(where: { change.modified.contains($0.lastPathComponent) }) {
            photoRevision += 1
        }
    }

    func open(
        _ directory: URL, record: Bool = true, force: Bool = false, keepViewer: Bool = false, centerInTree: Bool = true
    ) {
        let url = folderURL(directory)
        if folder == url, record { return }
        if folder != url { treeCenterTarget = centerInTree ? url : nil }
        if folder != url {
            // A search belongs to the folder it was typed in.
            setSearchText("")
            endSearch()
            indexRefresh?.cancel()
            indexRefresh = nil
            searchIndex?.cancel()
            searchIndex = nil
        }
        searchTask?.cancel()
        searchRunning = false
        // The ratings of the folder that is being left are no longer waited for.
        ratingsTask?.cancel()
        refreshAgain = false
        refreshAgainSelecting = nil
        if openedPhotoReveal?.folder != url { openedPhotoReveal = nil }
        if launchFolder != url { launchFolder = nil }
        rememberSelection()
        if record {
            history = Array(history.prefix(historyIndex + 1)) + [url]
            historyIndex = history.count - 1
        }
        folderRequest?.cancel()
        exportRefresh?.cancel()
        reveal(url)
        revealedChildren.removeAll()
        folder = url
        loadedFolder = nil
        pendingSelection = nil
        loading = true
        folderError = nil
        allPhotos = []
        listedPhotos = []
        sortRequest?.cancel()
        folderRatings = ratingMemories[url] ?? FolderRatings()
        ratingFilter = ratingFilters[url] ?? .all
        ratingError = nil
        hasRatingSnapshot = false
        ratingRequestID += 1
        photos = []
        photoIndices.removeAll()
        selected = []
        active = nil
        anchor = nil
        gridLocation = nil
        gridRestore = nil
        lastGridClick = nil
        if !keepViewer { session = nil }
        photoRevision += 1
        let includeHidden = showHidden
        // A folder whose listing is still in memory is shown in this same update, with no loading state in between.
        if !force, ratingFilter == .all, let contents = listings.cached(url, includeHidden: includeHidden),
           let ordered = knownOrder(of: contents.photos, in: url) {
            launchFolder = nil
            show(contents, ordered: ordered, in: url)
            folderRequest = Task { [weak self] in await self?.reloadRatings(for: url) }
            return
        }
        folderRequest = Task { [weak self, listings] in
            let result = await listings.read(url, includeHidden: includeHidden, force: force)
            guard !Task.isCancelled, let self, let result else { return }
            let atLaunch = self.launchFolder == url
            self.launchFolder = nil
            switch result {
            case let .success(contents):
                let ordered = await self.order(contents.photos, in: url)
                guard !Task.isCancelled else { return }
                if self.ratingFilter == .all {
                    // Ratings normally arrive together with the photos, so badges and stars do not pop in after
                    // the grid. A ratings store that takes longer must not hold the photos back.
                    let ratings = Task { await self.reloadRatings(for: url) }
                    self.ratingsTask = ratings
                    await self.wait(for: ratings, atMost: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    self.show(contents, ordered: ordered, in: url)
                } else {
                    // A rating filter cannot list anything without ratings.
                    repeat {
                        await self.reloadRatings(for: url)
                        guard !Task.isCancelled else { return }
                    } while self.ratingFilter != .all && !self.hasRatingSnapshot
                    self.show(contents, ordered: ordered, in: url)
                    if !self.hasRatingSnapshot { await self.reloadRatings(for: url) }
                }
            case let .failure(error):
                // The remembered folder was deleted or moved: start in the nearest folder that is left.
                if atLaunch, error == .unavailable,
                   let parent = await self.treeWork.run({ _ in nearestExistingParent(of: url) }) {
                    guard !Task.isCancelled, self.folder == url else { return }
                    self.history = []
                    self.historyIndex = -1
                    self.open(parent, keepViewer: self.session?.isExternal == true)
                    return
                }
                guard !Task.isCancelled else { return }
                self.openedPhotoReveal = nil
                self.children.removeValue(forKey: url)
                self.childTasks.removeValue(forKey: url)?.cancel()
                self.folderError = error.rawValue
                self.loading = false
                self.saveState()
            }
        }
    }

    /// Keeps the folders on the way from a root to this folder in the tree, also those a listing would hide.
    private func revealInTree(_ url: URL) {
        let path = path(to: url)
        revealedChildren = Dictionary(uniqueKeysWithValues: zip(path, path.dropFirst()))
    }

    /// The photos in the chosen order when no file has to be read for it: by name, or as ordered a moment ago.
    private func knownOrder(of listed: [URL], in folder: URL) -> [URL]? {
        if sort == .name { return listed }
        guard let memo = orderMemo, memo.folder == folder, memo.sort == sort, memo.listed == listed else { return nil }
        return memo.ordered
    }

    private func order(_ listed: [URL], in folder: URL) async -> [URL] {
        if let known = knownOrder(of: listed, in: folder) { return known }
        let sort = sort
        guard let ordered = await sortWork.run({ isCancelled in PhotoOrdering.order(listed, by: sort, isCancelled: isCancelled) }) else {
            return listed
        }
        orderMemo = (folder, sort, listed, ordered)
        return ordered
    }

    /// Called with every change of the search field.
    func setSearch(_ text: String) {
        guard text != searchText else { return }
        let wasSearching = isSearching
        // The folder's own selection is kept for the return from the search.
        if !wasSearching, !PhotoNameIndex.tokens(text).isEmpty { rememberSelection() }
        setSearchText(text)
        guard let folder else { return }
        if isSearching {
            // A folder that is still loading starts the search itself once it is listed.
            if loadedFolder == folder { runSearch() }
        } else if wasSearching {
            endSearch()
            open(folder, record: false)
        }
    }

    /// Shows the photo's own folder with the photo selected, and ends the search.
    func showInFolder(_ photo: URL) {
        setSearchText("")
        endSearch()
        revealOpenedPhoto(photo, selected: [photo])
    }

    /// With `keepingResults` the names were read again for the results on screen: the grid changes only
    /// if the matches did.
    private func runSearch(keepingResults: Bool = false) {
        guard let root = loadedFolder ?? folder else { return }
        let tokens = PhotoNameIndex.tokens(searchText)
        guard !tokens.isEmpty else { return }
        if searchIndex?.root != root || searchIndex?.includeHidden != showHidden {
            indexRefresh?.cancel()
            indexRefresh = nil
            searchIndex?.cancel()
            searchIndex = PhotoNameIndex(root: root, includeHidden: showHidden)
        }
        guard let index = searchIndex else { return }
        searchTask?.cancel()
        searchRunning = !index.isComplete
        let current = keepingResults && showsSearchResults ? listedPhotos : nil
        searchTask = Task { [weak self, searchWork] in
            var shown = current
            while !Task.isCancelled {
                // Read before the search, so a walk that ends in between is searched once more.
                let complete = index.isComplete
                guard let results = await searchWork.run({ _ in index.search(tokens, limit: Browser.searchLimit) }),
                      !Task.isCancelled, let self else { return }
                if results.photos != shown {
                    shown = results.photos
                    await self.showSearch(results, in: root)
                    guard !Task.isCancelled else { return }
                }
                if self.searchTotal != results.total { self.searchTotal = results.total }
                if self.searchTruncated != results.truncated { self.searchTruncated = results.truncated }
                if complete {
                    if self.searchRunning { self.searchRunning = false }
                    // A photo a command asked to select is not among the matches, so it is not coming.
                    if keepingResults { self.pendingSelection = nil }
                    return
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func showSearch(_ results: PhotoNameIndex.Results, in root: URL) async {
        let ordered = await order(results.photos, in: root)
        guard !Task.isCancelled, isSearching, folder == root else { return }
        let selection = currentSelection
        showsSearchResults = true
        listedPhotos = results.photos
        allPhotos = ascending ? ordered : ordered.reversed()
        lastGridClick = nil
        replacePhotos(allPhotos)
        if let target = pendingSelection.flatMap({ name in allPhotos.first { $0.lastPathComponent == name } }) {
            pendingSelection = nil
            select(target)
            scrollTarget = target
        } else if selection.files.contains(where: { photoIndices[$0] != nil }) {
            restoreSelection(Selection(files: selection.files, active: selection.active, anchor: selection.anchor, gridLocation: nil))
        } else {
            // Nothing selected is left among the matches: the first match is selected, so the preview shows it.
            restoreSelection(nil)
        }
        loadSearchRatings(for: results.photos)
    }

    /// Reads the ratings of the matches that have none read yet. It runs beside the search and never holds it up.
    /// Only the matching files are read, grouped by folder, and the badges are published in a few steps.
    private func loadSearchRatings(for photos: [URL]) {
        searchRatingsTask?.cancel()
        let known = searchRatingsRead
        searchRatingsTask = Task { [weak self, organization] in
            let folders = await Task.detached(priority: .utility) { () -> [(folder: URL, paths: [String: String])] in
                var folders: [String: (folder: URL, paths: [String: String])] = [:]
                for photo in photos {
                    let path = photo.path
                    guard !known.contains(path) else { continue }
                    let folder = photo.deletingLastPathComponent()
                    folders[folder.path, default: (folder, [:])].paths[photo.lastPathComponent] = path
                }
                return Array(folders.values)
            }.value
            var rated: [String: PhotoRating] = [:]
            var read: [String] = []
            for (index, entry) in folders.enumerated() {
                if Task.isCancelled { break }
                let ratings = (try? await organization.ratings(in: entry.folder, named: Set(entry.paths.keys))) ?? [:]
                for (name, path) in entry.paths {
                    read.append(path)
                    if let rating = ratings[name], rating != .unrated { rated[path] = rating }
                }
                if index % 64 == 63 {
                    self?.publishSearchRatings(rated, read: read)
                    rated = [:]
                    read = []
                }
            }
            self?.publishSearchRatings(rated, read: read)
        }
    }

    private func publishSearchRatings(_ rated: [String: PhotoRating], read: [String]) {
        guard isSearching, !read.isEmpty else { return }
        searchRatingsRead.formUnion(read)
        // Assigned only when a badge changes, since every visible cell reads these.
        if !rated.isEmpty { searchRatings.merge(rated) { _, new in new } }
    }

    func setSort(_ value: PhotoSort) {
        guard value != sort else { return }
        sort = value
        saveState()
        guard let folder = loadedFolder else { return }
        let listed = listedPhotos
        sortRequest?.cancel()
        sortRequest = Task { [weak self] in
            guard let self else { return }
            let ordered = await self.order(listed, in: folder)
            guard !Task.isCancelled, self.loadedFolder == folder, self.sort == value, self.listedPhotos == listed else { return }
            self.allPhotos = self.ascending ? ordered : ordered.reversed()
            self.lastGridClick = nil
            self.replacePhotos(self.filteredPhotos)
            self.scrollTarget = self.active
        }
    }

    private func show(_ contents: FolderContents, ordered: [URL], in url: URL) {
        children[url] = contents.folders
        revealInTree(url)
        loadedFolder = url
        watch(url)
        if isSearching {
            // The folder was read again while a search is shown: the grid goes straight to the new results.
            loading = false
            runSearch()
            return
        }
        showsSearchResults = false
        listedPhotos = contents.photos
        allPhotos = ascending ? ordered : ordered.reversed()
        let reveal = openedPhotoReveal?.selection
        openedPhotoReveal = nil
        if let reveal {
            _ = clearRatingFilterHiding(reveal.files, in: url)
        }
        replacePhotos(filteredPhotos)
        restoreSelection(reveal ?? memories[url])
        loading = false
        saveState()
    }

    private func replacePhotos(_ photos: [URL]) {
        self.photos = photos
        photoIndices = Dictionary(photos.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    func position(of url: URL) -> Int? { photoIndices[url] }

    /// Whether a photo can be opened in the editor: the viewed photo, or one listed in the current folder.
    func canEdit(_ photo: URL?) -> Bool {
        guard let photo else { return false }
        return viewedPhoto.map { $0 == photo } ?? (photoIndices[photo] != nil)
    }

    func rating(of photo: URL) -> PhotoRating {
        if session?.isExternal == true, viewedPhoto == photo { return openedPhotoRatings[photo] }
        // A search lists photos of many folders, and a rating is looked up by name within its own folder.
        if isSearching { return searchRatings[photo.path] ?? .unrated }
        return folderRatings[photo]
    }

    private var openedPhotoFolder: URL? { openedPhotoFolder(in: session) }

    private func openedPhotoFolder(in session: ViewerSession?) -> URL? {
        guard let session, session.isExternal else { return nil }
        return folderURL(session.current.deletingLastPathComponent())
    }

    private func reloadOpenedPhotoRatings() {
        openedPhotoRatingRequest?.cancel()
        openedPhotoRatings = FolderRatings()
        guard let folder = openedPhotoFolder else { return }
        openedPhotoRatingRequest = Task { [weak self, organization] in
            let ratings = try? await organization.ratings(in: folder)
            guard !Task.isCancelled else { return }
            self?.openedPhotoRatings = ratings ?? FolderRatings()
        }
    }

    func setRatingFilter(_ filter: PhotoRatingFilter) {
        guard let folder, filter != ratingFilter else { return }
        ratingFilters[folder] = filter == .all ? nil : filter
        ratingFilter = filter
        if filter == .all || hasRatingSnapshot { applyRatingFilter() }
    }

    func setRating(_ rating: PhotoRating, for photo: URL) async throws {
        try await organization.setRating(rating, for: photo, origin: organizationOrigin)
        // The one changed rating is shown as it is. The folder is not read again for it.
        showRatings([photo.lastPathComponent: rating], in: photo.deletingLastPathComponent(), photo: photo)
    }

    /// Takes over the ratings of a few files of one folder wherever that folder is on screen.
    private func showRatings(_ changes: [String: PhotoRating], in directory: URL, photo: URL? = nil) {
        guard !changes.isEmpty else { return }
        let path = organizationPath(directory)
        if openedPhotoFolder.map(organizationPath) == path { reloadOpenedPhotoRatings() }
        if isSearching {
            let shown = photo.map { [$0] } ?? photos.filter {
                changes[$0.lastPathComponent] != nil && organizationPath($0.deletingLastPathComponent()) == path
            }
            for photo in shown {
                guard let rating = changes[photo.lastPathComponent] else { continue }
                searchRatings[photo.path] = rating == .unrated ? nil : rating
                searchRatingsRead.insert(photo.path)
            }
        }
        guard let folder, organizationPath(folder) == path else {
            forgetRatings(in: [path])
            return
        }
        // Before the first ratings of the folder arrive there is nothing to change. They will include these.
        guard hasRatingSnapshot else { return }
        folderRatings.merge(changes)
        forgetRatings(in: [path])
        ratingMemories[folder] = folderRatings
        if loadedFolder == folder, ratingFilter != .all { applyRatingFilter() }
    }

    func canChangeLocation(of photo: URL) -> Bool {
        guard photo == viewedPhoto || (session == nil && selected == [photo]) else { return false }
        return !isSample(photo)
    }

    /// The bundled samples live inside the app, where no file is moved, renamed or removed.
    private func isSample(_ photo: URL) -> Bool {
        guard !samplePrefixes.isEmpty else { return false }
        // The grid's paths come from a folder listing, so they hold no `..` to resolve. Comparing them
        // as text keeps a menu over thousands of selected photos quick.
        let path = photo.path.lowercased()
        return samplePrefixes.contains { path.hasPrefix($0) }
    }

    /// Whether dropping the dragged photo on a folder would move it there.
    func canMoveDraggedPhoto(to destination: URL) -> Bool {
        guard let photo = draggedPhoto, dragCanMove else { return false }
        return folderURL(photo.deletingLastPathComponent()) != folderURL(destination)
    }

    func prepareLocationChange(for photo: URL) async throws -> PhotoFileSelection {
        try await organization.selectFile(photo)
    }

    func confirmLocationChange(_ prompt: PhotoFilePrompt, name: String) async throws {
        let change: PhotoLocationChange
        switch prompt {
        case let .rename(photo):
            change = try await organization.rename(photo, to: name, origin: organizationOrigin)
        case let .move(photo, destination):
            change = try await organization.move(photo, to: destination, origin: organizationOrigin)
        }
        await applyOrganizationChange(.location(change))
    }

    private func reloadRatings(for folder: URL) async {
        ratingRequestID += 1
        let id = ratingRequestID
        let ratings = try? await organization.ratings(in: folder)
        guard !Task.isCancelled, id == ratingRequestID, self.folder == folder else { return }
        folderRatings = ratings ?? FolderRatings()
        if ratingMemories.count > 64 { ratingMemories.removeAll() }
        ratingMemories[folder] = ratings
        ratingError = ratings == nil ? PhotoOrganizationError.ratingStorage.errorDescription : nil
        hasRatingSnapshot = true
        if loadedFolder == folder, ratingFilter != .all { applyRatingFilter() }
    }

    /// Returns when the task finishes or the time is up, whichever comes first. The task keeps running.
    private func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let first = FirstToFinish(continuation)
            Task { await task.value; first.finished() }
            Task { try? await Task.sleep(for: limit); first.finished() }
        }
    }

    /// Ratings in these folders changed, so what was remembered for them is no longer shown on a return.
    private func forgetRatings(in paths: Set<String>) {
        ratingMemories = ratingMemories.filter { !paths.contains(organizationPath($0.key)) }
    }

    private func applyRatingFilter() {
        let matching = filteredPhotos
        guard matching != photos else { return }
        let memory = photos.isEmpty ? nil : currentSelection
        lastGridClick = nil
        replacePhotos(matching)
        restoreSelection(memory)
        saveState()
    }

    private var filteredPhotos: [URL] {
        guard !isSearching, hasRatingSnapshot, ratingError == nil else { return allPhotos }
        return ratingFilter.apply(to: allPhotos, ratings: folderRatings)
    }

    private func clearRatingFilterHiding(_ selection: Set<URL>, in directory: URL) -> Bool {
        guard case let .rating(rating) = ratingFilter,
              allPhotos.contains(where: { selection.contains($0) && (ratingError != nil || folderRatings[$0] != rating) })
        else { return false }
        ratingFilters.removeValue(forKey: directory)
        ratingFilter = .all
        return true
    }

    private func applyOrganizationChange(_ change: PhotoOrganizationChange) async {
        switch change {
        case let .rating(photo):
            // Another window rated the photo. Only that file is read.
            let directory = photo.deletingLastPathComponent()
            guard let changes = try? await organization.ratings(in: directory, named: [photo.lastPathComponent]) else {
                forgetRatings(in: [organizationPath(directory)])
                return
            }
            showRatings(changes, in: directory)
        case let .location(change):
            applyLocationChange(change)
        }
    }

    private func applyLocationChange(_ change: PhotoLocationChange) {
        let sourceFolder = folderURL(change.source.deletingLastPathComponent())
        let destinationFolder = folderURL(change.destination.deletingLastPathComponent())
        let sourcePath = organizationPath(sourceFolder)
        let destinationPath = organizationPath(destinationFolder)
        let isRename = sourcePath == destinationPath
        LivePhotoBadges.shared.forget()
        listings.invalidate(under: sourceFolder)
        if !isRename { listings.invalidate(under: destinationFolder) }
        forgetRatings(in: [sourcePath, destinationPath])
        // Foundation can standardize a folder to /tmp while listing its photos under /private/tmp.
        let oldPhoto = URL(fileURLWithPath: organizationPath(change.source), isDirectory: false)
        let newPhoto = URL(fileURLWithPath: organizationPath(change.destination), isDirectory: false)

        if session?.isExternal == true {
            let previousFolder = openedPhotoFolder
            session?.relocate(oldPhoto, to: newPhoto)
            if let previousFolder, previousFolder == openedPhotoFolder,
               [sourcePath, destinationPath].contains(organizationPath(previousFolder)) {
                reloadOpenedPhotoRatings()
            }
        }
        guard let folder else { return }
        let currentPath = organizationPath(folder)
        if currentPath == sourcePath, !isRename, viewedPhoto == oldPhoto { closeViewer() }
        if batchDepth > 0 {
            // The selection is remembered once and follows all the files when the command ends.
            if !batchRemembered {
                batchRemembered = true
                rememberSelection()
            }
            batchReplacements[sourcePath, default: [:]][oldPhoto] = isRename ? newPhoto : nil
        } else {
            rememberSelection()
            for directory in Array(memories.keys) where organizationPath(directory) == sourcePath {
                guard let memory = memories[directory] else { continue }
                memories[directory] = memory.replacing(oldPhoto, with: isRename ? newPhoto : nil)
            }
        }
        guard currentPath == sourcePath || currentPath == destinationPath else { return }

        var viewer = session
        if isRename, viewer?.isExternal == false { viewer?.relocate(oldPhoto, to: newPhoto) }
        if batchDepth > 0 {
            // A step on many files reads the folder once, when it ends.
            session = viewer
            batchNeedsReload = true
            return
        }
        loadedFolder = nil
        pendingSelection = nil
        open(folder, record: false, force: true)
        session = viewer
    }

    private func restoreSelection(_ memory: Selection?) {
        selected = (memory?.files ?? []).filter { photoIndices[$0] != nil }
        active = memory?.active.flatMap { selected.contains($0) ? $0 : nil } ?? photos.first { selected.contains($0) } ?? photos.first
        if memory?.files.isEmpty == true, memory?.active == nil {
            active = nil
        } else if selected.isEmpty, let active {
            selected = [active]
        }
        anchor = memory?.anchor.flatMap { photoIndices[$0] != nil ? $0 : nil } ?? active
        let location = memory?.gridLocation.flatMap { photoIndices[$0.first] != nil ? $0 : nil }
        restoreGrid(location ?? active.map { GridLocation(first: $0, offset: 0) })
    }

    private func restoreGrid(_ location: GridLocation?, revealOnly: Bool = false) {
        gridLocation = location
        gridRestore = location
        gridRevealOnly = revealOnly
        gridRestoreID += 1
    }

    var scrollTarget: URL? {
        get { gridRestore?.first }
        set { restoreGrid(newValue.map { GridLocation(first: $0, offset: 0) }, revealOnly: true) }
    }

    func recordScroll(first: URL, offset: Double) {
        guard loadedFolder == folder, photoIndices[first] != nil else { return }
        let location = GridLocation(first: first, offset: offset)
        guard location != gridLocation else { return }
        gridLocation = location
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.saveState()
        }
    }

    private func rememberSelection() {
        // The selection among search results is not the folder's own, which is kept for the return to it.
        guard let folder, loadedFolder == folder, !showsSearchResults else { return }
        memories[folder] = currentSelection
    }

    private var currentSelection: Selection {
        Selection(files: selected, active: active, anchor: anchor, gridLocation: gridLocation)
    }

    func isFavorite(_ folder: URL) -> Bool { favorites.contains(folderURL(folder)) }

    func addFavorite(_ folder: URL) {
        let folder = folderURL(folder)
        guard !favorites.contains(folder) else { return }
        favorites.append(folder)
        saveFavorites()
    }

    func removeFavorite(_ folder: URL) {
        let folder = folderURL(folder)
        guard favorites.contains(folder) else { return }
        favorites.removeAll { $0 == folder }
        saveFavorites()
    }

    private func saveFavorites() {
        // Saved at once and apart from the window state, so a favorite survives a crash and test mode keeps none.
        defaults?.set(favorites.map(\.path), forKey: Self.favoritesKey)
    }

    func saveState() {
        guard let defaults else { return }
        rememberSelection()
        // A photo opened from Finder is where the user is, so the next launch starts in its folder.
        let opened = session.flatMap { $0.isExternal ? openedPhotoLocation($0.current, selected: $0.returningSelection) : nil }
        let state = WindowState(
            folder: opened?.folder ?? folder, selection: opened?.selection ?? folder.flatMap { memories[$0] },
            ascending: ascending, showHidden: showHidden, sort: sort
        )
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.stateKey) }
    }

    func historyStep(_ delta: Int) {
        let destination = historyIndex + delta
        guard history.indices.contains(destination) else { return }
        historyIndex = destination
        open(history[destination], record: false)
    }

    func setAscending(_ value: Bool) {
        guard value != ascending else { return }
        ascending = value
        allPhotos.reverse()
        replacePhotos(photos.reversed())
        scrollTarget = active
        saveState()
    }

    func select(_ url: URL, modifiers: NSEvent.ModifierFlags = []) {
        guard let end = photoIndices[url] else { return }
        lastGridClick = nil
        if modifiers.contains(.shift), let anchor, let start = photoIndices[anchor] {
            selected = Set(photos[min(start, end)...max(start, end)])
            active = url
        } else if modifiers.contains(.command) {
            if selected.remove(url) != nil {
                if active == url { active = photos.first { selected.contains($0) } }
            } else {
                active = url
                selected.insert(url)
            }
            anchor = active
        } else {
            selected = [url]
            active = url
            anchor = url
        }
        scheduleSave()
    }

    func clickPhoto(_ url: URL, count: Int, modifiers: NSEvent.ModifierFlags) {
        guard photoIndices[url] != nil, session == nil else { return }
        if count == 2 {
            if let click = lastGridClick, click.photo == url {
                selected = click.files
                active = click.active
                anchor = click.anchor
            }
            lastGridClick = nil
            show(url)
        } else if count == 1 {
            let beforeClick = (url, selected, active, anchor)
            select(url, modifiers: modifiers)
            lastGridClick = beforeClick
        }
    }

    func moveSelection(_ delta: Int, modifiers: NSEvent.ModifierFlags) {
        if let active, let position = photoIndices[active] {
            let target = position + delta
            guard photos.indices.contains(target) else { return }
            select(photos[target], modifiers: modifiers)
        } else if let first = photos.first {
            select(first)
        }
        scrollTarget = active
    }

    func show(_ photo: URL? = nil) {
        guard session == nil, let photo = photo ?? active else { return }
        lastGridClick = nil
        session = ViewerSession(orderedPhotos: photos, selection: selected, opening: photo)
    }

    func showOpenedPhotos(_ photos: [URL]) {
        let photos = photos.map { URL(fileURLWithPath: organizationPath($0), isDirectory: false) }
        guard let opened = ViewerSession(openedPhotos: photos) else { return }
        lastGridClick = nil
        session = opened
        photoRevision += 1
        saveState()
    }

    func moveViewer(_ delta: Int) {
        session?.move(by: delta)
        if session?.isExternal == true { scheduleSave() }
    }

    func closeViewer() {
        guard let session else { return }
        let photo = session.current
        self.session = nil
        if session.isExternal {
            revealOpenedPhoto(photo, selected: session.returningSelection)
            return
        }
        if loading, let folder {
            memories[folder] = Selection(files: session.returningSelection, active: photo, anchor: anchor,
                                         gridLocation: GridLocation(first: photo, offset: 0))
            return
        }
        selected = session.returningSelection.filter { photoIndices[$0] != nil }
        active = photoIndices[photo] != nil ? photo : photos.first { selected.contains($0) } ?? photos.first
        if let active, selected.isEmpty { selected.insert(active) }
        if selected.count <= 1 || anchor.flatMap({ photoIndices[$0] }) == nil { anchor = active }
        scrollTarget = active
        saveState()
    }

    private func openedPhotoLocation(_ photo: URL, selected: Set<URL>) -> (folder: URL, selection: Selection) {
        let parent = folderURL(photo.deletingLastPathComponent())
        let path = organizationPath(parent)
        let directory = folder.flatMap { organizationPath($0) == path ? $0 : nil } ?? parent
        let selection = Selection(
            files: selected.filter { organizationPath($0.deletingLastPathComponent()) == path },
            active: photo, anchor: photo, gridLocation: GridLocation(first: photo, offset: 0)
        )
        return (directory, selection)
    }

    private func revealOpenedPhoto(_ photo: URL, selected: Set<URL>) {
        let (directory, selection) = openedPhotoLocation(photo, selected: selected)
        // The way back from a photo opened in Finder or found by a search shows where its folder is.
        treeCenterTarget = directory
        if loadedFolder == directory, ratingFilter == .all || hasRatingSnapshot, selection.files.isSubset(of: allPhotos) {
            if clearRatingFilterHiding(selection.files, in: directory) { replacePhotos(allPhotos) }
            restoreSelection(selection)
            saveState()
        } else {
            openedPhotoReveal = (directory, selection)
            open(directory, record: folder != directory, force: folder == directory)
        }
    }
}

/// Resumes a continuation for the first caller and ignores the rest.
@MainActor
private final class FirstToFinish {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func finished() {
        continuation?.resume()
        continuation = nil
    }
}

/// Moves a file to a name that must be free. A file that appears there in the meantime is never replaced,
/// which a check followed by a plain rename cannot promise.
func moveWithoutReplacing(_ source: URL, to destination: URL) throws {
    if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
    if errno == EEXIST {
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
    }
    // Another volume, or a file system without the exclusive rename: Foundation copies or reports the reason.
    try FileManager.default.moveItem(at: source, to: destination)
}

/// Which file a path pointed at when a command made it. Undo touches the path only while it still holds that file.
struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init?(_ file: URL) {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}
