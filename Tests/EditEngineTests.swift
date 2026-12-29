import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct EditEngineTests {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private struct Pixel: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let alpha: UInt8

        init(_ red: UInt8, _ green: UInt8, _ blue: UInt8, _ alpha: UInt8 = 255) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        var bytes: [UInt8] { [red, green, blue, alpha] }

        func isNear(_ expected: Self, tolerance: Int = 0) -> Bool {
            zip(bytes, expected.bytes).allSatisfy { abs(Int($0) - Int($1)) <= tolerance }
        }
    }

    private static let rgba = CGBitmapInfo.byteOrder32Big.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    )
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let red = Pixel(255, 0, 0)
    private static let green = Pixel(0, 255, 0)
    private static let blue = Pixel(0, 0, 255)
    private static let yellow = Pixel(255, 255, 0)

    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Image Preview Edit \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = EditEngine()

        try await orientations(engine, in: folder)
        print("PASS EXIF and editor rotation, normalized cropping, reduced preview, full-resolution export")
        try await adjustments(engine, in: folder)
        print("PASS exposure, contrast, saturation, and unchanged original preview")
        try await outputFormats(engine, in: folder)
        print("PASS JPEG matte, PNG transparency and high bit depth, metadata privacy, unchanged source")
        try await exclusivePublication(engine, in: folder)
        print("PASS existing paths, source aliases, concurrent export, and staging cleanup")
        try await appBundleProtection(in: folder)
        print("PASS bundle export protection, Finder aliases, symbolic links, and sample export outside the bundle")
        try await renamedDestination(in: folder)
        print("PASS safe staging cleanup when the destination is renamed and replaced")
        try await browserExportRefresh(engine, in: folder)
        print("PASS browser export refresh preserves selection, scroll, filter, and viewer context")
        try await sourceChanges(engine, in: folder)
        print("PASS changes to the opened source invalidate the editor snapshot")
        try await invalidInputs(engine, in: folder)
        print("PASS invalid crop, adjustment, photo, and cancellation handling")
        try await conversions(engine, in: folder)
        print("PASS resize presets and sizes, format export, kept and omitted metadata, duplicate")
        try await fileActions(in: folder)
        print("PASS commands on a selection with Undo and Redo: trash, rename, move, duplicate, resize in place, export")
    }

    /// The commands of the window on one photo and on a selection, each taken back and done again.
    @MainActor
    private static func fileActions(in parent: URL) async throws {
        let files = FileManager.default
        let album = parent.appendingPathComponent("Actions", isDirectory: true)
        let elsewhere = parent.appendingPathComponent("Actions Elsewhere", isDirectory: true)
        let bin = parent.appendingPathComponent("Actions Trash", isDirectory: true)
        for folder in [album, elsewhere, bin] { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        let image = try bitmap(width: 200, height: 100) { x, _ in x < 100 ? red : blue }
        for number in 1...4 { try write(image, as: .jpeg, to: album.appendingPathComponent("IMG \(number).jpg")) }

        let suite = "image-preview-actions-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let browser = Browser(
            defaults: defaults, samples: nil, organization: PhotoOrganization(databaseURL: nil, samples: nil),
            moveToTrash: { photo in
                let trashed = bin.appendingPathComponent(UUID().uuidString + " " + photo.lastPathComponent)
                try FileManager.default.moveItem(at: photo, to: trashed)
                return trashed
            }
        )
        browser.open(album)
        try await waitForBrowser { !browser.loading && browser.photos.count == 4 }
        let undo = UndoManager()
        let actions = PhotoFileActions()
        actions.browser = browser
        actions.undoManager = undo
        func names(_ folder: URL = album) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        func settle() async throws {
            try await waitForBrowser { !actions.isBusy }
            try await waitForBrowser { !browser.loading }
        }
        func width(_ name: String) -> Int {
            guard let source = CGImageSourceCreateWithURL(album.appendingPathComponent(name) as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return 0 }
            return properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        }
        let original = ["IMG 1.jpg", "IMG 2.jpg", "IMG 3.jpg", "IMG 4.jpg"]
        let photos = browser.photos

        // Trash, taken back and done again.
        actions.trash([photos[0]])
        try await settle()
        try expect(names() == Array(original.dropFirst()) && undo.canUndo && undo.undoActionName == "Move to Trash", "a trashed photo can be undone")
        undo.undo()
        try await settle()
        try expect(names() == original && undo.canRedo && undo.redoActionName == "Move to Trash", "Undo puts the photo back from the Trash")
        try await waitForBrowser { browser.photos.count == 4 }
        undo.redo()
        try await settle()
        try expect(names() == Array(original.dropFirst()), "Redo moves it to the Trash again")
        undo.undo()
        try await settle()
        try expect(names() == original, "a second Undo puts it back once more")
        try await waitForBrowser { browser.photos.count == 4 }

        // A numbered rename of the selection.
        browser.select(photos[0])
        browser.select(photos[3], modifiers: .shift)
        actions.rename(photos, base: "Trip", start: 9)
        try await settle()
        try expect(names() == ["Trip 09.jpg", "Trip 10.jpg", "Trip 11.jpg", "Trip 12.jpg"], "the selection is numbered with padded numbers: \(names())")
        try expect(undo.undoActionName == "Rename 4 Photos", "the rename is one step of Undo")
        try await waitForBrowser { browser.photos.map(\.lastPathComponent) == names() }
        try expect(browser.selected.map(\.lastPathComponent).sorted() == names(), "the renamed photos stay selected: \(browser.selected.map(\.lastPathComponent).sorted())")
        undo.undo()
        try await settle()
        try expect(names() == original, "Undo gives every photo its name back: \(names())")

        // A name that is taken leaves that photo alone and reports it.
        actions.rename([photos[0], photos[1]], base: "IMG", start: 2)
        try await settle()
        guard case .failure? = actions.notice else { throw EditEngineError.encodingFailed }
        try expect(names() == ["IMG 1.jpg", "IMG 2.jpg", "IMG 3.jpg", "IMG 4.jpg"], "a rename onto existing names changes nothing: \(names())")
        actions.notice = nil

        // Moving two photos and taking it back.
        try await waitForBrowser { browser.photos.count == 4 }
        actions.move([photos[0], photos[1]], to: elsewhere)
        try await settle()
        try expect(names() == ["IMG 3.jpg", "IMG 4.jpg"] && names(elsewhere) == ["IMG 1.jpg", "IMG 2.jpg"], "the selection moves together")
        try await waitForBrowser { browser.photos.count == 2 }
        undo.undo()
        try await settle()
        try expect(names() == original && names(elsewhere).isEmpty, "Undo moves the photos back")
        try await waitForBrowser { browser.photos.count == 4 }

        // A duplicate, which Undo sends to the Trash.
        actions.duplicate([photos[0]])
        try await settle()
        try expect(names().contains("IMG 1 copy.jpg"), "Duplicate makes a copy")
        try await waitForBrowser { browser.active?.lastPathComponent == "IMG 1 copy.jpg" }
        undo.undo()
        try await settle()
        try expect(names() == original, "Undo removes the copy")
        try await waitForBrowser { browser.photos.count == 4 }

        // Resize in place: the original goes to the Trash and comes back with Undo. The rating stays with the photo.
        try await browser.setRating(.three, for: photos[0])
        try await waitForBrowser { browser.rating(of: photos[0]) == .three }
        let revision = browser.photoRevision
        actions.convert(PhotoConversionRequest(photos: [photos[0], photos[1]], longEdge: 100, destination: .replace), name: "Resize", progress: "Resizing")
        try await settle()
        try expect(names() == original && width("IMG 1.jpg") == 100 && width("IMG 2.jpg") == 100 && width("IMG 3.jpg") == 200,
                   "the chosen photos are resized in place: \(names()) \(width("IMG 1.jpg"))")
        try expect(names(bin).filter { $0.hasSuffix("IMG 1.jpg") }.count >= 1 && browser.photoRevision > revision, "the original is in the Trash and the photo is drawn again")
        try await waitForBrowser { browser.rating(of: photos[0]) == .three }
        try expect(undo.undoActionName == "Resize 2 Photos", "the resize is one step of Undo")
        undo.undo()
        try await settle()
        try expect(names() == original && width("IMG 1.jpg") == 200 && width("IMG 2.jpg") == 200, "Undo brings the originals back")
        undo.redo()
        try await settle()
        try expect(width("IMG 1.jpg") == 100 && width("IMG 2.jpg") == 100, "Redo puts the resized photos in place again")
        undo.undo()
        try await settle()
        try expect(width("IMG 1.jpg") == 200, "and Undo restores the originals again")

        // A photo that is already small enough is left alone.
        actions.convert(PhotoConversionRequest(photos: [photos[2]], longEdge: 400, destination: .replace), name: "Resize", progress: "Resizing")
        try await settle()
        try expect(width("IMG 3.jpg") == 200, "Resize never enlarges")
        actions.notice = nil

        // Export of a selection into a folder, with names that do not collide.
        try Data().write(to: elsewhere.appendingPathComponent("IMG 1.png"))
        actions.convert(
            PhotoConversionRequest(photos: [photos[0], photos[1]], format: .png, destination: .folder(elsewhere)),
            name: "Export", progress: "Exporting"
        )
        try await settle()
        try expect(names(elsewhere) == ["IMG 1 2.png", "IMG 1.png", "IMG 2.png"], "exports get their own names: \(names(elsewhere))")
        guard case .finished? = actions.notice else { throw EditEngineError.encodingFailed }
        actions.notice = nil
        undo.undo()
        try await settle()
        try expect(names(elsewhere) == ["IMG 1.png"] && names() == original, "Undo removes only the exported copies")

        // One copy saved next to its photo is selected in the grid and needs no notice. Saved elsewhere, the notice tells where it is.
        actions.convert(
            PhotoConversionRequest(photos: [photos[0]], longEdge: 100, destination: .file(album.appendingPathComponent("IMG 1 small.jpg"))),
            name: "Resize", progress: "Resizing"
        )
        try await settle()
        try await waitForBrowser { browser.active?.lastPathComponent == "IMG 1 small.jpg" }
        try expect(actions.notice == nil && browser.selected.map(\.lastPathComponent) == ["IMG 1 small.jpg"] && width("IMG 1 small.jpg") == 100,
                   "a resized copy next to its photo is selected without a notice")
        undo.undo()
        try await settle()
        try expect(names() == original, "Undo removes the resized copy")
        actions.convert(
            PhotoConversionRequest(photos: [photos[0]], longEdge: 100, destination: .file(elsewhere.appendingPathComponent("IMG 1 small.jpg"))),
            name: "Resize", progress: "Resizing"
        )
        try await settle()
        guard case .exported? = actions.notice else { throw EditEngineError.encodingFailed }
        actions.notice = nil
        undo.undo()
        try await settle()
        try expect(names(elsewhere) == ["IMG 1.png"] && names() == original, "a copy saved in another folder is announced and Undo removes it")

        // A Live Photo is a still and a video of the same name. The still carries the pair's identifier.
        let liveFile = album.appendingPathComponent("LIVE_1.jpg")
        try write(image, as: .jpeg, to: liveFile, properties: [kCGImagePropertyMakerAppleDictionary: ["17": "0F5A-PAIR"]])
        try Data("video".utf8).write(to: album.appendingPathComponent("LIVE_1.MOV"))
        // A clip that only shares its name with a plain photo is not part of one.
        try Data("clip".utf8).write(to: album.appendingPathComponent("IMG 4.mov"))
        try expect(LivePhoto.video(of: liveFile)?.lastPathComponent == "LIVE_1.MOV", "a still with the pair identifier finds its video")
        try expect(LivePhoto.video(of: photos[3]) == nil && LivePhoto.video(of: photos[2]) == nil, "a same-named clip does not make a Live Photo")
        let liveBadge = await LivePhotoBadges.shared.isLive(liveFile)
        let plainBadge = await LivePhotoBadges.shared.isLive(photos[3])
        try expect(liveBadge && !plainBadge, "only the Live Photo gets the badge")
        browser.filesChanged(in: [album])
        try await waitForBrowser { !browser.loading && browser.photos.count == 5 }
        // The grid's own spelling of the path, which is the one its commands take.
        guard let live = browser.photos.first(where: { $0.lastPathComponent == "LIVE_1.jpg" }) else { throw EditEngineError.encodingFailed }
        let withLive = original + ["IMG 4.mov", "LIVE_1.MOV", "LIVE_1.jpg"]

        actions.trash([live, photos[3]])
        try await settle()
        try expect(names() == ["IMG 1.jpg", "IMG 2.jpg", "IMG 3.jpg", "IMG 4.mov"], "the video goes to the Trash with its photo, the clip stays: \(names())")
        undo.undo()
        try await settle()
        try expect(names() == withLive.sorted(), "Undo puts the photo and its video back: \(names())")
        try await waitForBrowser { browser.photos.count == 5 }

        actions.rename(live, to: "Party")
        try await settle()
        try expect(names().contains("Party.jpg") && names().contains("Party.MOV") && !names().contains("LIVE_1.MOV"), "the video is renamed with its photo: \(names())")
        undo.undo()
        try await settle()
        try expect(names() == withLive.sorted(), "Undo gives both their names back: \(names())")
        try await waitForBrowser { browser.photos.contains(live) }

        actions.move([live], to: elsewhere)
        try await settle()
        try expect(names(elsewhere) == ["IMG 1.png", "LIVE_1.MOV", "LIVE_1.jpg"], "the video moves with its photo: \(names(elsewhere))")
        undo.undo()
        try await settle()
        try expect(names() == withLive.sorted() && names(elsewhere) == ["IMG 1.png"], "Undo moves both back")
        try await waitForBrowser { browser.photos.contains(live) }

        actions.duplicate([live])
        try await settle()
        try expect(names().contains("LIVE_1 copy.jpg") && names().contains("LIVE_1 copy.MOV"), "Duplicate copies the video too: \(names())")
        undo.undo()
        try await settle()
        try expect(names() == withLive.sorted(), "Undo removes both copies: \(names())")
        try await waitForBrowser { browser.photos.contains(live) && browser.photos.count == 5 }

        // A video that cannot follow keeps the photo where it was.
        try Data("taken".utf8).write(to: elsewhere.appendingPathComponent("LIVE_1.MOV"))
        actions.move([live], to: elsewhere)
        try await settle()
        guard case .failure? = actions.notice else { throw EditEngineError.encodingFailed }
        actions.notice = nil
        try expect(names() == withLive.sorted() && names(elsewhere) == ["IMG 1.png", "LIVE_1.MOV"], "a Live Photo is never split: \(names()) \(names(elsewhere))")
    }

    private static func conversions(_ engine: EditEngine, in parent: URL) async throws {
        let folder = parent.appendingPathComponent("Conversions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        let portrait = PhotoResizePlan(width: 3000, height: 4000)
        try expect(portrait.offers(.small) && portrait.offers(.medium) && portrait.offers(.large), "a large photo offers every preset")
        try expect(portrait.suggestedLongEdge == 2048 && portrait.size(longEdge: 2048) == (1536, 2048), "medium keeps the proportions of a portrait")
        try expect(portrait.longEdge(forWidth: 1500) == 2000 && portrait.longEdge(forHeight: 1000) == 1000, "a typed side gives the long edge")
        try expect(portrait.size(longEdge: 9000) == (3000, 4000) && portrait.percent(longEdge: 1000) == 25, "a photo is never enlarged")
        let small = PhotoResizePlan(width: 1280, height: 900)
        try expect(small.offers(.small) && !small.offers(.medium) && small.suggestedLongEdge == 1024, "presets larger than the photo are not offered")
        try expect(PhotoResizePlan(width: 640, height: 480).suggestedLongEdge == 320, "a small photo starts at half its size")
        try expect(EditExportFormat(contentType: .heic) == .heic && EditExportFormat(contentType: .webP) == nil, "only writable formats match")

        // 96 × 48 stored pixels, shown as 48 × 96 after orientation 6.
        let source = folder.appendingPathComponent("Turned.jpg")
        try write(bitmap(width: 96, height: 48) { x, _ in x < 48 ? red : blue }, as: .jpeg, to: source, properties: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Fixture Camera"],
        ])
        let original = try Data(contentsOf: source)

        for format in EditExportFormat.allCases {
            let copy = folder.appendingPathComponent("Export.\(format.fileExtension)")
            try await engine.convert(source, to: copy, PhotoConversion(format: format))
            let image = try read(copy)
            let written = try properties(copy)
            try expect(image.width == 48 && image.height == 96, "\(format.title) export is upright at full size")
            try expect((written[kCGImagePropertyOrientation] as? Int ?? 1) == 1, "\(format.title) export has no pending rotation")
            let model = (written[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String
            try expect(model == "Fixture Camera" && written[kCGImagePropertyGPSDictionary] != nil, "\(format.title) export keeps camera and location")
            let type = CGImageSourceCreateWithURL(copy as CFURL, nil).flatMap(CGImageSourceGetType) as String?
            try expect(type == format.contentType.identifier, "\(format.title) export is written in its format")
        }
        let bare = folder.appendingPathComponent("Bare.jpg")
        try await engine.convert(source, to: bare, PhotoConversion(format: .jpeg, keepsMetadata: false))
        let bareProperties = try properties(bare)
        try expect(bareProperties[kCGImagePropertyGPSDictionary] == nil && bareProperties[kCGImagePropertyTIFFDictionary] == nil
                   || (bareProperties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil,
                   "an export without metadata omits camera and location")

        let resized = folder.appendingPathComponent("Resized.jpg")
        try await engine.convert(source, to: resized, PhotoConversion(format: .jpeg, longEdge: 32))
        let plan = PhotoResizePlan(width: 48, height: 96)
        let smaller = try read(resized)
        try expect((smaller.width, smaller.height) == plan.size(longEdge: 32), "the resized copy has the size the sheet shows")
        try expect(try pixel(smaller, x: 8, y: 4).isNear(red, tolerance: 40), "the resized copy keeps the picture")
        try await expectFailure(.destinationExists) {
            try await engine.convert(source, to: resized, PhotoConversion(format: .jpeg, longEdge: 16))
        }
        try await expectFailure(.destinationExists) {
            try await engine.convert(source, to: source, PhotoConversion(format: .jpeg, longEdge: 16))
        }
        try expect(try Data(contentsOf: source) == original, "export and resize to a copy leave the source byte-identical")

        let transparent = folder.appendingPathComponent("Clear.png")
        try write(bitmap(width: 16, height: 16) { _, _ in Pixel(0, 0, 0, 0) }, as: .png, to: transparent)
        let matte = folder.appendingPathComponent("Clear.jpg")
        try await engine.convert(transparent, to: matte, PhotoConversion(format: .jpeg))
        try expect(try pixel(read(matte), x: 8, y: 8).isNear(Pixel(255, 255, 255), tolerance: 2), "transparency turns white in JPEG")

        let first = try await engine.duplicate(source)
        let second = try await engine.duplicate(source)
        try expect(first.lastPathComponent == "Turned copy.jpg" && second.lastPathComponent == "Turned copy 2.jpg", "duplicates take free names")
        try expect(try Data(contentsOf: first) == original && Data(contentsOf: second) == original, "a duplicate is byte-identical")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".image-preview-export") }
        try expect(leftovers.isEmpty, "no staging folder is left behind")
    }

    private static func orientations(_ engine: EditEngine, in folder: URL) async throws {
        let fixture = try bitmap(width: 64, height: 40) { x, y in
            if y < 20 { return x < 32 ? red : green }
            return x < 32 ? blue : yellow
        }
        let expected: [[Pixel]] = [
            [red, green, blue, yellow], [green, red, yellow, blue],
            [yellow, blue, green, red], [blue, yellow, red, green],
            [red, blue, green, yellow], [blue, red, yellow, green],
            [yellow, green, blue, red], [green, yellow, red, blue],
        ]
        for orientation in 1...8 {
            let original = folder.appendingPathComponent("Orientation \(orientation).jpg")
            try write(fixture, as: .jpeg, to: original, properties: [kCGImagePropertyOrientation: orientation])
            let preview = try await engine.makePreviewSource(from: original, maxPixelSize: 24)
            let previewImage = try await engine.preview(preview, applying: .original)
            try expect(max(previewImage.width, previewImage.height) == 24, "preview dimensions for EXIF \(orientation)")
            try expect(preview.pixelSize == CGSize(width: previewImage.width, height: previewImage.height), "preview source size")
            try expectCorners(previewImage, near: expected[orientation - 1], name: "preview EXIF \(orientation)")

            let exported = folder.appendingPathComponent("Oriented \(orientation).png")
            try await export(engine, from: original, to: exported, format: .png, applying: .original)
            let image = try read(exported)
            try expect(image.width == (orientation < 5 ? 64 : 40) && image.height == (orientation < 5 ? 40 : 64),
                       "full-resolution dimensions for EXIF \(orientation)")
            try expectCorners(image, near: expected[orientation - 1], name: "export EXIF \(orientation)")
        }

        let oriented = folder.appendingPathComponent("Orientation 6.jpg")
        let cropped = folder.appendingPathComponent("Cropped.png")
        let orientedPreview = try await engine.makePreviewSource(from: oriented, maxPixelSize: 24)
        let half = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        var recipe = EditRecipe(quarterTurnsClockwise: 1, crop: half)
        let rotated = try await engine.preview(orientedPreview, applying: recipe)
        try expect(rotated.width == Int(orientedPreview.pixelSize.height), "edit rotation swaps dimensions")
        try expectCorners(rotated, near: [yellow, blue, yellow, blue], name: "preview crop before rotation")
        try await export(engine, from: oriented, to: cropped, format: .png, applying: recipe)
        let full = try read(cropped)
        try expect(full.width == 64 && full.height == 20, "full-resolution crop dimensions")
        try expectCorners(full, near: [yellow, blue, yellow, blue], name: "export crop before rotation")

        try expect(recipe.displayCrop == CGRect(x: 0, y: 0, width: 1, height: 0.5), "rotated crop overlay")
        let display = CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        for turns in [-100, -1, 0, 1, 2, 3, 100] {
            recipe.quarterTurnsClockwise = turns
            recipe.displayCrop = display
            try expect(recipe.displayCrop == display, "display crop round trip for \(turns) turns")
        }
        recipe = EditRecipe(quarterTurnsClockwise: -1, crop: CGRect(x: 0.99999, y: 0.99999, width: 0.00001, height: 0.00001))
        let lastPixel = try await engine.preview(orientedPreview, applying: recipe)
        try expect(lastPixel.width == 1 && lastPixel.height == 1, "subpixel crop retains a single pixel")

        let panorama = folder.appendingPathComponent("Panorama.png")
        try write(bitmap(width: 4096, height: 1) { _, _ in green }, as: .png, to: panorama)
        let panoramaPreview = try await engine.makePreviewSource(from: panorama, maxPixelSize: 128)
        try expect(panoramaPreview.pixelSize == CGSize(width: 128, height: 1), "thin panorama preview dimensions")
    }

    private static func adjustments(_ engine: EditEngine, in folder: URL) async throws {
        let url = folder.appendingPathComponent("Adjustments.png")
        let fixture = try bitmap(width: 32, height: 32) { x, y in
            if y < 16 { return red }
            return x < 16 ? Pixel(100, 100, 100) : Pixel(210, 210, 210)
        }
        try write(fixture, as: .png, to: url)
        let source = try await engine.makePreviewSource(from: url, maxPixelSize: 32)
        let before = try await engine.preview(source, applying: .original)
        let gray = try await engine.preview(source, applying: EditRecipe(saturation: 0))
        let grayPixel = try pixel(gray, x: 8, y: 8)
        try expect(grayPixel.red == grayPixel.green && grayPixel.red == grayPixel.blue, "zero saturation makes red gray")

        let exposed = try await engine.preview(source, applying: EditRecipe(exposure: 1))
        let exposedPixel = try pixel(exposed, x: 8, y: 24)
        try expect(exposedPixel.red > 120 && exposedPixel.red < 160, "one stop brightens mid-gray")

        let flat = try await engine.preview(source, applying: EditRecipe(contrast: 0.5))
        let dark = try pixel(flat, x: 8, y: 24)
        let bright = try pixel(flat, x: 24, y: 24)
        try expect(dark.red > 100 && bright.red < 210 && bright.red > dark.red, "lower contrast brings tones closer")
        let exported = folder.appendingPathComponent("Combined Adjustments.png")
        let combined = EditRecipe(exposure: 0.5, contrast: 0.8, saturation: 0.4)
        let edited = try await engine.preview(source, applying: combined)
        try await export(engine, from: url, to: exported, format: .png, applying: combined)
        let exportedPixel = try pixel(read(exported), x: 8, y: 8)
        let editedPixel = try pixel(edited, x: 8, y: 8)
        try expect(editedPixel.isNear(exportedPixel), "preview and export use the same adjustments")
        let originalPixel = try pixel(before, x: 8, y: 8)
        try expect(originalPixel == red, "original preview stays unedited")
    }

    private static func outputFormats(_ engine: EditEngine, in folder: URL) async throws {
        let source = folder.appendingPathComponent("Transparent.png")
        let transparent = Pixel(0, 0, 0, 0)
        let halfRed = Pixel(128, 0, 0, 128)
        try write(bitmap(width: 64, height: 32) { x, _ in x < 32 ? transparent : halfRed }, as: .png, to: source)
        let original = try Data(contentsOf: source)
        let png = folder.appendingPathComponent("Transparent Copy.png")
        let jpeg = folder.appendingPathComponent("Matte Copy.jpg")
        try await export(engine, from: source, to: png, format: .png, applying: .original)
        try await export(engine, from: source, to: jpeg, format: .jpeg, applying: .original)
        let pngImage = try read(png)
        let pngClear = try pixel(pngImage, x: 8, y: 8)
        let pngHalf = try pixel(pngImage, x: 48, y: 8)
        try expect(pngClear == transparent && pngHalf.isNear(halfRed, tolerance: 1), "PNG alpha is retained")
        let jpegImage = try read(jpeg)
        let jpegClear = try pixel(jpegImage, x: 8, y: 8)
        let jpegHalf = try pixel(jpegImage, x: 48, y: 8)
        try expect(jpegClear.isNear(Pixel(255, 255, 255), tolerance: 1), "JPEG transparent area is filled white")
        try expect(jpegHalf.red >= 250 && jpegHalf.green > 128 && jpegHalf.green < 245 && jpegHalf.alpha == 255,
                   "JPEG half-alpha composites over white")
        try expect(try Data(contentsOf: source) == original, "source PNG stays byte-identical")

        let tagged = folder.appendingPathComponent("Tagged.jpg")
        let copy = folder.appendingPathComponent("Untagged.jpg")
        try write(bitmap(width: 32, height: 16) { _, _ in red }, as: .jpeg, to: tagged, properties: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Private fixture"],
        ])
        let taggedBytes = try Data(contentsOf: tagged)
        let inputProperties = try properties(tagged)
        try expect(inputProperties[kCGImagePropertyGPSDictionary] != nil, "fixture contains GPS metadata")
        let inputEXIF = inputProperties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        try expect(inputEXIF?[kCGImagePropertyExifUserComment] as? String == "Private fixture", "fixture contains EXIF comment")
        try await export(engine, from: tagged, to: copy, format: .jpeg, applying: .original)
        let outputProperties = try properties(copy)
        let outputEXIF = outputProperties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        try expect(outputProperties[kCGImagePropertyGPSDictionary] == nil && outputEXIF?[kCGImagePropertyExifUserComment] == nil,
                   "JPEG source location and comments are omitted")
        try expect((outputProperties[kCGImagePropertyOrientation] as? Int ?? 1) == 1, "orientation is baked into the JPEG pixels")
        try expect(try Data(contentsOf: tagged) == taggedBytes, "tagged JPEG stays byte-identical")

        let highBitSource = folder.appendingPathComponent("16 bit.tiff")
        let highBitCopy = folder.appendingPathComponent("16 bit.png")
        let channelBytes: [UInt8] = [0x30, 0x10, 0x50, 0x20, 0x70, 0x30, 0xFF, 0xFF]
        let highBitData = Data(Array(repeating: channelBytes, count: 8 * 8).flatMap { $0 })
        guard let provider = CGDataProvider(data: highBitData as CFData),
              let highBitFixture = CGImage(width: 8, height: 8, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: 8 * 8,
                                           space: sRGB, bitmapInfo: CGBitmapInfo.byteOrder16Big.union(rgba.subtracting(.byteOrder32Big)),
                                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure(description: "Could not make a 16-bit fixture")
        }
        try write(highBitFixture, as: .tiff, to: highBitSource)
        try expect(try read(highBitSource).bitsPerComponent == 16, "fixture has 16 bits per component")
        try await export(engine, from: highBitSource, to: highBitCopy, format: .png, applying: .original)
        try expect(try read(highBitCopy).bitsPerComponent == 16, "PNG retains 16-bit encoding")
    }

    private static func exclusivePublication(_ engine: EditEngine, in folder: URL) async throws {
        let source = folder.appendingPathComponent("Orientation 1.jpg")
        let existing = folder.appendingPathComponent("Existing.png")
        let hardLink = folder.appendingPathComponent("Hard Link.jpg")
        let symbolicLink = folder.appendingPathComponent("Symbolic Link.jpg")
        let missing = folder.appendingPathComponent("Missing.png")
        let danglingLink = folder.appendingPathComponent("Dangling Link.png")
        let fileSystem = FileManager.default
        let existingData = Data("existing content".utf8)
        let sourceData = try Data(contentsOf: source)
        try existingData.write(to: existing)
        try fileSystem.linkItem(at: source, to: hardLink)
        try fileSystem.createSymbolicLink(at: symbolicLink, withDestinationURL: source)
        try fileSystem.createSymbolicLink(at: danglingLink, withDestinationURL: missing)

        for url in [source, existing, hardLink, symbolicLink, danglingLink] {
            try await expectFailure(.destinationExists) {
                try await export(engine, from: source, to: url, format: .png, applying: .original)
            }
        }
        try expect(try Data(contentsOf: existing) == existingData, "existing destination stays byte-identical")
        try expect(try Data(contentsOf: source) == sourceData, "source and aliases stay byte-identical")
        try expect(!fileSystem.fileExists(atPath: missing.path), "dangling link's target stays absent")

        let raced = folder.appendingPathComponent("Concurrent.png")
        async let first = compete(engine, source: source, destination: raced)
        async let second = compete(EditEngine(), source: source, destination: raced)
        let winners = try await [first, second].filter { $0 }
        try expect(winners.count == 1, "one concurrent export wins")
        try expect(try read(raced).width == 64, "winner publishes a complete image")
        try expect(try fileSystem.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".image-preview-export-") },
                   "temporary staging is removed on success and failure")
    }

    private static func appBundleProtection(in folder: URL) async throws {
        let fileSystem = FileManager.default
        let bundle = folder.appendingPathComponent("Image Preview.app", isDirectory: true)
        let samples = bundle.appendingPathComponent("Contents/Resources/Samples", isDirectory: true)
        let outside = folder.appendingPathComponent("Image Preview.app Copies", isDirectory: true)
        try fileSystem.createDirectory(at: samples, withIntermediateDirectories: true)
        try fileSystem.createDirectory(at: outside, withIntermediateDirectories: false)
        let sample = samples.appendingPathComponent("Bundled Sample.png")
        try write(bitmap(width: 32, height: 24) { _, _ in green }, as: .png, to: sample)
        let original = try Data(contentsOf: sample)

        let symlink = folder.appendingPathComponent("Symlink to Bundle")
        let alias = folder.appendingPathComponent("Finder Alias to Samples")
        try fileSystem.createSymbolicLink(at: symlink, withDestinationURL: bundle)
        try URL.writeBookmarkData(
            samples.bookmarkData(options: [.suitableForBookmarkFile], includingResourceValuesForKeys: nil, relativeTo: nil),
            to: alias
        )
        let throughSymlink = symlink.appendingPathComponent("Contents/Resources/Samples", isDirectory: true)
        let policy = EditExportLocation(applicationBundle: bundle)
        let engine = EditEngine(exportLocation: policy)
        let preview = try await engine.makePreviewSource(from: sample, maxPixelSize: 24)
        for (index, directory) in [bundle, samples, throughSymlink, alias].enumerated() {
            let target = directory.appendingPathComponent("Blocked \(index).png")
            try await expectFailure(.destinationInsideApp) {
                try await engine.exportCopy(from: preview, to: target, format: .png, applying: .original)
            }
        }
        for path in [sample, throughSymlink.appendingPathComponent(sample.lastPathComponent)] {
            guard let suggested = policy.suggestedDirectory(for: path) else {
                throw Failure(description: "Sample export has no suggested directory")
            }
            try expect(!policy.isProtectedDirectory(suggested), "suggested sample export directory is outside the app")
        }

        let externalCopy = outside.appendingPathComponent("Sample Copy.png")
        try await engine.exportCopy(from: preview, to: externalCopy, format: .png, applying: EditRecipe(quarterTurnsClockwise: 1))
        let image = try read(externalCopy)
        try expect(image.width == 24 && image.height == 32, "bundled sample can be exported outside the app")
        try expect(policy.suggestedDirectory(for: externalCopy)?.path == outside.resolvingSymlinksInPath().path,
                   "ordinary exports default to the source directory")

        let changingLink = folder.appendingPathComponent("Changing Location")
        try fileSystem.createSymbolicLink(at: changingLink, withDestinationURL: outside)
        await engine.setBeforePublicationForTesting {
            try FileManager.default.removeItem(at: changingLink)
            try FileManager.default.createSymbolicLink(at: changingLink, withDestinationURL: samples)
        }
        let name = "Redirected Copy.png"
        try await expectFailure(.destinationInsideApp) {
            try await engine.exportCopy(from: preview, to: changingLink.appendingPathComponent(name), format: .png, applying: .original)
        }
        try expect(try fileSystem.contentsOfDirectory(atPath: samples.path) == [sample.lastPathComponent],
                   "export leaves bundled samples and resources untouched")
        try expect(try fileSystem.contentsOfDirectory(atPath: outside.path) == [externalCopy.lastPathComponent],
                   "redirected export leaves no temporary file or copy")
        try expect(try Data(contentsOf: sample) == original, "bundled sample is byte-identical after export")
    }

    private static func sourceChanges(_ engine: EditEngine, in folder: URL) async throws {
        let source = folder.appendingPathComponent("Changing.png")
        let destination = folder.appendingPathComponent("Source Change Copy.png")
        let manager = FileManager.default
        try write(bitmap(width: 32, height: 24) { _, _ in red }, as: .png, to: source)
        let bytes = try Data(contentsOf: source)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        let preview = try await engine.makePreviewSource(from: source, maxPixelSize: 24)

        let first = folder.appendingPathComponent("Previous File.png")
        try manager.moveItem(at: source, to: first)
        try bytes.write(to: source)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        try await expectFailure(.sourceChanged) {
            try await engine.exportCopy(from: preview, to: destination, format: .png, applying: .original)
        }

        let nextPreview = try await engine.makePreviewSource(from: source, maxPixelSize: 24)
        let handle = try FileHandle(forWritingTo: source)
        try handle.write(contentsOf: bytes.prefix(1))
        try handle.close()
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        try await expectFailure(.sourceChanged) {
            try await engine.exportCopy(from: nextPreview, to: destination, format: .png, applying: .original)
        }

        let laterPreview = try await engine.makePreviewSource(from: source, maxPixelSize: 24)
        let changingEngine = EditEngine()
        let replaced = folder.appendingPathComponent("Replaced During Export.png")
        await changingEngine.setBeforePublicationForTesting {
            try FileManager.default.moveItem(at: source, to: replaced)
            try bytes.write(to: source)
        }
        try await expectFailure(.sourceChanged) {
            try await changingEngine.exportCopy(from: laterPreview, to: destination, format: .png, applying: .original)
        }
        try expect(try Data(contentsOf: source) == bytes, "engine leaves source replacements untouched")
        try expect(!manager.fileExists(atPath: destination.path), "changed source never publishes a copy")
        try expect(try manager.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".image-preview-export-") },
                   "staging is removed after a source changes during export")
    }

    private static func renamedDestination(in folder: URL) async throws {
        let files = FileManager.default
        let chosen = folder.appendingPathComponent("Chosen Export Folder", isDirectory: true)
        let moved = folder.appendingPathComponent("Renamed Export Folder", isDirectory: true)
        let source = folder.appendingPathComponent("Orientation 1.jpg")
        try files.createDirectory(at: chosen, withIntermediateDirectories: false)
        let engine = EditEngine()
        let outsideFile = "Other File.txt"
        let bytes = Data("untouched".utf8)
        await engine.setBeforePublicationForTesting {
            let files = FileManager.default
            let names = try files.contentsOfDirectory(atPath: chosen.path)
            guard let stage = names.first(where: { $0.hasPrefix(".image-preview-export-") }) else {
                throw Failure(description: "Expected export staging before publishing")
            }
            try files.moveItem(at: chosen, to: moved)
            let replacement = chosen.appendingPathComponent(stage, isDirectory: true)
            try files.createDirectory(at: replacement, withIntermediateDirectories: true)
            try bytes.write(to: replacement.appendingPathComponent(outsideFile))
        }
        try await expectFailure(.invalidDestination) {
            try await export(engine, from: source, to: chosen.appendingPathComponent("Copy.png"), format: .png, applying: .original)
        }
        let stages = try files.contentsOfDirectory(at: chosen, includingPropertiesForKeys: nil)
        try expect(stages.count == 1, "replacement destination still contains its own directory")
        guard let stage = stages.first else { throw Failure(description: "Replacement folder is empty") }
        try expect(try Data(contentsOf: stage.appendingPathComponent(outsideFile)) == bytes, "cleanup does not follow the replaced path")
        try expect(try files.contentsOfDirectory(atPath: moved.path).isEmpty, "renamed destination contains no abandoned staging files")
    }

    @MainActor
    private static func browserExportRefresh(_ engine: EditEngine, in folder: URL) async throws {
        let files = FileManager.default
        let library = folder.appendingPathComponent("Browser Source", isDirectory: true)
        let external = folder.appendingPathComponent("External Export", isDirectory: true)
        try files.createDirectory(at: library, withIntermediateDirectories: false)
        try files.createDirectory(at: external, withIntermediateDirectories: false)
        let fixture = try bitmap(width: 32, height: 24) { _, _ in blue }
        for name in ["One.jpg", "Two.jpg"] {
            try write(fixture, as: .jpeg, to: library.appendingPathComponent(name))
        }
        let defaults = UserDefaults(suiteName: "ImagePreview.Export.\(UUID())")!
        defaults.set(true, forKey: "ImagePreviewTestMode")
        let organization = PhotoOrganization(databaseURL: folder.appendingPathComponent("Export Ratings.json"), samples: nil)
        let browser = Browser(defaults: defaults, samples: nil, organization: organization)
        browser.open(external)
        browser.open(library)
        try await waitForBrowser { !browser.loading && browser.photos.count == 2 && browser.hasRatingSnapshot }

        let first = browser.photos[0]
        let second = browser.photos[1]
        browser.setRatingFilter(.rating(.unrated))
        browser.select(first)
        browser.select(second, modifiers: .command)
        let position = GridLocation(first: second, offset: 19)
        browser.recordScroll(first: position.first, offset: position.offset)
        browser.show(second)
        browser.moveViewer(-1)
        let revision = browser.photoRevision
        let selected = browser.selected

        let copy = try await exportCopyForBrowser(engine, from: first, to: library.appendingPathComponent("Copy.png"))
        browser.didExportCopy(copy)
        try await waitForBrowser { browser.photos.count == 3 }
        try expect(browser.photos.contains { $0.lastPathComponent == copy.lastPathComponent }, "same-folder copy appears in the listing")
        try expect(browser.selected == selected && browser.active == second && browser.anchor == second, "export preserves grid selection and anchor")
        try expect(browser.gridRestore == position && browser.ratingFilter == .rating(.unrated), "export preserves scroll location and filter")
        try expect(browser.session?.photos == [first, second] && browser.viewedPhoto == first, "export leaves the current viewer series and photo open")
        try expect(browser.photoRevision == revision && browser.canGoBack && !browser.canGoForward, "export does not reload the viewer or add history")

        let away = try await exportCopyForBrowser(engine, from: first, to: external.appendingPathComponent("External Copy.png"))
        browser.didExportCopy(away)
        try expect(browser.folder == folderURL(library) && browser.photos.count == 3 && browser.viewedPhoto == first,
                   "exporting elsewhere preserves the current folder and viewer")
        browser.historyStep(-1)
        try await waitForBrowser { !browser.loading && browser.photos.count == 1 }
        try expect(browser.photos.first?.lastPathComponent == away.lastPathComponent, "cached destination is refreshed on return")
    }

    private static func exportCopyForBrowser(_ engine: EditEngine, from source: URL, to destination: URL) async throws -> URL {
        let preview = try await engine.makePreviewSource(from: source, maxPixelSize: 24)
        return try await engine.exportCopy(from: preview, to: destination, format: .png, applying: .original)
    }

    @MainActor
    private static func waitForBrowser(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(predicate(), "browser completes the expected folder listing")
    }

    private static func export(_ engine: EditEngine, from source: URL, to destination: URL,
                               format: EditExportFormat, applying recipe: EditRecipe) async throws {
        let preview = try await engine.makePreviewSource(from: source, maxPixelSize: 24)
        try await engine.exportCopy(from: preview, to: destination, format: format, applying: recipe)
    }

    private static func invalidInputs(_ engine: EditEngine, in folder: URL) async throws {
        let source = folder.appendingPathComponent("Orientation 1.jpg")
        let destination = folder.appendingPathComponent("Invalid.png")
        let preview = try await engine.makePreviewSource(from: source, maxPixelSize: 16)
        try await expectFailure(.invalidPreviewSize) { _ = try await engine.makePreviewSource(from: source, maxPixelSize: 0) }
        try await expectFailure(.invalidAdjustments) { _ = try await engine.preview(preview, applying: EditRecipe(exposure: .nan)) }
        for crop in [CGRect.null, CGRect.zero, CGRect.infinite, CGRect(x: -0.5, y: 0, width: 1, height: 1)] {
            try await expectFailure(.invalidCrop) {
                try await export(engine, from: source, to: destination, format: .png, applying: EditRecipe(crop: crop))
            }
        }
        try expect(!FileManager.default.fileExists(atPath: destination.path), "invalid edits don't publish a file")

        let corrupt = folder.appendingPathComponent("Corrupt.jpg")
        try Data("not an image".utf8).write(to: corrupt)
        try await expectFailure(.unreadablePhoto) { _ = try await engine.makePreviewSource(from: corrupt, maxPixelSize: 24) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await engine.exportCopy(from: preview, to: destination, format: .png, applying: .original)
        }
        do {
            _ = try await cancelled.value
            throw Failure(description: "Cancelled export unexpectedly completed")
        } catch is CancellationError {}
        try expect(!FileManager.default.fileExists(atPath: destination.path), "cancelled export doesn't publish a file")
    }

    private static func compete(_ engine: EditEngine, source: URL, destination: URL) async throws -> Bool {
        do {
            try await export(engine, from: source, to: destination, format: .png, applying: .original)
            return true
        } catch EditEngineError.destinationExists {
            return false
        }
    }

    private static func expectFailure(_ expected: EditEngineError, _ operation: () async throws -> Void) async throws {
        do {
            try await operation()
            throw Failure(description: "Expected \(expected) but the operation succeeded")
        } catch let error as EditEngineError {
            try expect(error == expected, "expected \(expected), got \(error)")
        }
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(description: message) }
    }

    private static func bitmap(width: Int, height: Int, pixel: (Int, Int) -> Pixel) throws -> CGImage {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                bytes.append(contentsOf: pixel(x, y).bytes)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: sRGB, bitmapInfo: rgba, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure(description: "Could not make a bitmap fixture")
        }
        return image
    }

    private static func write(_ image: CGImage, as type: UTType, to url: URL, properties: [CFString: Any] = [:]) throws {
        guard let writer = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure(description: "Could not create fixture at \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        try expect(CGImageDestinationFinalize(writer), "write fixture \(url.lastPathComponent)")
    }

    private static func read(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure(description: "Could not read \(url.lastPathComponent)")
        }
        return image
    }

    private static func properties(_ url: URL) throws -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw Failure(description: "Could not read properties from \(url.lastPathComponent)")
        }
        return properties
    }

    private static func pixel(_ image: CGImage, x: Int, y: Int) throws -> Pixel {
        guard let sample = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let target = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                     space: sRGB, bitmapInfo: rgba.rawValue),
              let bytes = target.data?.assumingMemoryBound(to: UInt8.self) else {
            throw Failure(description: "Could not sample pixel (\(x), \(y))")
        }
        target.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Pixel(bytes[0], bytes[1], bytes[2], bytes[3])
    }

    private static func expectCorners(_ image: CGImage, near expected: [Pixel], name: String) throws {
        let left = image.width / 4
        let right = image.width * 3 / 4
        let top = image.height / 4
        let bottom = image.height * 3 / 4
        let corners = try [pixel(image, x: left, y: top), pixel(image, x: right, y: top),
                           pixel(image, x: left, y: bottom), pixel(image, x: right, y: bottom)]
        for (index, pair) in zip(corners, expected).enumerated() {
            try expect(pair.0.isNear(pair.1, tolerance: 18), "\(name), sample \(index): \(pair.0) != \(pair.1)")
        }
    }
}
