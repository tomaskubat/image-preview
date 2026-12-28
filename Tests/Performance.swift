import AppKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

private struct BenchmarkError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct Performance {
    private static let width = 1920
    private static let height = 1280

    private struct FixtureInfo: Encodable {
        let width: Int
        let height: Int
        let minimumBytes: Int
        let maximumBytes: Int
        let totalBytes: Int
    }

    private struct Timings: Encodable {
        let firstMilliseconds: Double
        let viewportMilliseconds: Double
    }

    private struct Trial: Encodable {
        let cold: Timings
        let warm: Timings
        let peakRSSBytes: Int
    }

    private struct ScrollTrial: Encodable {
        let firstViewportMilliseconds: Double
        let wholeFolderMilliseconds: Double
        let returnMilliseconds: Double
        let peakRSSBytes: Int
    }

    @MainActor
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            switch arguments.first {
            case "display" where arguments.count == 1:
                if let screen = NSScreen.main {
                    let size = screen.frame.size
                    print("\(Int(size.width)) × \(Int(size.height)) pt @ \(screen.backingScaleFactor)×")
                } else {
                    print("Unavailable")
                }
            case "prepare" where arguments.count == 3:
                let count = try positiveInteger(arguments[2])
                let root = URL(filePath: arguments[1], directoryHint: .isDirectory)
                try printJSON(prepare(root, count: count))
            case "measure" where arguments.count == 5:
                let count = try positiveInteger(arguments[2])
                let viewport = try positiveInteger(arguments[3])
                let maxPixels = try positiveInteger(arguments[4])
                let root = URL(filePath: arguments[1], directoryHint: .isDirectory)
                let trial = try await measure(root, count: count, viewport: viewport, maxPixels: maxPixels)
                try printJSON(trial)
            case "prepare-screenshots" where arguments.count == 3:
                let count = try positiveInteger(arguments[2])
                let root = URL(filePath: arguments[1], directoryHint: .isDirectory)
                try printJSON(prepareScreenshots(root, count: count))
            case "scroll" where arguments.count == 5:
                let count = try positiveInteger(arguments[2])
                let viewport = try positiveInteger(arguments[3])
                let maxPixels = try positiveInteger(arguments[4])
                let root = URL(filePath: arguments[1], directoryHint: .isDirectory)
                try printJSON(try await measureScroll(root, count: count, viewport: viewport, maxPixels: maxPixels))
            default:
                throw BenchmarkError(message: "Expected display, prepare <directory> <count>, measure <directory> <count> <viewport> <pixels>, prepare-screenshots <directory> <count>, or scroll <directory> <count> <viewport> <pixels>.")
            }
        } catch {
            FileHandle.standardError.write(Data("Benchmark: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func positiveInteger(_ value: String) throws -> Int {
        guard let number = Int(value), number > 0 else {
            throw BenchmarkError(message: "Expected a positive integer, got \(value).")
        }
        return number
    }

    private static func printJSON(_ value: some Encodable) throws {
        let data = try JSONEncoder().encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    private static func prepare(_ root: URL, count: Int) throws -> FixtureInfo {
        let files = FileManager.default
        let target = root.appending(path: "Photos", directoryHint: .isDirectory)
        let neighbor = root.appending(path: "Neighbor", directoryHint: .isDirectory)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        try files.createDirectory(at: neighbor, withIntermediateDirectories: false)
        let variants = try (1...8).map { try makeJPEG(seed: UInt32($0)) }
        var sizes: [Int] = []
        for index in 0..<count {
            let data = variants[index % variants.count]
            let path = target.appending(path: "Photo-\(index + 1).jpg")
            try data.write(to: path, options: .withoutOverwriting)
            sizes.append(data.count)
        }
        for (index, data) in variants.enumerated() {
            let path = neighbor.appending(path: "Neighbor-\(index + 1).jpg")
            try data.write(to: path, options: .withoutOverwriting)
        }
        return FixtureInfo(
            width: width,
            height: height,
            minimumBytes: sizes.min() ?? 0,
            maximumBytes: sizes.max() ?? 0,
            totalBytes: sizes.reduce(0, +)
        )
    }

    private static func makeJPEG(seed: UInt32) throws -> Data {
        let rowBytes = width * 4
        let phase = Int(seed) * 23
        var random = seed
        var pixels = Data(count: rowBytes * height)
        pixels.withUnsafeMutableBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let vertical = y * 157 / height
                for x in 0..<width {
                    random = random &* 1_664_525 &+ 1_013_904_223
                    let noise = Int(random >> 30)
                    let horizontal = x * 157 / width
                    let shade = ((x / 39 + y / 29 + phase) % 7) * 3
                    let offset = y * rowBytes + x * 4
                    bytes[offset] = UInt8(truncatingIfNeeded: horizontal + phase + shade + noise)
                    bytes[offset + 1] = UInt8(truncatingIfNeeded: vertical + phase + shade + noise)
                    bytes[offset + 2] = UInt8(truncatingIfNeeded: (horizontal + vertical) / 2 + phase + shade + noise)
                }
            }
        }
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw BenchmarkError(message: "Could not create fixture JPEG.") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw BenchmarkError(message: "Could not encode fixture JPEG.")
        }
        return data as Data
    }

    /// Screenshot-like fixtures: large RGBA PNGs, which cost a full decode for every thumbnail.
    private static func prepareScreenshots(_ root: URL, count: Int) throws -> FixtureInfo {
        let width = 2_400, height = 1_950
        let target = root.appending(path: "Photos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let variants = try (1...4).map { try makeScreenshot(seed: UInt32($0), width: width, height: height) }
        var sizes: [Int] = []
        for index in 0..<count {
            let data = variants[index % variants.count]
            try data.write(to: target.appending(path: "Screenshot-\(index + 1).png"), options: .withoutOverwriting)
            sizes.append(data.count)
        }
        return FixtureInfo(
            width: width, height: height, minimumBytes: sizes.min() ?? 0, maximumBytes: sizes.max() ?? 0,
            totalBytes: sizes.reduce(0, +)
        )
    }

    private static func makeScreenshot(seed: UInt32, width: Int, height: Int) throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw BenchmarkError(message: "Could not create fixture screenshot.") }
        var random = seed &* 2_654_435_761 &+ 12_345
        func next(_ limit: Int) -> CGFloat {
            random = random &* 1_664_525 &+ 1_013_904_223
            return CGFloat(Int(random >> 8) % limit)
        }
        context.setFillColor(red: next(100) / 100, green: next(100) / 100, blue: next(100) / 100, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Overlapping translucent panels give the PNG window-like structure that does not compress to nothing.
        for _ in 0..<600 {
            context.setFillColor(red: next(100) / 100, green: next(100) / 100, blue: next(100) / 100, alpha: 0.5)
            context.fill(CGRect(x: next(width), y: next(height), width: 40 + next(500), height: 12 + next(240)))
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw BenchmarkError(message: "Could not create fixture screenshot.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw BenchmarkError(message: "Could not encode fixture screenshot.") }
        return data as Data
    }

    /// Fills the first viewport, scrolls through the whole folder one viewport at a time and returns to the top.
    private static func measureScroll(_ root: URL, count: Int, viewport: Int, maxPixels: Int) async throws -> ScrollTrial {
        let target = root.appending(path: "Photos", directoryHint: .isDirectory)
        let images = PhotoImages()
        guard let listing = await FolderListings().read(target) else { throw CancellationError() }
        let photos = try listing.get().photos
        guard photos.count == count else {
            throw BenchmarkError(message: "Expected \(count) screenshots, found \(photos.count).")
        }
        let clock = ContinuousClock()
        func fill(_ window: ArraySlice<URL>) async throws -> Double {
            let start = clock.now
            try await withThrowingTaskGroup(of: Void.self) { group in
                for photo in window {
                    group.addTask(priority: .userInitiated) {
                        guard await images.image(photo, maxPixels: maxPixels, thumbnail: true) != nil else {
                            throw BenchmarkError(message: "Could not decode \(photo.lastPathComponent).")
                        }
                    }
                }
                try await group.waitForAll()
            }
            return milliseconds(start.duration(to: clock.now))
        }
        let first = try await fill(photos.prefix(viewport))
        var whole = first
        for start in stride(from: viewport, to: photos.count, by: viewport) {
            whole += try await fill(photos[start..<min(start + viewport, photos.count)])
        }
        let back = try await fill(photos.prefix(viewport))
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            throw BenchmarkError(message: "Could not retrieve peak resident memory.")
        }
        return ScrollTrial(
            firstViewportMilliseconds: first, wholeFolderMilliseconds: whole, returnMilliseconds: back,
            peakRSSBytes: usage.ru_maxrss
        )
    }

    private static func measure(_ root: URL, count: Int, viewport: Int, maxPixels: Int) async throws -> Trial {
        let target = root.appending(path: "Photos", directoryHint: .isDirectory)
        let neighbor = root.appending(path: "Neighbor", directoryHint: .isDirectory)
        let images = PhotoImages()
        let listings = FolderListings()
        let cold = try await loadViewport(
            target, count: count, viewport: viewport, listings: listings, images: images, maxPixels: maxPixels
        )
        _ = try await loadViewport(
            neighbor, count: 8, viewport: viewport, listings: listings, images: images, maxPixels: maxPixels
        )
        let warm = try await loadViewport(
            target, count: count, viewport: viewport, listings: listings, images: images, maxPixels: maxPixels
        )
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            throw BenchmarkError(message: "Could not retrieve peak resident memory.")
        }
        return Trial(cold: cold, warm: warm, peakRSSBytes: usage.ru_maxrss)
    }

    private static func loadViewport(
        _ folder: URL, count: Int, viewport: Int, listings: FolderListings, images: PhotoImages, maxPixels: Int
    ) async throws -> Timings {
        let clock = ContinuousClock()
        let start = clock.now
        guard let listing = await listings.read(folder) else { throw CancellationError() }
        let photos = try listing.get().photos
        guard photos.count == count else {
            throw BenchmarkError(message: "Expected \(count) photos in \(folder.lastPathComponent), found \(photos.count).")
        }
        return try await withThrowingTaskGroup(of: CGImage.self) { group in
            for photo in photos.prefix(viewport) {
                group.addTask(priority: .userInitiated) {
                    guard let image = await images.image(photo, maxPixels: maxPixels, thumbnail: true) else {
                        throw BenchmarkError(message: "Could not decode \(photo.lastPathComponent).")
                    }
                    return image
                }
            }
            var first: ContinuousClock.Instant?
            var decoded: [CGImage] = []
            decoded.reserveCapacity(min(viewport, count))
            for try await image in group {
                if first == nil { first = clock.now }
                decoded.append(image)
            }
            let finish = clock.now
            withExtendedLifetime(decoded) {}
            return Timings(
                firstMilliseconds: milliseconds(start.duration(to: first ?? finish)),
                viewportMilliseconds: milliseconds(start.duration(to: finish))
            )
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
