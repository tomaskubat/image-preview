import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct WorkflowTests {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    @MainActor
    static func main() async throws {
        let files = FileManager.default
        let fixture = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("Image Preview Workflow \(UUID())", isDirectory: true)
        try files.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: fixture) }
        let source = fixture.appendingPathComponent("Source", isDirectory: true)
        let destination = fixture.appendingPathComponent("Move Target", isDirectory: true)
        let exports = fixture.appendingPathComponent("Export Target", isDirectory: true)
        for directory in [source, destination, exports] {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
        }

        let beach = source.appendingPathComponent("Beach.JPG")
        let cliff = source.appendingPathComponent("Cliff.JPG")
        let portrait = source.appendingPathComponent("Portrait.JPG")
        try makeJPEG(at: beach, color: (0.25, 0.6, 0.8))
        try makeJPEG(at: cliff, color: (0.45, 0.3, 0.1))
        try makeJPEG(at: portrait, color: (0.7, 0.3, 0.2), withEXIF: true)
        let originalBytes = try Data(contentsOf: portrait)
        let beachBytes = try Data(contentsOf: beach)
        let cliffBytes = try Data(contentsOf: cliff)

        guard let defaults = UserDefaults(suiteName: "ImagePreview.WorkflowTests.\(UUID())") else {
            throw Failure(description: "Could not create isolated workflow preferences")
        }
        defaults.setVolatileDomain(["ImagePreviewTestMode": true], forName: UserDefaults.argumentDomain)
        try expect(defaults.bool(forKey: "ImagePreviewTestMode"), "workflow uses volatile test-mode preferences")
        let database = fixture.appendingPathComponent("Ratings.sqlite3")
        let browser = Browser(defaults: defaults, samples: nil, organization: PhotoOrganization(databaseURL: database, samples: nil))
        browser.open(source)
        try await waitForFolder(browser, source, photoCount: 3)
        try expect(browser.photos == [beach, cliff, portrait], "the source shows the three JPEGs in order")
        browser.select(portrait)

        for rating in PhotoRating.allCases.dropFirst() {
            try await browser.setRating(rating, for: portrait)
            try expect(browser.rating(of: portrait) == rating, "Browser applies \(rating.title) to the selected photo")
        }
        try await browser.setRating(.unrated, for: portrait)
        try expect(browser.rating(of: portrait) == .unrated, "clearing a rating restores Unrated")
        try await browser.setRating(.five, for: portrait)
        browser.setRatingFilter(.rating(.five))
        try expect(browser.photos == [portrait] && browser.selected == [portrait], "five-star filter retains the rated selection")
        browser.setRatingFilter(.rating(.unrated))
        try expect(browser.photos == [beach, cliff] && browser.active == beach, "unrated filter excludes the rated photo")
        browser.setRatingFilter(.all)
        try expect(browser.photos == [beach, cliff, portrait], "clearing the filter restores all photos")
        try expect(try Data(contentsOf: portrait) == originalBytes, "rating and filtering preserve the JPEG bytes")

        let metadata = await PhotoMetadata.read(portrait)
        try expect(metadata?.readable == true && metadata?.pixelWidth == 96 && metadata?.pixelHeight == 64
                   && metadata?.orientation == .right, "EXIF portrait has the expected raw dimensions and orientation")
        try expect(metadata?.camera == "Image Preview QA Fixture Camera" && metadata?.lens == "Fixture 50mm"
                   && metadata?.iso == 200 && metadata?.aperture == 2.8 && metadata?.exposureSeconds == 0.008
                   && metadata?.capturedAt == "2024-07-14 08:32:20", "the portrait's camera and exposure metadata match the fixture")
        let plainMetadata = await PhotoMetadata.read(beach)
        try expect(plainMetadata?.readable == true && plainMetadata?.camera == nil && plainMetadata?.iso == nil,
                   "the untagged photo has no metadata from the portrait")
        print("PASS Browser listing, ratings 0–5, filters, and EXIF")

        browser.select(portrait)
        let selection = try await browser.prepareLocationChange(for: portrait)
        do {
            try await browser.confirmLocationChange(.rename(selection), name: "Beach")
            throw Failure(description: "Rename accepted an existing destination")
        } catch PhotoOrganizationError.conflict {
            try expect(try Data(contentsOf: beach) == beachBytes && Data(contentsOf: portrait) == originalBytes,
                       "the rename collision preserves both files")
            try expect(browser.rating(of: beach) == .unrated && browser.rating(of: portrait) == .five,
                       "the rename collision preserves both ratings")
        }

        let renamed = source.appendingPathComponent("Portrait Reviewed.JPG")
        try await browser.confirmLocationChange(.rename(selection), name: "Portrait Reviewed")
        try await waitForFolder(browser, source, photoCount: 3)
        try expect(browser.active == renamed && browser.rating(of: renamed) == .five,
                   "rename preserves the selection, uppercase extension and rating")
        try expect(try Data(contentsOf: renamed) == originalBytes && !files.fileExists(atPath: portrait.path),
                   "the renamed file replaces only its old path")

        browser.show()
        try expect(browser.viewedPhoto == renamed, "the renamed photo opens from the Browser selection")
        let moving = try await browser.prepareLocationChange(for: renamed)
        try await browser.confirmLocationChange(.move(moving, to: destination), name: "")
        try await waitForFolder(browser, source, photoCount: 2)
        try expect(browser.session == nil && browser.photos == [beach, cliff] && !files.fileExists(atPath: renamed.path),
                   "moving the open photo closes the viewer and removes only that photo from the source")
        try expect(try Data(contentsOf: beach) == beachBytes && Data(contentsOf: cliff) == cliffBytes,
                   "the other source photos remain byte-identical")

        let reopened = Browser(defaults: defaults, samples: nil, organization: PhotoOrganization(databaseURL: database, samples: nil))
        reopened.open(destination)
        try await waitForFolder(reopened, destination, photoCount: 1)
        let moved = destination.appendingPathComponent(renamed.lastPathComponent)
        try expect(reopened.photos == [moved] && reopened.rating(of: moved) == .five,
                   "a fresh Browser and SQLite connection find the moved photo with its rating")
        try expect(try Data(contentsOf: moved) == originalBytes, "the moved JPEG is byte-identical")
        print("PASS rename collision, rename, move, and rating persistence")

        reopened.select(moved)
        reopened.show()
        guard let editing = reopened.viewedPhoto else { throw Failure(description: "Browser did not open the moved photo") }
        let engine = EditEngine()
        let previewSource = try await engine.makePreviewSource(from: editing, maxPixelSize: 48)
        try expect(previewSource.pixelSize == CGSize(width: 32, height: 48), "the reduced preview applies the source EXIF orientation")
        let recipe = EditRecipe(quarterTurnsClockwise: 1, crop: CGRect(x: 0, y: 0, width: 0.5, height: 1),
                                exposure: 0.5, contrast: 0.8, saturation: 0)
        let preview = try await engine.preview(previewSource, applying: recipe)
        try expect(preview.width == 48 && preview.height == 16, "preview combines crop and quarter-turn at preview resolution")
        let copy = exports.appendingPathComponent("Portrait Edited.png")
        try await engine.exportCopy(from: previewSource, to: copy, format: .png, applying: recipe)
        let copyBytes = try Data(contentsOf: copy)
        do {
            try await engine.exportCopy(from: previewSource, to: copy, format: .png, applying: .original)
            throw Failure(description: "Export accepted an already published destination")
        } catch EditEngineError.destinationExists {
            try expect(try Data(contentsOf: copy) == copyBytes, "a conflicting export preserves the existing copy")
        }

        reopened.closeViewer()
        reopened.open(exports)
        try await waitForFolder(reopened, exports, photoCount: 1)
        try expect(reopened.photos == [copy] && reopened.rating(of: copy) == .unrated, "Browser lists the export as a separate unrated photo")
        reopened.show()
        try expect(reopened.viewedPhoto == copy, "Browser opens the exported photo")
        let copyMetadata = await PhotoMetadata.read(copy)
        try expect(copyMetadata?.pixelWidth == 96 && copyMetadata?.pixelHeight == 32 && copyMetadata?.camera == nil,
                   "the export uses full-resolution edits and omits the source camera metadata")
        guard let exportImage = CGImageSourceCreateWithData(copyBytes as CFData, nil) else {
            throw Failure(description: "Exported bytes do not decode as an image")
        }
        try expect(CGImageSourceGetType(exportImage) as String? == UTType.png.identifier && copyBytes != originalBytes,
                   "the published image has PNG encoding and distinct bytes")
        try expect(try Data(contentsOf: moved) == originalBytes, "preview and export preserve the moved JPEG bytes")
        try expect(try files.contentsOfDirectory(atPath: exports.path) == [copy.lastPathComponent],
                   "successful and conflicting exports leave no staging files")
        print("PASS edit preview, export, and reopening the edited copy in Browser")
    }

    @MainActor
    private static func waitForFolder(_ browser: Browser, _ folder: URL, photoCount: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (browser.loading || !browser.hasRatingSnapshot) && browser.folderError == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let currentPath = browser.folder?.resolvingSymlinksInPath().path
        let expectedPath = folder.resolvingSymlinksInPath().path
        let folderError = browser.folderError ?? "none"
        let ratingError = browser.ratingError ?? "none"
        try expect(currentPath == expectedPath && !browser.loading && browser.hasRatingSnapshot && browser.folderError == nil
                   && browser.ratingError == nil && browser.folderPhotoCount == photoCount,
                   "Expected \(photoCount) photos and ratings in \(expectedPath). Found \(browser.folderPhotoCount) photos in \(currentPath ?? "no folder"). Folder error \(folderError), rating error \(ratingError), loading \(browser.loading), ratings ready \(browser.hasRatingSnapshot).")
    }

    private static func makeJPEG(at url: URL, color: (CGFloat, CGFloat, CGFloat), withEXIF: Bool = false) throws {
        let bounds = CGRect(x: 0, y: 0, width: 96, height: 64)
        guard let bitmap = CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Failure(description: "Could not create fixture \(url.lastPathComponent)")
        }
        bitmap.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
        bitmap.fill(bounds)
        bitmap.setFillColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
        guard let image = bitmap.makeImage() else { throw Failure(description: "Could not render fixture pixels") }
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Image Preview QA", kCGImagePropertyTIFFModel: "Fixture Camera"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "Fixture 50mm",
                kCGImagePropertyExifExposureTime: 0.008,
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifISOSpeedRatings: [200],
                kCGImagePropertyExifDateTimeOriginal: "2024:07:14 08:32:20",
            ],
        ]
        CGImageDestinationAddImage(output, image, withEXIF ? metadata as CFDictionary : nil)
        try expect(CGImageDestinationFinalize(output), "ImageIO writes \(url.lastPathComponent)")
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(description: message) }
    }
}
