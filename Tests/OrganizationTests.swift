import AppKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct OrganizationTests {
    static func main() async throws {
        let files = FileManager.default
        let fixture = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("image-preview-organization-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: fixture) }
        let source = try directory("Source", in: fixture)
        let target = try directory("Destination", in: fixture)
        let samples = try directory("Samples", in: fixture)
        let library = fixture.appendingPathComponent("Support/Ratings.sqlite3")
        let organization = PhotoOrganization(databaseURL: library, samples: samples)

        let photo = source.appendingPathComponent("Příliš žluťoučký.JPG")
        try makeImage(photo, type: .jpeg, withEXIF: true)
        let bytes = try Data(contentsOf: photo)
        let plain = source.appendingPathComponent("Plain.png")
        try makeImage(plain, type: .png, withEXIF: false)

        try await checkMetadata(photo: photo, plain: plain, bytes: bytes, source: source)
        try await checkRatingAttributes(in: fixture)
        try await checkQuickActions(photo: photo, plain: plain, bytes: bytes)
        try await organization.setRating(.five, for: photo)
        let restored = PhotoOrganization(databaseURL: library, samples: samples)
        let ratings = try await restored.ratings(in: source)
        expect(ratings[photo] == .five && ratings[plain] == .unrated, "ratings survive opening a fresh database connection")
        expect(PhotoRatingFilter.rating(.five).apply(to: [plain, photo], ratings: ratings) == [photo], "five star filter")
        expect(PhotoRatingFilter.rating(.unrated).apply(to: [plain, photo], ratings: ratings) == [plain], "unrated filter")
        expect(PhotoRatingFilter.all.apply(to: [plain, photo], ratings: ratings) == [plain, photo], "all ratings preserve listing order")
        let largeListing = (0..<10_000).map { source.appendingPathComponent("Image-\($0).jpg") } + [photo]
        expect(PhotoRatingFilter.rating(.five).apply(to: largeListing, ratings: ratings) == [photo], "a rating snapshot filters a large folder")
        let originalBytes = try Data(contentsOf: photo)
        expect(originalBytes == bytes, "ratings and metadata leave photo data unchanged")
        let isolated = PhotoOrganization(databaseURL: nil, samples: nil)
        let isolatedRatings = try await isolated.ratings(in: source)
        expect(isolatedRatings[photo] == .unrated, "an in-memory library does not use persistent ratings")

        let chosen = try await organization.selectFile(photo)
        for invalid in ["", "  ", ".", "..", "new/name", "New:Name", "New\u{0}Name", "Line\nbreak"] {
            await rejects(.invalidName) { _ = try await organization.rename(chosen, to: invalid) }
        }
        await rejects(.unchangedName) { _ = try await organization.rename(chosen, to: "Příliš žluťoučký") }
        await rejects(.sameFolder) { _ = try await organization.move(chosen, to: source) }

        let renamed = try await organization.rename(chosen, to: "Nová fotka").destination
        expect(renamed.lastPathComponent == "Nová fotka.JPG", "rename preserves Unicode text and extension case")
        expect(!files.fileExists(atPath: photo.path), "rename removes the prior path")
        let afterRename = try await restored.ratings(in: source)
        expect(afterRename[photo] == .unrated && afterRename[renamed] == .five, "rename transfers the persisted rating")

        let occupied = target.appendingPathComponent(renamed.lastPathComponent)
        let existing = Data([13, 135, 8])
        try existing.write(to: occupied)
        try await organization.setRating(.two, for: occupied)
        let moveSelection = try await organization.selectFile(renamed)
        await rejects(.conflict) { _ = try await organization.move(moveSelection, to: target) }
        let occupiedBytes = try Data(contentsOf: occupied)
        let afterConflict = try await restored.ratings(in: target)
        let afterConflictSource = try await restored.ratings(in: source)
        expect(occupiedBytes == existing && afterConflict[occupied] == .two && afterConflictSource[renamed] == .five,
               "a collision preserves both files and both ratings")
        try files.removeItem(at: occupied)

        let moved = try await organization.move(moveSelection, to: target).destination
        let movedBytes = try Data(contentsOf: moved)
        let afterMove = try await restored.ratings(in: target)
        let oldFolder = try await restored.ratings(in: source)
        expect(moved == occupied && movedBytes == bytes && !files.fileExists(atPath: renamed.path), "move preserves the original byte content")
        expect(afterMove[moved] == .five && oldFolder[renamed] == .unrated,
               "move transfers the persisted rating across folders (destination \(afterMove[moved]), source \(oldFolder[renamed]))")
        try await restored.setRating(.unrated, for: moved)
        let cleared = try await organization.ratings(in: target)
        expect(cleared[moved] == .unrated, "zero clears the rating across database connections")

        let aliasedSource = URL(fileURLWithPath: source.path.replacingOccurrences(of: "/private/tmp/", with: "/tmp/"), isDirectory: true)
        let aliasedPhoto = aliasedSource.appendingPathComponent(plain.lastPathComponent)
        try await organization.setRating(.three, for: aliasedPhoto)
        let afterAlias = try await restored.ratings(in: source)
        expect(afterAlias[plain] == .three, "the /tmp directory alias shares ratings with /private/tmp")

        try await checkFileFailures(organization, source: source, target: target, samples: samples, photo: plain, fixture: fixture)
        try await checkDestinationRace(organization, source: source, target: target)
        try await checkBrowserIntegration(in: fixture)
        print("Organization tests passed")
    }

    @MainActor
    private static func checkBrowserIntegration(in fixture: URL) async throws {
        let source = try directory("Browser Source", in: fixture)
        let target = try directory("Browser Destination", in: fixture)
        for name in ["A.jpg", "B.jpg", "C.jpg"] {
            try makeImage(source.appendingPathComponent(name), type: .jpeg, withEXIF: false)
        }
        let suite = "ImagePreviewOrganizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "ImagePreviewTestMode")
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = PhotoOrganization(databaseURL: nil, samples: nil)
        let browser = Browser(defaults: defaults, samples: nil, organization: library)
        let secondWindow = Browser(defaults: defaults, samples: nil, organization: library)
        browser.open(source)
        secondWindow.open(source)
        try await waitFor { browser.photos.count == 3 && secondWindow.photos.count == 3 }
        let photos = browser.photos
        try await browser.setRating(.five, for: photos[0])
        try await browser.setRating(.five, for: photos[2])
        try await waitFor { secondWindow.rating(of: photos[0]) == .five && secondWindow.rating(of: photos[2]) == .five }

        let thirdWindow = Browser(defaults: defaults, samples: nil, organization: library)
        thirdWindow.open(source)
        expect(thirdWindow.loading, "a folder this window has not listed yet loads in the background")
        // Called just before `loading` changes, which is the moment the photos are shown.
        let shown = RatingsWhenShown()
        withObservationTracking { _ = thirdWindow.loading } onChange: {
            MainActor.assumeIsolated { shown.hadRatings = thirdWindow.hasRatingSnapshot }
        }
        try await waitFor { !thirdWindow.loading }
        expect(shown.hadRatings == true && thirdWindow.rating(of: photos[0]) == .five && thirdWindow.rating(of: photos[1]) == .unrated,
               "ratings arrive together with the photos of a newly opened folder")
        thirdWindow.open(target)
        try await waitFor { !thirdWindow.loading }
        thirdWindow.open(source)
        expect(!thirdWindow.loading && thirdWindow.rating(of: photos[0]) == .five,
               "a return to a folder shows its remembered ratings at once")
        try await browser.setRating(.four, for: photos[1])
        try await waitFor { thirdWindow.rating(of: photos[1]) == .four }
        thirdWindow.open(target)
        try await waitFor { !thirdWindow.loading }
        // Rated from another folder, as the viewer of a photo opened from Finder does.
        try await thirdWindow.setRating(.two, for: photos[1])
        thirdWindow.open(source)
        expect(!thirdWindow.loading && thirdWindow.rating(of: photos[1]) != .four,
               "a rating changed while the folder was closed is not shown from memory")
        try await waitFor { thirdWindow.hasRatingSnapshot }
        expect(thirdWindow.rating(of: photos[1]) == .two, "the changed rating is read again on the return")
        try await thirdWindow.setRating(.unrated, for: photos[1])
        try await waitFor { browser.rating(of: photos[1]) == .unrated && secondWindow.rating(of: photos[1]) == .unrated }

        browser.setRatingFilter(.rating(.five))
        expect(browser.photos == [photos[0], photos[2]] && browser.folderPhotoCount == 3,
               "filtered listing leaves the complete folder count available")
        browser.select(photos[0])
        browser.show()
        expect(browser.session?.photos == [photos[0], photos[2]], "the viewer starts from the filtered listing")
        try await browser.setRating(.two, for: photos[0])
        expect(browser.viewedPhoto == photos[0] && browser.photos == [photos[2]], "rating from the viewer preserves its series")
        browser.closeViewer()
        expect(browser.selected == [photos[2]] && browser.active == photos[2], "closing the viewer respects the current filter")

        browser.setRatingFilter(.all)
        secondWindow.select(photos[2])
        browser.show()
        let selection = try await browser.prepareLocationChange(for: photos[2])
        try await browser.confirmLocationChange(.rename(selection), name: "C Final")
        try await waitFor(diagnostic: "source \(browser.photos.map(\.lastPathComponent)), active \(browser.active?.lastPathComponent ?? "none"), second \(secondWindow.photos.map(\.lastPathComponent)), active \(secondWindow.active?.lastPathComponent ?? "none")") {
            !browser.loading && secondWindow.active?.lastPathComponent == "C Final.jpg"
        }
        expect(browser.viewedPhoto?.lastPathComponent == "C Final.jpg" && browser.session?.index == 2,
               "rename updates the viewer URL and preserves its slot")
        expect(browser.active?.lastPathComponent == "C Final.jpg" && browser.selected.count == 1,
               "the renamed file stays selected in the folder")
        let renamed = browser.photos[2]
        expect(browser.rating(of: renamed) == .five || !browser.hasRatingSnapshot, "rename keeps the in-window rating")
        try await waitFor { browser.rating(of: renamed) == .five }

        secondWindow.open(target)
        try await waitFor { !secondWindow.loading && secondWindow.folderPhotoCount == 0 }
        let moving = try await browser.prepareLocationChange(for: renamed)
        try await browser.confirmLocationChange(.move(moving, to: target), name: "")
        try await waitFor { browser.photos.count == 2 && secondWindow.photos.count == 1 && secondWindow.hasRatingSnapshot }
        let arrived = secondWindow.photos[0]
        expect(browser.session == nil && browser.folder == folderURL(source) && secondWindow.rating(of: arrived) == .five,
               "move refreshes the source and an open destination, with the original rating")

        browser.setRatingFilter(.rating(.unrated))
        try await waitFor { browser.photos == [photos[1]] }
        browser.open(target)
        try await waitFor { !browser.loading && browser.photos.count == 1 }
        expect(browser.ratingFilter == .all, "the destination has its own filter")
        browser.historyStep(-1)
        try await waitFor { !browser.loading && browser.photos == [photos[1]] }
        expect(browser.ratingFilter == .rating(.unrated), "returning to a folder restores its filter")
    }

    @MainActor
    private static func waitFor(line: UInt = #line, diagnostic: @autoclosure () -> String = "", _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard predicate() else { fatalError("the browser did not reach the expected state. \(diagnostic())", line: line) }
    }

    /// Copy and Open With. The copy goes to a pasteboard of the test, so the user's clipboard is left alone.
    @MainActor
    private static func checkQuickActions(photo: URL, plain: URL, bytes: Data) async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("image-preview-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PhotoPasteboard.write([photo], to: pasteboard)
        let one = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        expect(one?.map(\.path) == [photo.path], "a copied photo is on the pasteboard as its file")
        expect(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) == bytes, "one photo is also offered as the picture itself")
        PhotoPasteboard.write([photo, plain], to: pasteboard)
        let two = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        expect(two?.map(\.path) == [photo.path, plain.path], "a selection is copied as files in order")
        expect(pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) == nil, "a selection carries no single picture")
        PhotoPasteboard.write([], to: pasteboard)
        expect(pasteboard.pasteboardItems?.count == 2, "copying nothing keeps what was there")

        let apps = PhotoOpenWith.applications(for: photo)
        expect(!apps.contains(Bundle.main.bundleURL.standardizedFileURL) && Set(apps).count == apps.count, "Open With lists each other app once")
        let openWith = PhotoOpenWith.menu(for: [photo])
        expect(openWith.items.isEmpty, "the Open With menu asks for the apps only when it opens")
        openWith.delegate?.menuNeedsUpdate?(openWith)
        expect(openWith.items.contains { !$0.isSeparatorItem }, "the Open With menu is never empty")
    }

    /// Ratings written to the files themselves, which is how the app outside a test session keeps them.
    private static func checkRatingAttributes(in fixture: URL) async throws {
        let files = FileManager.default
        let album = try directory("Rated", in: fixture)
        let elsewhere = try directory("Rated Elsewhere", in: fixture)
        let database = fixture.appendingPathComponent("Support/Portable.sqlite3")
        let photo = album.appendingPathComponent("Portable.jpg")
        let earlier = album.appendingPathComponent("Earlier.jpg")
        try makeImage(photo, type: .jpeg, withEXIF: false)
        try makeImage(earlier, type: .jpeg, withEXIF: false)
        let bytes = try Data(contentsOf: photo)

        // A rating from before lives in the database only.
        try await PhotoOrganization(databaseURL: database, samples: nil).setRating(.two, for: earlier)
        expect(RatingAttribute.read(earlier.path) == nil, "a session that leaves files alone writes no attribute")

        let portable = PhotoOrganization(databaseURL: database, samples: nil, writesAttributes: true)
        try await portable.setRating(.four, for: photo)
        expect(RatingAttribute.read(photo.path) == .four, "a rating is written to the file as an attribute")
        let after = try Data(contentsOf: photo)
        expect(after == bytes, "the attribute leaves the photo's bytes unchanged")
        var ratings = try await portable.ratings(in: album)
        expect(ratings[photo] == .four && ratings[earlier] == .two, "ratings come from the file and from the database")
        expect(RatingAttribute.read(earlier.path) == .two, "an earlier rating moves onto its file when the folder is read")

        // Moved and renamed by another program: the rating goes with the file, with no help from the database.
        let moved = elsewhere.appendingPathComponent("Renamed outside.jpg")
        try files.moveItem(at: photo, to: moved)
        let fresh = PhotoOrganization(databaseURL: nil, samples: nil, writesAttributes: true)
        ratings = try await fresh.ratings(in: elsewhere)
        expect(ratings[moved] == .four, "a rating survives a move and a rename made outside the app")
        let copy = elsewhere.appendingPathComponent("Copied outside.jpg")
        try files.copyItem(at: moved, to: copy)
        ratings = try await fresh.ratings(in: elsewhere)
        expect(ratings[copy] == .four, "a copy made in Finder keeps the rating")

        try await fresh.setRating(.unrated, for: moved)
        expect(RatingAttribute.read(moved.path) == nil, "clearing a rating removes the attribute")
        ratings = try await portable.ratings(in: album)
        expect(ratings[earlier] == .two, "the migrated rating is still read")
        try await portable.setRating(.unrated, for: earlier)
        ratings = try await PhotoOrganization(databaseURL: database, samples: nil).ratings(in: album)
        expect(ratings[earlier] == .unrated, "a cleared rating does not come back from the database")

        // A few names are read on their own, from the file or from the database.
        try makeImage(photo, type: .jpeg, withEXIF: false)
        try await portable.setRating(.three, for: photo)
        try await PhotoOrganization(databaseURL: database, samples: nil).setRating(.one, for: earlier)
        let some = try await portable.ratings(in: album, named: [photo.lastPathComponent, earlier.lastPathComponent, "Missing.jpg"])
        expect(some == [photo.lastPathComponent: .three, earlier.lastPathComponent: .one, "Missing.jpg": .unrated],
               "single names are read without the rest of the folder: \(some)")

        // A rating written by another program, as a number that is not a whole star.
        let foreign = try PropertyListSerialization.data(fromPropertyList: NSNumber(value: 4.6), format: .binary, options: 0)
        _ = foreign.withUnsafeBytes { setxattr(copy.path, RatingAttribute.name, $0.baseAddress, foreign.count, 0, 0) }
        expect(RatingAttribute.read(copy.path) == .five, "a foreign rating is rounded to whole stars")
        // Numbers that cannot be a rating must not stop the app, which reads this attribute for every file of a folder.
        for hostile in [Double.nan, .infinity, -.infinity, 1e300, -3, 0.2] {
            let data = try PropertyListSerialization.data(fromPropertyList: NSNumber(value: hostile), format: .binary, options: 0)
            _ = data.withUnsafeBytes { setxattr(copy.path, RatingAttribute.name, $0.baseAddress, data.count, 0, 0) }
            let read = RatingAttribute.read(copy.path)
            expect(read == (hostile.isFinite && hostile > 5 ? .five : nil), "a rating of \(hostile) is read safely")
        }
        let text = try PropertyListSerialization.data(fromPropertyList: "five", format: .binary, options: 0)
        _ = text.withUnsafeBytes { setxattr(copy.path, RatingAttribute.name, $0.baseAddress, text.count, 0, 0) }
        expect(RatingAttribute.read(copy.path) == nil, "an attribute that is not a number is no rating")
        ratings = try await fresh.ratings(in: elsewhere)
        expect(ratings[copy] == .unrated, "a folder with a broken rating still opens")
    }

    private static func checkMetadata(photo: URL, plain: URL, bytes: Data, source: URL) async throws {
        let metadata = await PhotoMetadata.read(photo)
        expect(metadata?.readable == true && metadata?.fileSize == Int64(bytes.count), "image size in bytes")
        expect(metadata?.pixelWidth == 8 && metadata?.pixelHeight == 4 && metadata?.orientation == .right, "oriented JPEG retains raw dimensions and orientation")
        expect(metadata?.camera == "Image Preview Fixture Camera" && metadata?.lens == "Fixture 50mm", "camera and lens tags")
        expect(metadata?.iso == 200 && abs((metadata?.exposureSeconds ?? 0) - 0.008) < 0.000001 && metadata?.aperture == 2.8,
               "ISO, shutter speed and aperture tags")
        expect(metadata?.capturedAt?.hasPrefix("2024-07-14 08:32:20") == true, "capture date retains local camera time")
        expect(metadata?.format == "JPEG" && metadata?.summary == "JPEG · 4 × 8", "a turned photo reports the size it is shown at")

        let noExif = await PhotoMetadata.read(plain)
        expect(noExif?.readable == true && noExif?.pixelWidth == 8 && noExif?.camera == nil && noExif?.capturedAt == nil,
               "metadata without EXIF")
        expect(noExif?.summary == "\(plain.pathExtension.uppercased()) · 8 × 4", "an upright photo reports its stored size")

        let byDate = PhotoOrdering.order([plain, photo].sorted { $0.lastPathComponent < $1.lastPathComponent }, by: .dateTaken)
        expect(byDate?.first == photo, "a photo taken in 2024 comes before one whose file was just created")

        // HEIC is what Apple Photos exports. The name carries an upper-case extension, as cameras write it.
        let exports = try directory("Photos Export", in: source.deletingLastPathComponent())
        let heic = exports.appendingPathComponent("IMG_0001.HEIC")
        try makeImage(heic, type: .heic, withEXIF: true, width: 64, height: 32)
        let listed = try FolderContents.read(exports).photos.map(\.lastPathComponent)
        expect(listed == ["IMG_0001.HEIC"], "a folder lists HEIC photos")
        let exported = await PhotoMetadata.read(heic)
        expect(exported?.summary == "HEIC · 32 × 64" && exported?.camera == "Image Preview Fixture Camera", "HEIC format, size and camera")
        let decoded = await PhotoImages.shared.image(heic, maxPixels: 512, thumbnail: true)
        expect(decoded?.width == 32 && decoded?.height == 64, "a HEIC thumbnail is decoded upright")
        let corrupt = source.appendingPathComponent("Broken.jpg")
        try Data([75, 0, 7]).write(to: corrupt)
        let broken = await PhotoMetadata.read(corrupt)
        expect(broken?.readable == false && broken?.fileSize == 3 && broken?.pixelWidth == nil, "unreadable image still reports the file size")
    }

    private static func checkFileFailures(
        _ organization: PhotoOrganization, source: URL, target: URL, samples: URL, photo: URL, fixture: URL
    ) async throws {
        let files = FileManager.default
        let sample = samples.appendingPathComponent("Sample.png")
        try files.copyItem(at: photo, to: sample)
        await rejects(.samplesReadOnly) { _ = try await organization.selectFile(sample) }
        let selected = try await organization.selectFile(photo)
        await rejects(.samplesReadOnly) { _ = try await organization.move(selected, to: samples) }

        let link = source.appendingPathComponent("Linked.png")
        try files.createSymbolicLink(at: link, withDestinationURL: photo)
        await rejects(.symbolicLink) { _ = try await organization.selectFile(link) }
        let linkedDirectory = fixture.appendingPathComponent("Linked Directory", isDirectory: true)
        try files.createSymbolicLink(at: linkedDirectory, withDestinationURL: target)
        await rejects(.symbolicLink) { _ = try await organization.move(selected, to: linkedDirectory) }
        await rejects(.unavailable) {
            _ = try await organization.move(selected, to: fixture.appendingPathComponent("Missing", isDirectory: true))
        }

        if geteuid() != 0 {
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: target.path)
            await rejects(.permission) { _ = try await organization.move(selected, to: target) }
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        }

        let databaseFailure = PhotoOrganization(databaseURL: photo.appendingPathComponent("Ratings.sqlite3"), samples: nil)
        await rejects(.ratingStorage) { _ = try await databaseFailure.rename(selected, to: "Rating Failure") }
        expect(files.fileExists(atPath: photo.path), "a rating storage failure leaves the photo where it was")

        let stale = source.appendingPathComponent("Replaced.png")
        try files.copyItem(at: photo, to: stale)
        try await organization.setRating(.four, for: stale)
        let staleSelection = try await organization.selectFile(stale)
        try files.moveItem(at: stale, to: source.appendingPathComponent("Previous Image.png"))
        try files.copyItem(at: photo, to: stale)
        let replacementRatings = try await organization.ratings(in: source)
        expect(replacementRatings[stale] == .unrated, "a replacement at the same path does not inherit the original rating")
        await rejects(.changed) { _ = try await organization.rename(staleSelection, to: "Unexpected Move") }
        expect(files.fileExists(atPath: stale.path), "a replaced source stays in place")
        let replacement = try await organization.selectFile(stale)
        let movedReplacement = try await organization.move(replacement, to: target).destination
        let targetRatings = try await organization.ratings(in: target)
        expect(targetRatings[movedReplacement] == .unrated, "moving the replacement does not transfer a stale rating")
    }

    private static func checkDestinationRace(_ organization: PhotoOrganization, source: URL, target: URL) async throws {
        let originalBytes = Data([12, 14, 255])
        let competitorBytes = Data([30, 45, 70])
        for index in 0..<24 {
            let name = "Race-\(index).jpg"
            let photo = source.appendingPathComponent(name)
            let destination = target.appendingPathComponent(name)
            try originalBytes.write(to: photo)
            let chosen = try await organization.selectFile(photo)
            let competitor = Task.detached {
                do {
                    try competitorBytes.write(to: destination, options: .withoutOverwriting)
                    return true
                } catch {
                    return false
                }
            }
            let moved: Bool
            do {
                _ = try await organization.move(chosen, to: target)
                moved = true
            } catch PhotoOrganizationError.conflict {
                moved = false
            }
            let competed = await competitor.value
            let finalBytes = try Data(contentsOf: destination)
            expect(moved != competed, "one operation wins the exclusive destination race")
            expect(finalBytes == (moved ? originalBytes : competitorBytes), "the winner's bytes survive the destination race")
            expect(FileManager.default.fileExists(atPath: photo.path) != moved, "a photo stays at its source if a race is lost")
        }
    }

    private static func makeImage(_ url: URL, type: UTType, withEXIF: Bool, width: Int = 8, height: Int = 4) throws {
        let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let bitmap, let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            fatalError("fixture image could not be created")
        }
        bitmap.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = bitmap.makeImage() else { fatalError("fixture image could not be rendered") }
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Image Preview", kCGImagePropertyTIFFModel: "Fixture Camera"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "Fixture 50mm",
                kCGImagePropertyExifExposureTime: 0.008,
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifISOSpeedRatings: [200],
                kCGImagePropertyExifDateTimeOriginal: "2024:07:14 08:32:20",
            ],
        ]
        CGImageDestinationAddImage(target, image, withEXIF ? properties as CFDictionary : nil)
        expect(CGImageDestinationFinalize(target), "ImageIO writes the fixture")
    }

    private static func directory(_ name: String, in parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private static func rejects(_ expected: PhotoOrganizationError, operation: () async throws -> Void) async {
        do {
            try await operation()
            fatalError("expected \(expected)")
        } catch let error as PhotoOrganizationError {
            expect(error == expected, "expected \(expected), got \(error)")
        } catch {
            fatalError("expected \(expected), got \(error)")
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }
}

private final class RatingsWhenShown: @unchecked Sendable {
    var hadRatings: Bool?
}
