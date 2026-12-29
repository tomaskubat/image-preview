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
        expect(browser.treeCenterTarget == folderURL(first), "a folder opened from outside the sidebar is brought to the middle of the tree")
        browser.treeCentered(folderURL(second))
        expect(browser.treeCenterTarget == folderURL(first), "only the folder the tree showed ends its request")
        browser.treeCentered(folderURL(first))
        expect(browser.treeCenterTarget == nil, "the tree centers a folder once")
        browser.open(second, centerInTree: false)
        expect(browser.treeCenterTarget == nil, "a folder opened in the sidebar leaves the tree where it is")
        browser.open(first)
        browser.toggle(second)
        expect(browser.treeCenterTarget == nil, "expanding a folder by hand ends the request")
        browser.toggle(second)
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
        browser.draggedPhoto = originals[1]
        expect(browser.canMoveDraggedPhoto(to: second) && !browser.canMoveDraggedPhoto(to: first),
               "a photo dragged out of a selection can take the selection to another folder")
        browser.draggedPhoto = originals[0]
        expect(!browser.canMoveDraggedPhoto(to: second), "a photo outside the selection does not move while several are selected")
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

        // A folder synced with iCloud Drive keeps its Trash there. macOS refuses the move without asking, so the app asks and tries again.
        let refused = CocoaError(.fileWriteNoPermission)
        let synced = URL(fileURLWithPath: "/synced/Photo.jpg")
        let inCloudTrash = URL(fileURLWithPath: "/cloud trash/Photo.jpg")
        var attempts = 0, requests = 0, placed = 0
        var failure: Error?
        func trashSynced(refusals: Int, problem: Error = refused, inCloud: Bool = true, access: Bool = true, placing: Bool = true) -> URL? {
            attempts = 0; requests = 0; placed = 0; failure = nil
            do {
                return try SystemTrash.move(
                    synced,
                    trash: { file in attempts += 1; if attempts <= refusals { throw problem }; return file },
                    inCloudDrive: { _ in inCloud },
                    requestCloudDrive: { requests += 1; return access },
                    moveToCloudTrash: { _ in placed += 1; if !placing { throw POSIXError(.EPERM) }; return inCloudTrash }
                )
            } catch { failure = error; return nil }
        }
        expect(trashSynced(refusals: 0) == synced && attempts == 1 && requests == 0 && placed == 0, "a move the system allows asks for nothing")
        expect(trashSynced(refusals: 1) == synced && attempts == 2 && requests == 1 && placed == 0,
               "a refused move in iCloud Drive asks for access once and then runs again")
        expect(trashSynced(refusals: 2) == inCloudTrash && attempts == 2 && requests == 1 && placed == 1,
               "a move the system refuses again goes into the Trash of iCloud Drive directly")
        expect(trashSynced(refusals: 2, access: false) == nil && failure is PhotoTrashError
               && failure?.localizedDescription.contains("iCloud Drive") == true && attempts == 1 && requests == 1 && placed == 0,
               "when access to iCloud Drive is refused, the message says where to allow it")
        expect(trashSynced(refusals: 2, placing: false) == nil && failure is PhotoTrashError && placed == 1, "a direct move that fails gets the same advice")
        expect(trashSynced(refusals: 2, inCloud: false) == nil && (failure as? CocoaError)?.code == .fileWriteNoPermission && attempts == 1 && requests == 0,
               "a refused move outside iCloud Drive asks for nothing")
        expect(trashSynced(refusals: 2, problem: CocoaError(.fileNoSuchFile)) == nil && (failure as? CocoaError)?.code == .fileNoSuchFile && requests == 0,
               "other failures of the Trash are reported as they are")
        let cloudBin = fixture.appendingPathComponent("Cloud trash", isDirectory: true)
        let outbox = fixture.appendingPathComponent("Outbox", isDirectory: true)
        try files.createDirectory(at: cloudBin, withIntermediateDirectories: false)
        try files.createDirectory(at: outbox, withIntermediateDirectories: false)
        try Data("earlier".utf8).write(to: cloudBin.appendingPathComponent("Shot.jpg"))
        try Data("later".utf8).write(to: outbox.appendingPathComponent("Shot.jpg"))
        let placedShot = try SystemTrash.place(outbox.appendingPathComponent("Shot.jpg"), in: cloudBin)
        expect(placedShot.lastPathComponent == "Shot 2.jpg" && (try? Data(contentsOf: placedShot)) == Data("later".utf8)
               && (try? Data(contentsOf: cloudBin.appendingPathComponent("Shot.jpg"))) == Data("earlier".utf8)
               && !files.fileExists(atPath: outbox.appendingPathComponent("Shot.jpg").path),
               "a direct move into a Trash takes a numbered name and replaces nothing")

        // The Trash of the tests is a folder of the fixture, so a run leaves nothing in the user's Trash.
        let bin = fixture.appendingPathComponent("Trash", isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: false)
        let moveToBin: @Sendable (URL) throws -> URL = { photo in
            let trashed = bin.appendingPathComponent(UUID().uuidString + " " + photo.lastPathComponent)
            try FileManager.default.moveItem(at: photo, to: trashed)
            return trashed
        }
        let album = fixture.appendingPathComponent("Album", isDirectory: true)
        try files.createDirectory(at: album, withIntermediateDirectories: false)
        for name in ["A.jpg", "B.jpg", "C.jpg", "D.jpg"] { try Data().write(to: album.appendingPathComponent(name)) }
        let sorting = Browser(defaults: leavingDefaults, samples: nil, moveToTrash: moveToBin)
        sorting.open(album)
        try await waitForListing(sorting)
        let shots = sorting.photos
        expect(!sorting.canTrash([]) && !sorting.canTrash([album.appendingPathComponent("Elsewhere.jpg")]), "only listed photos go to the Trash")
        sorting.select(shots[1])
        let firstTrashed = await sorting.trash([shots[1]])
        expect(firstTrashed.done.count == 1 && firstTrashed.failure == nil, "the Trash reports where the photo went")
        try await waitFor { sorting.photos.count == 3 }
        expect(sorting.selected == [shots[2]] && sorting.active == shots[2], "after a removal the next photo is selected")
        sorting.select(shots[3], modifiers: [.command])
        _ = await sorting.trash([shots[2], shots[3]])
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

        // Search: names are matched across subfolders, without case or accents, and packages are not entered.
        let library = fixture.appendingPathComponent("Library", isDirectory: true)
        for (folder, names) in [
            ("", ["Beach Sunrise.jpg", "notes.txt"]),
            ("2024/Trip", ["beach_sunset.HEIC", "Mountain.jpg", ".hidden beach.jpg"]),
            ("2023", ["Pláž u moře.png", "BEACH copy.jpg"]),
            ("Bundle.app/Contents", ["beach icon.png"]),
        ] {
            let directory = library.appendingPathComponent(folder, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in names { try Data().write(to: directory.appendingPathComponent(name)) }
        }
        let finder = Browser(defaults: leavingDefaults, samples: nil)
        finder.open(library)
        try await waitForListing(finder)
        expect(finder.photos.count == 1, "the folder itself lists one photo")
        finder.select(finder.photos[0])
        func found() -> [String] { finder.photos.map(\.lastPathComponent) }
        finder.setSearch("beach")
        try await waitFor { !finder.searchRunning && found().count == 3 }
        expect(found() == ["BEACH copy.jpg", "Beach Sunrise.jpg", "beach_sunset.HEIC"], "matches come from every subfolder in name order")
        // A file that appears in a subfolder joins the results. Until the names are read again, the results,
        // the selection and the grid stay as they are.
        finder.select(finder.photos[1])
        let kept = finder.active
        try Data().write(to: library.appendingPathComponent("2024/Trip/Beach walk.jpg"))
        finder.filesChanged(in: [library.appendingPathComponent("2024/Trip", isDirectory: true)])
        var blanked = false
        try await waitFor {
            if finder.photos.isEmpty { blanked = true }
            return finder.photos.count == 4
        }
        expect(!blanked && finder.active == kept && found().contains("Beach walk.jpg"),
               "a change in a subfolder updates the results without emptying the grid")
        try files.removeItem(at: library.appendingPathComponent("2024/Trip/Beach walk.jpg"))
        finder.filesChanged(in: [library.appendingPathComponent("2024/Trip", isDirectory: true)])
        try await waitFor { finder.photos.count == 3 }
        finder.setSearch("beach sun")
        try await waitFor { found() == ["Beach Sunrise.jpg", "beach_sunset.HEIC"] }
        finder.setSearch("plaz")
        try await waitFor { found() == ["Pláž u moře.png"] }
        expect(finder.isSearching && finder.searchTotal == 1, "a query without accents finds an accented name")
        finder.setSearch("zzz")
        try await waitFor { found().isEmpty && !finder.searchRunning }
        finder.setSearch("mountain")
        try await waitFor { found() == ["Mountain.jpg"] }
        let mountain = finder.photos[0]
        try await finder.setRating(.four, for: mountain)
        try await waitFor { finder.rating(of: mountain) == .four }
        finder.setSearch("")
        try await waitForListing(finder)
        try await waitFor { found() == ["Beach Sunrise.jpg"] }
        expect(!finder.isSearching && finder.selected.count == 1,
               "clearing the search returns to the folder and its selection (\(finder.isSearching), \(finder.selected.map(\.lastPathComponent)), \(finder.active?.lastPathComponent ?? "nil"))")
        finder.setSearch("sunset")
        try await waitFor { found() == ["beach_sunset.HEIC"] }
        finder.showInFolder(finder.photos[0])
        try await waitForListing(finder)
        try await waitFor { finder.folder?.lastPathComponent == "Trip" && finder.active?.lastPathComponent == "beach_sunset.HEIC" }
        expect(!finder.isSearching && found().count == 2, "Show in Folder opens the photo's own folder with it selected")

        // Speed: 60,000 names in 300 folders are read once and then searched in memory.
        let big = fixture.appendingPathComponent("Big", isDirectory: true)
        for folder in 0..<300 {
            let directory = big.appendingPathComponent("Shoot \(folder / 20)/Day \(folder)", isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            for photo in 0..<200 {
                let handle = open(directory.appendingPathComponent("IMG_\(folder)_\(photo).jpg").path, O_CREAT | O_WRONLY, 0o644)
                if handle >= 0 { close(handle) }
            }
        }
        let clock = ContinuousClock()
        var index: PhotoNameIndex!
        let walk = clock.measure {
            index = PhotoNameIndex(root: big, includeHidden: false)
            while !index.isComplete { usleep(2_000) }
        }
        expect(index.count == 60_000, "every photo of the tree is indexed (\(index.count))")
        var results: PhotoNameIndex.Results!
        let narrow = clock.measure { results = index.search(PhotoNameIndex.tokens("img_17_19"), limit: Browser.searchLimit) }
        expect(results.total == 11 && results.complete, "an exact fragment finds its files (\(results.total))")
        let wide = clock.measure { results = index.search(PhotoNameIndex.tokens("img"), limit: Browser.searchLimit) }
        expect(results.total == 60_000 && results.photos.count == Browser.searchLimit, "a wide query is capped for the grid")
        print("PASS search index: 60,000 names read in \(walk), narrow query \(narrow), widest query \(wide)")
        expect(walk < .seconds(3) && narrow < .milliseconds(50) && wide < .milliseconds(400), "the index is fast enough to search while typing")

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

        try await checkDefaultApps()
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

    /// The default apps of the Settings window, against a stand-in for Launch Services.
    @MainActor
    private static func checkDefaultApps() async throws {
        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: URL(fileURLWithPath: "Sources/Info.plist")), format: nil
        ) as? [String: Any]
        let documents = plist?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let declared = documents.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        let groups = FormatGroup.groups(of: declared)
        expect(groups.map(\.name) == ["JPEG", "PNG", "HEIC", "GIF", "TIFF", "WebP", "AVIF", "Camera RAW", "Other formats"],
               "the declared types fill nine rows")
        expect(groups.flatMap(\.types).sorted() == declared.sorted() && Set(declared).count == declared.count,
               "every declared type lands in exactly one row")
        expect(groups[2].types == ["public.heic", "public.heics", "public.heif"], "HEIC covers its three types")
        expect(groups[7].types.count == 30 && groups[7].types.allSatisfy { $0.hasSuffix("raw-image") }, "RAW types share a row")
        expect(FormatGroup.groups(of: ["public.png"]).map(\.name) == ["PNG"], "a row without types is left out")

        let own = (id: "test.viewer", url: URL(fileURLWithPath: "/Fixture/Builds/Viewer.app"))
        let installed = URL(fileURLWithPath: "/Fixture/Applications/Viewer.app")
        let preview = URL(fileURLWithPath: "/Fixture/Preview.app")
        let painter = URL(fileURLWithPath: "/Fixture/Painter.app")
        let ids = [own.url: own.id, installed: own.id, preview: "test.preview", painter: "test.painter"]
        let store = DefaultAppStore(
            handlers: ["a": [preview, installed, own.url, painter], "b": [preview, installed], "c": [painter, installed]],
            defaults: ["a": preview, "b": preview, "c": painter]
        )
        let system = DefaultAppSystem(
            handler: { store.defaults[$0] }, handlers: { store.handlers[$0] ?? [] },
            setDefault: { app, type in
                store.calls.append(type)
                if store.refused.contains(type) { throw CocoaError(.fileWriteNoPermission) }
                if store.cancelled.contains(type) { throw CocoaError(.userCancelled) }
                if !store.ignored.contains(type) { store.defaults[type] = app }
            },
            appID: { ids[$0] }, appName: { $0.deletingPathExtension().lastPathComponent }
        )
        let group = FormatGroup(name: "Fixture", detail: "three types", types: ["a", "b", "c", "unknown"])
        var row = DefaultApps.read([group], system: system, own: own)[0]
        expect(row.current == nil && row.shares.map(\.id) == ["test.preview", "test.painter"] && row.shares.map(\.opens) == [2, 1],
               "a row whose types have different default apps reports how they are split")
        expect(row.choices.map(\.id) == ["test.viewer", "test.painter", "test.preview"] && row.choices.map(\.opens) == [3, 2, 2],
               "the menu lists each app once, and those that open the most types first")
        expect(row.choices[0].url == own.url, "this app is offered at its own location, not at another copy's")

        var change = await DefaultApps.set("test.preview", for: row, system: system)
        expect(change == DefaultAppChange() && store.calls.isEmpty && store.defaults["c"] == painter,
               "an app is not set for a type it already opens by default or cannot open")
        change = await DefaultApps.set(own.id, for: row, system: system)
        row = DefaultApps.read([group], system: system, own: own)[0]
        expect(change == DefaultAppChange() && store.calls == ["a", "b", "c"] && row.current == own.id && row.shares.isEmpty,
               "choosing this app makes it the default for every type of the row")
        expect(store.defaults.values.allSatisfy { $0 == own.url }, "this app registers the copy that is running")

        store.calls = []
        store.refused = ["a"]
        store.ignored = ["b"]
        change = await DefaultApps.set("test.preview", for: row, system: system)
        expect(change.failed == ["a", "b"] && !change.cancelled, "a refused or ignored change is reported by type")
        store.refused = []
        store.ignored = []
        store.cancelled = ["a"]
        store.calls = []
        change = await DefaultApps.set("test.preview", for: row, system: system)
        expect(change.cancelled && change.failed.isEmpty && store.calls == ["a"], "declining consent stops the row without more questions")

        store.cancelled = []
        store.defaults["c"] = painter
        let model = SystemIntegration(groups: [group], system: system, own: own)
        await model.refresh()
        expect(!model.ownsAll && model.rows[0].current == nil, "one type still opens in another app")
        await model.useForAll()
        expect(model.ownsAll && model.failure == nil && !model.working, "Use for All Formats makes this app the default everywhere")
        store.refused = ["c"]
        await model.choose("test.painter", for: model.rows[0])
        expect(model.failure?.contains("macOS kept the current app") == true && model.rows[0].current == nil,
               "a failed change is explained and the row shows what macOS reports")
    }
}

private final class DefaultAppStore: @unchecked Sendable {
    let handlers: [String: [URL]]
    var defaults: [String: URL]
    var calls: [String] = []
    var refused: Set<String> = []
    var ignored: Set<String> = []
    var cancelled: Set<String> = []

    init(handlers: [String: [URL]], defaults: [String: URL]) {
        self.handlers = handlers
        self.defaults = defaults
    }
}
