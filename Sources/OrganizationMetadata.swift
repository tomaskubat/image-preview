import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoMetadata: Sendable {
    let readable: Bool
    /// The image format the file holds.
    let contentType: UTType?
    /// The short name of that format, such as HEIC or JPEG.
    var format: String? { contentType?.preferredFilenameExtension?.uppercased() }
    let fileSize: Int64?
    let pixelWidth: Int?
    let pixelHeight: Int?
    let orientation: CGImagePropertyOrientation?
    let camera: String?
    let lens: String?
    let exposureSeconds: Double?
    let aperture: Double?
    let iso: Int?
    let capturedAt: String?

    private static let work = BrowserWork(name: "Image Preview photo info", concurrency: 1, qualityOfService: .userInitiated)

    static func read(_ url: URL) async -> Self? {
        await work.run { isCancelled in
            guard !isCancelled(), url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else { return nil }
            let freshURL = URL(fileURLWithPath: url.path, isDirectory: false)
            let size = (try? freshURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            let source = CGImageSourceCreateWithURL(freshURL as CFURL, options)
            let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, options) as? [CFString: Any] }
            let type = source.flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
            return Self(fileSize: size, type: type, properties: properties)
        }
    }

    /// The width and height of the photo as it is shown, after its stored orientation is applied.
    var displayedSize: (width: Int, height: Int)? {
        guard let pixelWidth, let pixelHeight else { return nil }
        let turned = [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
        return turned ? (pixelHeight, pixelWidth) : (pixelWidth, pixelHeight)
    }

    /// The format and the displayed size on one line, for example "HEIC · 3024 × 4032".
    var summary: String? {
        let size = displayedSize.map { "\($0.width) × \($0.height)" }
        let parts = [format, size].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private init(fileSize: Int64?, type: UTType?, properties: [CFString: Any]?) {
        readable = properties != nil
        contentType = type
        self.fileSize = fileSize
        pixelWidth = properties?[kCGImagePropertyPixelWidth] as? Int
        pixelHeight = properties?[kCGImagePropertyPixelHeight] as? Int

        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let auxiliary = properties?[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        let orientationValue = properties?[kCGImagePropertyOrientation] as? UInt32 ?? tiff?[kCGImagePropertyTIFFOrientation] as? UInt32
        orientation = orientationValue.flatMap(CGImagePropertyOrientation.init(rawValue:))

        let make = Self.text(tiff?[kCGImagePropertyTIFFMake])
        let model = Self.text(tiff?[kCGImagePropertyTIFFModel])
        if let model, let make, model.lowercased().hasPrefix(make.lowercased()) {
            camera = model
        } else {
            let parts = [make, model].compactMap { $0 }
            camera = parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        lens = Self.text(exif?[kCGImagePropertyExifLensModel]) ?? Self.text(auxiliary?[kCGImagePropertyExifAuxLensModel])
        exposureSeconds = Self.positiveNumber(exif?[kCGImagePropertyExifExposureTime])
        aperture = Self.positiveNumber(exif?[kCGImagePropertyExifFNumber])
        iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
            ?? exif?[kCGImagePropertyExifISOSpeed] as? Int
        capturedAt = Self.captureDate(exif)
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func positiveNumber(_ value: Any?) -> Double? {
        guard let number = value as? Double, number.isFinite, number > 0 else { return nil }
        return number
    }

    private static func captureDate(_ exif: [CFString: Any]?) -> String? {
        guard let date = text(exif?[kCGImagePropertyExifDateTimeOriginal]) else { return nil }
        let parts = date.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 10 else { return date }
        let day = parts[0].replacingOccurrences(of: ":", with: "-")
        let zone = text(exif?[kCGImagePropertyExifOffsetTimeOriginal]).map { " \($0)" } ?? ""
        return "\(day) \(parts[1])\(zone)"
    }
}
