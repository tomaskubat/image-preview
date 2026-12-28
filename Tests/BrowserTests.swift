import AppKit
import Darwin

@main
struct BrowserTests {
    @MainActor
    static func main() async throws {
        let files = FileManager.default
        let fixture = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("image-preview-browser-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: fixture) }
        let first = fixture.appendingPathComponent("First", isDirectory: true)
        let second = fixture.appendingPathComponent("Second", isDirectory: true)
        let missing = fixture.appendingPathComponent("Missing", isDirectory: true)
        try files.createDirectory(at: first, withIntermediateDirectories: false)
        try files.createDirectory(at: second, withIntermediateDirectories: false)
        for name in ["DSC_10.jpg", "DSC_2.jpg", "DSC_1.jpg", ".hidden.jpg", "note.txt"] {
            try Data().write(to: first.appendingPathComponent(name))
        }
        let subfolder = first.appendingPathComponent("subfolder", isDirectory: true)
        try files.createDirectory(at: subfolder, withIntermediateDirectories: false)
        try Data().write(to: subfolder.appendingPathComponent("nested.jpg"))
        try files.createSymbolicLink(at: first.appendingPathComponent("cycle"), withDestinationURL: first)

        let contents = try FolderContents.read(first)
        expect(contents.folders.map(\.lastPathComponent) == ["subfolder"], "only physical child folders are listed")
        expect(contents.photos.map(\.lastPathComponent) == ["DSC_1.jpg", "DSC_2.jpg", "DSC_10.jpg"], "photos are nonrecursive and naturally ordered")
        let withHidden = try FolderContents.read(first, includeHidden: true)
        expect(withHidden.photos.contains { $0.lastPathComponent == ".hidden.jpg" }, "hidden files can be listed")
        let treeOnly = try FolderContents.read(first, includePhotos: false)
        expect(treeOnly.photos.isEmpty, "expansion only lists folders")

        let suite = "ImagePreviewBrowserTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let browser = Browser(defaults: defaults, samples: nil)
        let disk = URL(fileURLWithPath: "/", isDirectory: true)
        expect(browser.roots.first == disk, "the startup disk is immediately visible")
        expect(browser.path(to: disk) == [disk], "the root breadcrumb is finite")
        expect(browser.path(to: missing).map(\.path) == ["/", "/private", "/private/tmp", fixture.path, missing.path], "unavailable paths have a finite breadcrumb")
        expect(!browser.expanded.contains(folderURL(files.homeDirectoryForCurrentUser)), "the home directory stays collapsed")

        browser.open(first)
        try await waitForListing(browser)
        let originals = browser.photos
        browser.select(originals[1])
        browser.select(originals[2], modifiers: [.command])
        browser.setAscending(false)
        expect(browser.photos == Array(originals.reversed()), "descending order")
        expect(browser.selected == Set(originals[1...]), "sorting keeps selected identities")
        browser.recordScroll(first: originals[2], offset: 8)

        browser.open(second)
        try await waitForListing(browser)
        expect(browser.photos.isEmpty && browser.folderError == nil, "empty folders are valid")
        browser.historyStep(-1)
        try await waitForListing(browser)
        expect(browser.selected == Set(originals[1...]), "back restores selection")
        expect(browser.gridRestore == GridLocation(first: originals[2], offset: 8), "back restores the first visible file and offset")
        browser.saveState()

        browser.addFavorite(second)
        browser.addFavorite(first)
        browser.addFavorite(URL(fileURLWithPath: second.path))
        expect(browser.favorites == [folderURL(second), folderURL(first)] && browser.isFavorite(first),
               "favorites keep the order they were added in, once each")
        browser.removeFavorite(second)
        expect(browser.favorites == [folderURL(first)] && !browser.isFavorite(second), "a favorite can be removed")

        expect(!browser.canMoveDraggedPhoto(to: second), "a folder takes no drop while no photo is dragged from the grid")
        browser.select(originals[1])
        browser.draggedPhoto = originals[1]
        expect(browser.canMoveDraggedPhoto(to: second) && !browser.canMoveDraggedPhoto(to: first),
               "a dragged photo can move to another folder and not to its own")
        browser.select(originals[2], modifiers: [.command])
        expect(!browser.canMoveDraggedPhoto(to: second), "a photo in a multiple selection does not move by a drop")
        browser.draggedPhoto = nil
        browser.select(originals[1])
        browser.select(originals[2], modifiers: [.command])

        let reopened = Browser(defaults: defaults, samples: nil)
        expect(reopened.favorites == [folderURL(first)], "restart restores the favorites")
        try await waitForListing(reopened)
        expect(reopened.folder == browser.folder && reopened.selected == browser.selected, "restart restores location and selection")
        expect(reopened.gridRestore == browser.gridRestore, "restart restores scroll")
        expect(!reopened.showingAscending, "restart restores sort order")

        let racing = fixture.appendingPathComponent("Racing", isDirectory: true)
        let racingEmpty = fixture.appendingPathComponent("Racing Empty", isDirectory: true)
        try files.createDirectory(at: racing, withIntermediateDirectories: false)
        try files.createDirectory(at: racingEmpty, withIntermediateDirectories: false)
        try Data().write(to: racing.appendingPathComponent("DSC_1.jpg"))
        // Neither folder is in memory, so every read below is asynchronous and the earlier ones finish late.
        for _ in 0..<20 {
            reopened.open(racing)
            reopened.open(racingEmpty)
        }
        expect(reopened.loading, "a folder that is not in memory loads asynchronously")
        try await waitForListing(reopened)
        expect(reopened.folder == folderURL(racingEmpty) && reopened.photos.isEmpty, "stale reads do not replace the current folder (\(reopened.folder?.absoluteString ?? "nil"), \(reopened.photos.count) photos)")
        reopened.open(first)
        try await waitForListing(reopened)
        reopened.open(second)
        try await waitForListing(reopened)

        reopened.open(first)
        expect(!reopened.loading && reopened.folder == folderURL(first) && reopened.photos.count == 3,
               "a folder whose listing is still in memory is shown at once, without a loading state")
        expect(reopened.selected == browser.selected, "the folder shown at once keeps its remembered selection")

        reopened.open(missing)
        try await waitForListing(reopened)
        expect(reopened.folderError == FolderReadError.unavailable.rawValue, "unavailable folders are distinct from empty folders")
        reopened.open(first)
        try await waitForListing(reopened)
        let added = first.appendingPathComponent("DSC_11.jpg")
        try Data().write(to: added)
        reopened.open(second)
        try await waitForListing(reopened)
        reopened.open(first)
        try await waitForListing(reopened)
        expect(reopened.photos.contains { $0.path == added.path }, "a folder that changed is listed again instead of shown from memory")
        reopened.refresh()
        try await waitForListing(reopened)
        expect(reopened.photos.contains { $0.path == added.path }, "refresh reads new files")
        reopened.setShowHidden(true)
        try await waitForListing(reopened)
        expect(reopened.photos.contains { $0.lastPathComponent == ".hidden.jpg" }, "Show Hidden Files updates the current listing")

        reopened.setShowHidden(false)
        try await waitForListing(reopened)
        let hiddenAncestor = fixture.appendingPathComponent(".hidden", isDirectory: true)
        let hiddenTarget = hiddenAncestor.appendingPathComponent("Inside", isDirectory: true)
        try files.createDirectory(at: hiddenTarget, withIntermediateDirectories: true)
        let roots = reopened.roots
        reopened.open(hiddenTarget)
        try await waitForListing(reopened)
        expect(reopened.roots == roots, "opening a folder does not add a root")
        expect(reopened.visibleFolders.contains { $0.url == folderURL(hiddenAncestor) }, "opening a folder reveals its hidden ancestors")
        expect(reopened.visibleFolders.contains { $0.url == folderURL(hiddenTarget) }, "the opened folder is visible in the tree")
        reopened.open(second)
        try await waitForListing(reopened)
        reopened.updateVolumes(changed: hiddenAncestor)
        expect(reopened.children.keys.allSatisfy { !$0.path.hasPrefix(hiddenAncestor.path + "/") && $0 != folderURL(hiddenAncestor) },
               "a volume notification evicts the affected folder and all descendants")

        let listings = FolderListings()
        let cached = try await listings.read(first)?.get()
        expect(cached?.photos.count == 4, "the initial cache read contains the current files")
        let cacheAddition = first.appendingPathComponent("DSC_12.jpg")
        try Data().write(to: cacheAddition)
        let changed = try await listings.read(first)?.get()
        expect(changed?.photos.contains { $0.path == cacheAddition.path } == true, "parent directory changes invalidate a warm listing")
        if geteuid() != 0 {
            let attributes = try files.attributesOfItem(atPath: first.path)
            let permissions = attributes[.posixPermissions]
            defer {
                if let permissions { try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: first.path) }
            }
            try files.setAttributes([.posixPermissions: 0], ofItemAtPath: first.path)
            let denied = await listings.read(first)
            if case .failure(.permission)? = denied {
                // A cached result must still require the directory to be readable.
            } else {
                fatalError("an unreadable directory must not return cached file names")
            }
        }

        let deleted = fixture.appendingPathComponent("Deleted", isDirectory: true)
        let remembered = deleted.appendingPathComponent("Trip", isDirectory: true)
        try files.createDirectory(at: remembered, withIntermediateDirectories: true)
        let leavingSuite = "ImagePreviewBrowserTests.\(UUID().uuidString)"
        let leavingDefaults = UserDefaults(suiteName: leavingSuite)!
        defer { leavingDefaults.removePersistentDomain(forName: leavingSuite) }
        let leaving = Browser(defaults: leavingDefaults, samples: nil)
        leaving.open(remembered)
        try await waitForListing(leaving)
        try files.removeItem(at: deleted)
        let relaunched = Browser(defaults: leavingDefaults, samples: nil)
        try await waitForListing(relaunched)
        expect(relaunched.folder == folderURL(fixture) && relaunched.folderError == nil,
               "a launch whose remembered folder was deleted starts in the nearest existing parent (\(relaunched.folder?.path ?? "nil"))")
        expect(!relaunched.canGoBack, "the deleted folder is not left in the history")
        relaunched.open(missing)
        try await waitForListing(relaunched)
        expect(relaunched.folder == folderURL(missing) && relaunched.folderError == FolderReadError.unavailable.rawValue,
               "only the launch folder falls back to a parent")
        expect(nearestExistingParent(of: URL(fileURLWithPath: "/Volumes/Image Preview Missing \(UUID().uuidString)/Photos")) == nil,
               "a folder on an unmounted volume is kept for when the volume returns")

        let visited = fixture.appendingPathComponent("Visited", isDirectory: true)
        try files.createDirectory(at: visited, withIntermediateDirectories: false)
        let openedPhoto = URL(fileURLWithPath: organizationPath(visited.appendingPathComponent("DSC_30.jpg")), isDirectory: false)
        try Data().write(to: openedPhoto)
        try Data().write(to: visited.appendingPathComponent("DSC_31.jpg"))
        relaunched.open(second)
        try await waitForListing(relaunched)
        relaunched.showOpenedPhotos([openedPhoto])
        let afterViewer = Browser(defaults: leavingDefaults, samples: nil)
        try await waitForListing(afterViewer)
        expect(afterViewer.folder == folderURL(visited),
               "quitting while viewing a photo opened from Finder remembers that photo's folder (\(afterViewer.folder?.path ?? "nil"))")
        expect(afterViewer.active == openedPhoto && afterViewer.selected == [openedPhoto], "the opened photo is selected after the restart")
        relaunched.closeViewer()
        try await waitForListing(relaunched)
        expect(relaunched.folder == folderURL(visited) && relaunched.active == openedPhoto, "leaving the viewer still reveals the opened photo")

        // The Trash of the tests is a plain removal, so a run leaves nothing in the user's Trash.
        let album = fixture.appendingPathComponent("Album", isDirectory: true)
        try files.createDirectory(at: album, withIntermediateDirectories: false)
        for name in ["A.jpg", "B.jpg", "C.jpg", "D.jpg"] { try Data().write(to: album.appendingPathComponent(name)) }
        let sorting = Browser(defaults: leavingDefaults, samples: nil, moveToTrash: { try FileManager.default.removeItem(at: $0) })
        sorting.open(album)
        try await waitForListing(sorting)
        let shots = sorting.photos
        expect(!sorting.canTrash([]) && !sorting.canTrash([album.appendingPathComponent("Elsewhere.jpg")]), "only listed photos go to the Trash")
        sorting.select(shots[1])
        try await sorting.trash([shots[1]])
        try await waitFor { sorting.photos.count == 3 }
        expect(sorting.selected == [shots[2]] && sorting.active == shots[2], "after a removal the next photo is selected")
        sorting.select(shots[3], modifiers: [.command])
        try await sorting.trash([shots[2], shots[3]])
        try await waitFor { sorting.photos.count == 1 }
        expect(sorting.selected == [shots[0]], "removing the last photos selects the one before them")
        expect(!files.fileExists(atPath: shots[3].path) && files.fileExists(atPath: shots[0].path), "only the chosen photos are removed")

        let copy = album.appendingPathComponent("A copy.jpg")
        try files.copyItem(at: shots[0], to: copy)
        sorting.didDuplicate(as: URL(fileURLWithPath: "/tmp" + String(copy.path.dropFirst("/private/tmp".count))))
        try await waitFor { sorting.photos.count == 2 }
        expect(sorting.selected.map(\.lastPathComponent) == ["A copy.jpg"] && sorting.active?.lastPathComponent == "A copy.jpg",
               "a duplicate is selected, also when its path is spelled another way")

        // Sorting: C is the largest and the oldest, A the newest, and B has another extension.
        let sortable = fixture.appendingPathComponent("Sortable", isDirectory: true)
        try files.createDirectory(at: sortable, withIntermediateDirectories: false)
        for (name, size, age) in [("A.jpg", 20, 100.0), ("B.png", 10, 200.0), ("C.jpg", 30, 300.0)] {
            let file = sortable.appendingPathComponent(name)
            try Data(count: size).write(to: file)
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
        }
        let sorter = Browser(defaults: leavingDefaults, samples: nil)
        sorter.open(sortable)
        try await waitForListing(sorter)
        func names() -> [String] { sorter.photos.map(\.lastPathComponent) }
        expect(sorter.sort == .name && names() == ["A.jpg", "B.png", "C.jpg"], "photos start in name order")
        sorter.select(sorter.photos[1])
        sorter.setSort(.size)
        try await waitFor { names() == ["B.png", "A.jpg", "C.jpg"] }
        expect(sorter.selected.map(\.lastPathComponent) == ["B.png"], "sorting keeps the selection")
        sorter.setSort(.dateModified)
        try await waitFor { names() == ["C.jpg", "B.png", "A.jpg"] }
        sorter.setAscending(false)
        expect(names() == ["A.jpg", "B.png", "C.jpg"], "newest first reverses the date order")
        sorter.setAscending(true)
        sorter.setSort(.kind)
        try await waitFor { names() == ["A.jpg", "C.jpg", "B.png"] }
        try Data(count: 5).write(to: sortable.appendingPathComponent("D.jpg"))
        sorter.refresh()
        try await waitForListing(sorter)
        expect(names() == ["A.jpg", "C.jpg", "D.jpg", "B.png"], "a refresh keeps the chosen order")
        sorter.saveState()
        let resorted = Browser(defaults: leavingDefaults, samples: nil)
        try await waitForListing(resorted)
        expect(resorted.sort == .kind && resorted.photos.map(\.lastPathComponent) == names(), "restart restores the sort key")
        resorted.setSort(.name)
        resorted.saveState()

        let watched = fixture.appendingPathComponent("Watched", isDirectory: true)
        try files.createDirectory(at: watched, withIntermediateDirectories: false)
        try Data().write(to: watched.appendingPathComponent("One.jpg"))
        let watching = Browser(defaults: leavingDefaults, samples: nil, watchesFolder: true)
        watching.open(watched)
        try await waitForListing(watching)
        expect(watching.photos.count == 1, "the watched folder lists its photo")
        try await Task.sleep(for: .milliseconds(300))
        try Data().write(to: watched.appendingPathComponent("Two.jpg"))
        try await waitFor { watching.photos.count == 2 }
        watching.select(watching.photos[1])
        try files.removeItem(at: watched.appendingPathComponent("One.jpg"))
        try await waitFor { watching.photos.count == 1 }
        expect(watching.selected.map(\.lastPathComponent) == ["Two.jpg"], "a change made outside keeps the selection")
        let revision = watching.photoRevision
        try Data([1, 2, 3]).write(to: watched.appendingPathComponent("Two.jpg"), options: [])
        try await waitFor { watching.photoRevision > revision }
        try files.createDirectory(at: watched.appendingPathComponent("Deeper"), withIntermediateDirectories: false)
        try await Task.sleep(for: .milliseconds(600))
        try Data().write(to: watched.appendingPathComponent("Deeper/Nested.jpg"))
        try await Task.sleep(for: .milliseconds(600))
        expect(watching.photos.count == 1, "files in a subfolder do not enter the grid")

        print("Browser tests passed")
    }

    @MainActor
    private static func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        expect(condition(), "the browser reached the expected state")
    }

    @MainActor
    private static func waitForListing(_ browser: Browser) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while browser.loading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        expect(!browser.loading, "folder read completed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }
}
