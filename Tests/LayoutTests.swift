import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
struct LayoutTests {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func main() async throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("Image Preview Layout \(UUID())", isDirectory: true)
        try files.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: fixture) }
        let photo = fixture.appendingPathComponent(
            "Příliš žluťoučký kůň úpěl Složitý název složený z více slov pro náhled.jpg"
        )
        try writePhoto(to: photo)
        let defaults = UserDefaults.standard
        let argumentsDomain = UserDefaults.argumentDomain
        defaults.removeVolatileDomain(forName: argumentsDomain)
        defaults.setVolatileDomain(
            ["ImagePreviewTestMode": true, "sidebarWidth": 224.0, "previewHeight": 248.0],
            forName: argumentsDomain
        )
        try checkRatings()

        let compact = CGSize(width: 1025, height: 700)
        let roomy = CGSize(width: 1440, height: 900)
        for size in [compact, roomy] {
            try checkEditor(photo, in: size)
            try await checkMetadata(photo, in: size)
        }
        for size in [compact, roomy] {
            try checkBrowser(in: size)
        }
        try expect(NSApp?.windows.isEmpty ?? true, "Layout checks must never create a window.")
        print("PASS offscreen editor, loaded photo info, rating controls, and browser layout at 1025 × 700 and 1440 × 900")
    }

    private static func checkEditor(_ photo: URL, in size: CGSize) throws {
        let editor = NSHostingController(rootView: PhotoEditor(url: photo) { _ in })
        let fitted = editor.sizeThatFits(in: size)
        try expect(fitted == size, "Editor uses the proposed \(size) canvas, got \(fitted).")
        try layout(editor.view, in: size)
    }

    private static func checkMetadata(_ photo: URL, in size: CGSize) async throws {
        let inspector = NSHostingController(rootView: PhotoMetadataInspector(photo: photo, revision: 0))
        let loading = inspector.sizeThatFits(in: size)
        try layout(inspector.view, in: size)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var fitted = loading
        while fitted.height < loading.height + 40 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            inspector.view.layoutSubtreeIfNeeded()
            fitted = inspector.sizeThatFits(in: size)
        }
        try expect(fitted.height >= loading.height + 40, "Photo info expands to show its loaded metadata rows.")
        try expect(fits(fitted, in: size), "Loaded photo info fits at \(size), got \(fitted).")
    }

    private static func checkRatings() throws {
        let starsSpace = CGSize(width: 150, height: 32)
        let menuSpace = CGSize(width: 180, height: 36)
        let badgeSpace = CGSize(width: 80, height: 32)
        for rating in PhotoRating.allCases {
            let stars = NSHostingController(rootView: PhotoStarRating(rating: rating) { _ in })
            let starSize = stars.sizeThatFits(in: starsSpace)
            try expect(starSize.width >= 114 && fits(starSize, in: starsSpace), "All rating buttons fit in the compact sidebar.")
            let badge = NSHostingController(rootView: PhotoRatingBadge(rating: rating))
            let badgeSize = badge.sizeThatFits(in: badgeSpace)
            try expect(rating == .unrated ? badgeSize == .zero : fits(badgeSize, in: badgeSpace),
                       "The grid badge occupies space only when a photo has a rating.")
        }
        for filter: PhotoRatingFilter in [.all, .rating(.three)] {
            let menu = NSHostingController(rootView: PhotoRatingFilterMenu(filter: .constant(filter)))
            try expect(fits(menu.sizeThatFits(in: menuSpace), in: menuSpace), "The rating filter menu fits its toolbar space.")
        }
    }

    private static func checkBrowser(in size: CGSize) throws {
        let browser = NSHostingController(rootView: BrowserWindow())
        try layout(browser.view, in: size)
        let dividers = descendants(of: browser.view).compactMap { $0 as? DividerView }
        guard dividers.count == 2,
              let sidebar = dividers.first(where: { $0.vertical }),
              let preview = dividers.first(where: { !$0.vertical })
        else { throw Failure(description: "Browser lays out one sidebar divider and one preview divider.") }
        let sidebarFrame = sidebar.convert(sidebar.bounds, to: browser.view)
        let previewFrame = preview.convert(preview.bounds, to: browser.view)
        let canvas = browser.view.bounds
        // The divider's grab area overlaps its neighbors. Its line, drawn in the middle, sits on the sidebar's edge.
        let sidebarEdge = sidebarFrame.midX - 0.5
        try expect(canvas.contains(sidebarFrame) && canvas.contains(previewFrame),
                   "Both browser dividers stay inside the \(size) canvas.")
        try expect(sidebarFrame.height == size.height && sidebarFrame.width > 0 && sidebarEdge >= 174,
                   "The sidebar divider spans the canvas and leaves space for the folder tree.")
        try expect(previewFrame.minX == canvas.minX && previewFrame.maxX == sidebarEdge
                   && previewFrame.height > 0 && previewFrame.minY >= 132
                   && canvas.maxY - previewFrame.maxY >= 168,
                   "The preview divider fits within the sidebar with room for both panels.")
    }

    private static func layout(_ view: NSView, in size: CGSize) throws {
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        try expect(view.window == nil, "The hosting view remains detached from any window.")
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private static func fits(_ size: CGSize, in proposal: CGSize) -> Bool {
        size.width > 0 && size.width <= proposal.width && size.height > 0 && size.height <= proposal.height
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(description: message) }
    }

    private static func writePhoto(to url: URL) throws {
        guard let context = CGContext(
            data: nil, width: 24, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure(description: "Could not create the layout photo fixture.") }
        context.setFillColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
        guard let image = context.makeImage() else { throw Failure(description: "Could not rasterize the layout photo.") }
        let properties = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Fixture Camera"]]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try expect(CGImageDestinationFinalize(destination), "The generated layout photo is a valid JPEG.")
    }
}
