import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
struct ViewerTests {
    @MainActor
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Image Preview viewer \(UUID())", isDirectory: true)
        let photos = ["DSC_1.jpg", "DSC_2.jpg", "DSC_10.jpg", "DSC_20.jpg"].map { directory.appendingPathComponent($0) }
        let first = photos[0]
        let second = photos[1]
        let third = photos[2]
        let last = photos[3]
        let outside = directory.appendingPathComponent("other.jpg")

        var single = ViewerSession(orderedPhotos: photos, selection: [second], opening: second)!
        expect(single.photos == photos && single.current == second, "a single selection opens the ordered folder at the active photo")
        expect(single.neighbors == [third, first], "only the immediate neighbors are eligible for prefetch")
        single.move(by: 1)
        expect(single.current == third && single.returningSelection == [third], "return makes the last viewed photo the selection")
        single.move(by: 1)
        single.move(by: 1)
        single.move(by: Int.max)
        expect(single.current == last && !single.canMoveForward, "moving past the last photo stays at the end")
        expect(single.neighbors == [third], "the last photo has only a preceding neighbor")

        var multiple = ViewerSession(orderedPhotos: photos.reversed(), selection: [first, third, outside], opening: third)!
        expect(multiple.photos == [third, first], "multiple selection follows the visible descending order and excludes stale selections")
        multiple.move(by: -1)
        expect(multiple.current == third && !multiple.canMoveBack, "moving past the first photo stays at the beginning")
        multiple.move(by: 1)
        expect(multiple.current == first && multiple.returningSelection == [first, third], "return preserves the multiple selection")

        let unselected = ViewerSession(orderedPhotos: photos, selection: [first, third], opening: second)!
        expect(unselected.photos == photos && unselected.current == second, "opening an unselected photo starts a full-folder session")
        expect(unselected.returningSelection == [second], "opening outside the selection returns to the last viewed photo alone")

        let one = ViewerSession(orderedPhotos: [first], selection: [], opening: first)!
        expect(!one.canMoveBack && !one.canMoveForward && one.neighbors.isEmpty, "one photo has no neighbors")
        expect(ViewerSession(orderedPhotos: photos, selection: [outside], opening: outside) == nil, "a photo outside the folder cannot start the viewer")
        expect(ViewerSession(orderedPhotos: [], selection: [], opening: first) == nil, "an empty folder cannot start the viewer")

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for photo in photos { try writeJPEG(to: photo) }

        let suite = "ImagePreviewViewerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let browser = Browser(defaults: defaults, samples: nil)
        browser.open(directory)
        try await waitForFolder(browser)
        expect(browser.photos.map(\.lastPathComponent) == photos.map(\.lastPathComponent), "the browser listed the disposable photos in order")
        let listed = browser.photos
        let listedFirst = listed[0]
        let listedSecond = listed[1]
        let listedThird = listed[2]
        browser.select(listedFirst)
        browser.select(listedThird, modifiers: .command)
        let startingAnchor = browser.anchor
        browser.clickPhoto(listedFirst, count: 1, modifiers: [])
        expect(browser.selected == [listedFirst], "a single click changes selection immediately")
        browser.clickPhoto(listedFirst, count: 2, modifiers: [])
        expect(browser.session?.photos == [listedFirst, listedThird], "a double click retains the selection from before its first click")
        browser.moveViewer(1)
        browser.closeViewer()
        expect(browser.selected == [listedFirst, listedThird] && browser.anchor == startingAnchor, "closing a multiple-photo viewer retains selection and anchor")
        expect(browser.active == listedThird && browser.scrollTarget == listedThird, "closing reveals the last viewed photo")
        browser.clickPhoto(listedSecond, count: 1, modifiers: .command)
        browser.clickPhoto(listedSecond, count: 2, modifiers: .command)
        expect(browser.session?.photos == listed, "double clicking a previously unselected photo opens the full folder")
        browser.closeViewer()
        expect(browser.selected == [listedSecond] && browser.active == listedSecond, "that session returns to a single selection")

        let externalFolder = directory.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: externalFolder, withIntermediateDirectories: false)
        let externalFirst = externalFolder.appendingPathComponent("Other.jpg")
        let externalSecond = externalFolder.appendingPathComponent(second.lastPathComponent)
        try writeJPEG(to: externalFirst)
        try writeJPEG(to: externalSecond)
        let nonPhoto = externalFolder.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: nonPhoto)
        let directoryWithExtension = externalFolder.appendingPathComponent("Directory.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryWithExtension, withIntermediateDirectories: false)
        let webPhoto = URL(string: "https://example.com/image.jpg")!
        let opened = openedPhotoURLs([nonPhoto, listedThird, directoryWithExtension, externalSecond, outside, externalFirst, listedThird, webPhoto])
        expect(opened.map(\.lastPathComponent) == [third, externalSecond, externalFirst].map(\.lastPathComponent),
               "opening documents keeps image paths in event order, excluding duplicates and unsupported items")

        browser.show()
        browser.showOpenedPhotos(openedPhotoURLs([listedThird]))
        expect(browser.session?.photos == [listedThird], "a single document replaces the current viewer and includes only that image")
        browser.showOpenedPhotos(openedPhotoURLs([outside, nonPhoto]))
        expect(browser.viewedPhoto == listedThird, "an unsupported request leaves the current viewer in place")
        browser.showOpenedPhotos(opened)
        expect(browser.viewedPhoto == listedThird && browser.session?.photos.count == 3, "multiple documents share one viewer")
        browser.moveViewer(1)
        expect(browser.viewedPhoto.map(organizationPath) == organizationPath(externalSecond), "the viewer can navigate across parent folders")
        browser.moveViewer(1)
        browser.closeViewer()
        try await waitForFolder(browser)
        expect(browser.folder.map(organizationPath) == organizationPath(externalFolder), "closing shows the last opened document’s parent folder")
        expect(browser.active.map(organizationPath) == organizationPath(externalFirst), "closing reveals the last viewed document")
        expect(Set(browser.selected.map(organizationPath)) == Set([externalFirst, externalSecond].map(organizationPath)),
               "the destination folder keeps the opened selection it contains")
        browser.historyStep(-1)
        try await waitForFolder(browser)
        expect(browser.active == listedSecond, "back returns to the previous folder and selection")

        try await browser.setRating(.five, for: listedFirst)
        browser.setRatingFilter(.rating(.five))
        browser.showOpenedPhotos(openedPhotoURLs([listedFirst]))
        browser.closeViewer()
        expect(browser.ratingFilter == .rating(.five) && browser.active == listedFirst,
               "returning to a document keeps a filter that includes it")
        browser.showOpenedPhotos(openedPhotoURLs([listedFirst, listedThird]))
        browser.closeViewer()
        expect(browser.ratingFilter == .all && browser.active == listedFirst && browser.selected == [listedFirst, listedThird],
               "returning clears a filter that hides another opened document in the folder")

        browser.setRatingFilter(.rating(.five))
        browser.showOpenedPhotos(openedPhotoURLs([listedThird]))
        browser.closeViewer()
        expect(browser.ratingFilter == .all && browser.active == listedThird,
               "returning clears a rating filter that hides the viewed document")

        browser.setRatingFilter(.rating(.five))
        let newPhoto = directory.appendingPathComponent("Newly Added.jpg")
        try writeJPEG(to: newPhoto)
        browser.showOpenedPhotos(openedPhotoURLs([newPhoto]))
        browser.closeViewer()
        try await waitForFolder(browser)
        expect(browser.active.map(organizationPath) == organizationPath(newPhoto),
               "returning reloads a stale listing and selects a newly added document")
        expect(browser.ratingFilter == .all && !browser.showHidden,
               "refreshing clears only the conflicting rating filter")

        let hiddenPhoto = directory.appendingPathComponent(".Hidden.jpg")
        try writeJPEG(to: hiddenPhoto)
        browser.setRatingFilter(.rating(.five))
        browser.showOpenedPhotos(openedPhotoURLs([listedFirst, hiddenPhoto]))
        browser.closeViewer()
        try await waitForFolder(browser)
        expect(browser.ratingFilter == .rating(.five) && browser.selected == [listedFirst] && !browser.showHidden,
               "returning keeps browser visibility and a compatible filter when an opened file is hidden")

        browser.showOpenedPhotos(opened)
        browser.moveViewer(1)
        let revision = browser.photoRevision
        browser.updateVolumes(changed: directory)
        let refreshDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while browser.photoRevision == revision && ContinuousClock.now < refreshDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        expect(browser.photoRevision != revision, "a volume change refreshed the browser’s folder")
        try await waitForFolder(browser)
        expect(browser.session?.photos.count == 3 && browser.session?.index == 1,
               "a background volume refresh keeps the opened documents and viewer position")
        browser.closeViewer()
        try await waitForFolder(browser)
        browser.historyStep(-1)
        try await waitForFolder(browser)
        browser.setRatingFilter(.all)
        browser.select(listedSecond)

        let images = PhotoImages()
        let prefetched = await images.image(second, maxPixels: 2, purpose: .prefetch)
        let displayed = await images.image(second, maxPixels: 2, purpose: .viewer)
        expect(prefetched != nil && prefetched === displayed, "foreground display reuses the prefetched frame")
        let original = await images.image(second, maxPixels: nil, purpose: .viewer)
        expect(original?.width == 3 && original?.height == 2, "actual size decodes the original pixel dimensions")

        expect(images.cachedThumbnail(second, maxPixels: 320) == nil, "a thumbnail that was never decoded is not in memory")
        async let firstRequest = images.image(second, maxPixels: 320, thumbnail: true)
        async let secondRequest = images.image(second, maxPixels: 320, thumbnail: true)
        let (thumbnail, duplicate) = await (firstRequest, secondRequest)
        expect(thumbnail != nil && thumbnail === duplicate, "simultaneous requests for one thumbnail return the same image")
        expect(images.cachedThumbnail(second, maxPixels: 320) === thumbnail, "a decoded thumbnail is available without waiting")
        expect(images.cachedThumbnail(second, maxPixels: 512) === thumbnail, "another thumbnail size stands in until the requested one is decoded")
        expect(images.cachedFrame(second, maxPixels: 320) == nil, "thumbnails and viewer frames are cached separately")

        images.prefetchThumbnails([third], maxPixels: 320)
        let prefetchDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while images.cachedThumbnail(third, maxPixels: 320) == nil && ContinuousClock.now < prefetchDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        expect(images.cachedThumbnail(third, maxPixels: 320)?.width == 3, "prefetching decodes a thumbnail before its cell asks for it")
        try FileManager.default.removeItem(at: third)
        try writeJPEG(to: third, width: 6, height: 4)
        let replaced = await images.image(third, maxPixels: 320, thumbnail: true)
        expect(replaced?.width == 6, "a replaced file is decoded again instead of served from memory")

        let large = directory.appendingPathComponent("Large.jpg")
        try writeJPEG(to: large, width: 640, height: 480)
        let largeThumbnail = await images.image(large, maxPixels: 320, thumbnail: true)
        expect(largeThumbnail?.width == 320, "a large photo is decoded at the requested thumbnail size")
        try FileManager.default.removeItem(at: large)
        try writeJPEG(to: large, width: 8, height: 6)
        let shrunk = await images.image(large, maxPixels: 320, thumbnail: true)
        expect(shrunk?.width == 8 && images.cachedThumbnail(large, maxPixels: 320) === shrunk,
               "a smaller replacement is what memory returns afterwards, not the previous large thumbnail")

        let crowd = try (0..<60).map { index -> URL in
            let photo = directory.appendingPathComponent("Crowd \(index).jpg")
            try writeJPEG(to: photo, width: 256, height: 192)
            return photo
        }
        for _ in 0..<25 {
            images.prefetchThumbnails(crowd, maxPixels: 320)
            images.prefetchThumbnails([], maxPixels: 320)
        }
        images.prefetchThumbnails(crowd, maxPixels: 320)
        let crowdDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while crowd.contains(where: { images.cachedThumbnail($0, maxPixels: 320) == nil }) && ContinuousClock.now < crowdDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        expect(crowd.allSatisfy { images.cachedThumbnail($0, maxPixels: 320) != nil },
               "replacing a pending prefetch list neither blocks nor loses the thumbnails that are still wanted")

        browser.show()
        try FileManager.default.removeItem(at: second)
        let removed = await images.image(second, maxPixels: 2, purpose: .viewer)
        expect(removed == nil, "removed files do not display a previously cached frame")
        expect(browser.viewedPhoto == listedSecond && browser.session?.index == 1, "a disappeared photo retains its slot")
        browser.moveViewer(1)
        expect(browser.viewedPhoto == listedThird && browser.session?.index == 2, "navigation past a disappeared photo preserves adjacent identities")

        print("Viewer tests passed")
    }

    @MainActor
    private static func waitForFolder(_ browser: Browser) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while browser.loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        expect(!browser.loading, "the folder finished loading")
    }

    private static func writeJPEG(to url: URL, width: Int = 3, height: Int = 2) throws {
        let color = CGColorSpaceCreateDeviceRGB()
        let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, canvas.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }
}
