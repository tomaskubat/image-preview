import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct EditRecipe: Equatable, Sendable {
    static let original = Self()
    static let exposureRange: ClosedRange<Float> = -5...5
    static let contrastRange: ClosedRange<Float> = 0...2
    static let saturationRange: ClosedRange<Float> = 0...2

    var quarterTurnsClockwise = 0
    /// Normalized top-left coordinates in the EXIF-oriented photo, before an editor rotation.
    var crop: CGRect?
    var exposure: Float = 0
    var contrast: Float = 1
    var saturation: Float = 1

    /// The same crop in the rotated, uncropped photo shown by the crop tool.
    var displayCrop: CGRect? {
        get { crop.map { rotate($0, by: normalizedTurns) } }
        set { crop = newValue.map { rotate($0, by: (4 - normalizedTurns) % 4) } }
    }

    fileprivate var normalizedTurns: Int { (quarterTurnsClockwise % 4 + 4) % 4 }

    private func rotate(_ rect: CGRect, by turns: Int) -> CGRect {
        switch turns {
        case 1: CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        case 2: CGRect(x: 1 - rect.maxX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
        case 3: CGRect(x: rect.minY, y: 1 - rect.maxX, width: rect.height, height: rect.width)
        default: rect
        }
    }
}

struct EditPreviewSource: Sendable {
    fileprivate let image: CGImage
    fileprivate let url: URL
    fileprivate let version: EditFileVersion
    var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }
}

enum EditExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, png, heic, tiff

    var id: Self { self }

    var contentType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .tiff: .tiff
        }
    }

    var title: String { rawValue.uppercased() }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    /// Lossy formats take a quality. The others store every pixel.
    var isLossy: Bool { self == .jpeg || self == .heic }
    var keepsTransparency: Bool { self != .jpeg }

    /// The format that writes the same kind of file as the one read, if the app can write it.
    init?(contentType: UTType?) {
        guard let match = Self.allCases.first(where: { contentType?.conforms(to: $0.contentType) == true }) else { return nil }
        self = match
    }
}

/// What Resize and Export write: the format, and optionally a smaller size.
struct PhotoConversion: Equatable, Sendable {
    var format: EditExportFormat
    /// From 0 to 1, for the lossy formats.
    var quality = 0.9
    /// The longer edge of the result in pixels. Nil keeps the size of the photo. A photo is never enlarged.
    var longEdge: Int?
    /// Camera, date and location tags of the source are written to the result.
    var keepsMetadata = true
}

enum EditEngineError: LocalizedError {
    case unreadablePhoto
    case sourceChanged
    case invalidPreviewSize
    case invalidCrop
    case invalidAdjustments
    case renderingFailed
    case invalidDestination
    case destinationInsideApp
    case destinationExists
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .unreadablePhoto: "Image Preview couldn’t read this photo."
        case .sourceChanged: "The original photo changed or is unavailable. Reopen it to edit the current version."
        case .invalidPreviewSize: "The preview size must be greater than zero."
        case .invalidCrop: "Choose a crop inside the photo."
        case .invalidAdjustments: "One or more photo adjustments are out of range."
        case .renderingFailed: "Image Preview couldn’t render the edited photo."
        case .invalidDestination: "Choose a file location for the exported copy."
        case .destinationInsideApp: "Choose a location outside the Image Preview app for the exported copy."
        case .destinationExists: "A file with this name already exists. Choose a new name."
        case .encodingFailed: "Image Preview couldn’t write the exported photo."
        }
    }
}

struct EditExportLocation: Sendable {
    static let current: Self = {
        let bundle = Bundle.main
        let type = bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String
        return Self(applicationBundle: type == "APPL" ? bundle.bundleURL : nil)
    }()

    private let application: URL?

    init(applicationBundle: URL?) {
        application = applicationBundle?.resolvingSymlinksInPath()
    }

    func isProtectedDirectory(_ directory: URL) -> Bool {
        isInsideApp(resolvedDirectory(directory))
    }

    func suggestedDirectory(for source: URL) -> URL? {
        let parent = source.deletingLastPathComponent()
        let manager = FileManager.default
        let alternatives = manager.urls(for: .picturesDirectory, in: .userDomainMask)
            + [manager.homeDirectoryForCurrentUser, manager.temporaryDirectory]
        for candidate in [parent] + alternatives {
            if let directory = try? validateDirectory(candidate) { return directory }
        }
        return nil
    }

    func validateDirectory(_ directory: URL) throws -> URL {
        guard directory.isFileURL else { throw EditEngineError.invalidDestination }
        let resolved = resolvedDirectory(directory)
        guard !isInsideApp(resolved) else { throw EditEngineError.destinationInsideApp }
        guard (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw EditEngineError.invalidDestination
        }
        return resolved
    }

    private func resolvedDirectory(_ directory: URL) -> URL {
        let resolved = directory.resolvingSymlinksInPath()
        // Finder aliases are files, so POSIX symlink resolution does not follow them.
        guard (try? resolved.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true,
              let aliasTarget = try? URL(resolvingAliasFileAt: resolved, options: [.withoutUI, .withoutMounting]) else {
            return resolved
        }
        return aliasTarget.resolvingSymlinksInPath()
    }

    private func isInsideApp(_ directory: URL) -> Bool {
        guard let application else { return false }
        if directory.pathComponents.starts(with: application.pathComponents) { return true }
        // Consult the file system for equivalent paths such as case variants on APFS.
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, ofDirectoryAt: application, toItemAt: directory)
        return relationship == .same || relationship == .contains
    }
}

actor EditEngine {
    static let shared = EditEngine()

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let exportLocation: EditExportLocation

    init(exportLocation: EditExportLocation = .current) {
        self.exportLocation = exportLocation
    }

    #if IMAGE_PREVIEW_TESTING
    private var beforePublication: (@Sendable () throws -> Void)?

    func setBeforePublicationForTesting(_ operation: @escaping @Sendable () throws -> Void) {
        beforePublication = operation
    }
    #endif

    /// Keep a preview source for the open editor so slider changes only re-render it.
    func makePreviewSource(from url: URL, maxPixelSize: Int) throws -> EditPreviewSource {
        guard maxPixelSize > 0 else { throw EditEngineError.invalidPreviewSize }
        try Task.checkCancellation()
        let url = url.standardizedFileURL
        let input = try EditInput(url: url)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(input.source, input.index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(input.source, input.index) == .statusComplete else {
            try input.verifyVersion(at: url)
            throw EditEngineError.unreadablePhoto
        }
        try input.verifyVersion(at: url)
        try Task.checkCancellation()
        return EditPreviewSource(image: image, url: url, version: input.version)
    }

    func preview(_ source: EditPreviewSource, applying recipe: EditRecipe) throws -> CGImage {
        try Task.checkCancellation()
        let edited = try apply(recipe, to: CIImage(cgImage: source.image))
        let result = try render(edited, format: .RGBA8)
        try Task.checkCancellation()
        return result
    }

    @discardableResult
    func exportCopy(from preview: EditPreviewSource, to destination: URL, format: EditExportFormat,
                    applying recipe: EditRecipe) throws -> URL {
        guard destination.isFileURL, !destination.hasDirectoryPath, !destination.lastPathComponent.isEmpty else {
            throw EditEngineError.invalidDestination
        }
        guard preview.url != destination.standardizedFileURL else {
            throw EditEngineError.destinationExists
        }
        try Task.checkCancellation()

        let requestedParent = destination.deletingLastPathComponent()
        let parent = try exportLocation.validateDirectory(requestedParent)
        let input = try EditInput(url: preview.url, expected: preview.version)
        let staging = try EditExportStaging(in: parent)
        guard let original = CGImageSourceCreateImageAtIndex(input.source, input.index, nil),
              CGImageSourceGetStatusAtIndex(input.source, input.index) == .statusComplete else {
            try input.verifyVersion(at: preview.url)
            throw EditEngineError.unreadablePhoto
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(input.source, input.index, nil) as? [CFString: Any]
        let orientationValue = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: orientationValue) ?? .up
        try Task.checkCancellation()

        var edited = try apply(recipe, to: CIImage(cgImage: original).oriented(orientation))
        if format == .jpeg {
            let background = CIImage(color: .white).cropped(to: edited.extent)
            edited = edited.composited(over: background)
        }
        let pixelFormat: CIFormat = format == .png && original.bitsPerComponent > 8 ? .RGBA16 : .RGBA8
        let rendered = try render(edited, format: pixelFormat)
        try Task.checkCancellation()
        try encode(rendered, as: format, properties: format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.95] : [:], in: staging)
        #if IMAGE_PREVIEW_TESTING
        try beforePublication?()
        #endif
        let currentParent = try exportLocation.validateDirectory(requestedParent)
        guard currentParent.path == parent.path, staging.isIn(currentParent) else { throw EditEngineError.invalidDestination }
        let target = parent.appendingPathComponent(destination.lastPathComponent, isDirectory: false)
        try input.verifyVersion(at: preview.url)
        try Task.checkCancellation()
        try staging.publish(as: destination.lastPathComponent)
        return target
    }

    /// Writes the photo in another format or size. The pixels keep their color space and the orientation is applied.
    /// With `replacingSource` the result takes the place of the source file in one step. Otherwise the destination
    /// must be a new file, as with an exported copy.
    @discardableResult
    func convert(_ url: URL, to destination: URL, _ conversion: PhotoConversion, replacingSource: Bool = false) throws -> URL {
        let url = url.standardizedFileURL
        guard destination.isFileURL, !destination.hasDirectoryPath, !destination.lastPathComponent.isEmpty,
              (0...1).contains(conversion.quality), conversion.longEdge.map({ $0 > 0 }) ?? true else {
            throw EditEngineError.invalidDestination
        }
        guard (url == destination.standardizedFileURL) == replacingSource else { throw EditEngineError.destinationExists }
        try Task.checkCancellation()

        let requestedParent = destination.deletingLastPathComponent()
        let parent = try exportLocation.validateDirectory(requestedParent)
        let input = try EditInput(url: url)
        let staging = try EditExportStaging(in: parent)
        let properties = CGImageSourceCopyPropertiesAtIndex(input.source, input.index, nil) as? [CFString: Any] ?? [:]
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            try input.verifyVersion(at: url)
            throw EditEngineError.unreadablePhoto
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(conversion.longEdge ?? .max, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(input.source, input.index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(input.source, input.index) == .statusComplete else {
            try input.verifyVersion(at: url)
            throw EditEngineError.unreadablePhoto
        }
        try Task.checkCancellation()
        if !conversion.format.keepsTransparency, ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) {
            image = try flattened(image)
        }

        var written: [CFString: Any] = conversion.keepsMetadata ? Self.metadata(from: properties, for: image) : [:]
        if conversion.format.isLossy { written[kCGImageDestinationLossyCompressionQuality] = conversion.quality }
        try encode(image, as: conversion.format, properties: written, in: staging)
        #if IMAGE_PREVIEW_TESTING
        try beforePublication?()
        #endif
        let currentParent = try exportLocation.validateDirectory(requestedParent)
        guard currentParent.path == parent.path, staging.isIn(currentParent) else { throw EditEngineError.invalidDestination }
        try input.verifyVersion(at: url)
        try Task.checkCancellation()
        if replacingSource {
            try staging.replace(destination.lastPathComponent)
        } else {
            try staging.publish(as: destination.lastPathComponent)
        }
        return parent.appendingPathComponent(destination.lastPathComponent, isDirectory: false)
    }

    /// Copies the photo next to itself under a free name: "Name copy", then "Name copy 2" and so on.
    func duplicate(_ url: URL) throws -> URL {
        let url = url.standardizedFileURL
        let parent = try exportLocation.validateDirectory(url.deletingLastPathComponent())
        let stem = url.deletingPathExtension().lastPathComponent
        let suffix = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        for number in 1...999 {
            try Task.checkCancellation()
            let name = stem + " copy" + (number == 1 ? "" : " \(number)") + suffix
            let copy = parent.appendingPathComponent(name, isDirectory: false)
            do {
                // The copy fails when the name is taken, so it never replaces a file.
                try FileManager.default.copyItem(at: url, to: copy)
                return copy
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw EditEngineError.destinationExists
    }

    /// The camera, date and location tags of the source. The orientation is already in the pixels, so it is reset.
    private static func metadata(from properties: [CFString: Any], for image: CGImage) -> [CFString: Any] {
        var result: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] {
            result[key] = properties[key]
        }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = image.width
            exif[kCGImagePropertyExifPixelYDimension] = image.height
            result[kCGImagePropertyExifDictionary] = exif
        }
        return result
    }

    /// The image on white, for a format without transparency.
    private func flattened(_ image: CGImage) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? outputColorSpace
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw EditEngineError.renderingFailed }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let result = context.makeImage() else { throw EditEngineError.renderingFailed }
        return result
    }

    private func apply(_ recipe: EditRecipe, to image: CIImage) throws -> CIImage {
        guard EditRecipe.exposureRange.contains(recipe.exposure),
              EditRecipe.contrastRange.contains(recipe.contrast),
              EditRecipe.saturationRange.contains(recipe.saturation) else {
            throw EditEngineError.invalidAdjustments
        }
        var result = image
        if let crop = recipe.crop {
            result = result.cropped(to: try pixelCrop(crop, in: result.extent))
        }
        switch recipe.normalizedTurns {
        case 1: result = result.oriented(.right)
        case 2: result = result.oriented(.down)
        case 3: result = result.oriented(.left)
        default: break
        }
        if recipe.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = result
            filter.ev = recipe.exposure
            guard let adjusted = filter.outputImage else { throw EditEngineError.renderingFailed }
            result = adjusted
        }
        if recipe.contrast != 1 || recipe.saturation != 1 {
            let filter = CIFilter.colorControls()
            filter.inputImage = result
            filter.contrast = recipe.contrast
            filter.saturation = recipe.saturation
            guard let adjusted = filter.outputImage else { throw EditEngineError.renderingFailed }
            result = adjusted
        }
        return result
    }

    private func pixelCrop(_ crop: CGRect, in extent: CGRect) throws -> CGRect {
        // A rectangle round-tripped through a rotated view can have sub-ulp edge differences.
        let tolerance = 8 * CGFloat.ulpOfOne
        guard crop.size.width > 0, crop.size.height > 0,
              crop.minX >= -tolerance, crop.minY >= -tolerance,
              crop.maxX <= 1 + tolerance, crop.maxY <= 1 + tolerance else {
            throw EditEngineError.invalidCrop
        }
        let left = min(extent.width - 1, max(0, (crop.minX * extent.width).rounded()))
        let top = min(extent.height - 1, max(0, (crop.minY * extent.height).rounded()))
        let right = min(extent.width, max(left + 1, (crop.maxX * extent.width).rounded()))
        let bottom = min(extent.height, max(top + 1, (crop.maxY * extent.height).rounded()))
        return CGRect(x: extent.minX + left, y: extent.maxY - bottom, width: right - left, height: bottom - top)
    }

    private func render(_ image: CIImage, format: CIFormat) throws -> CGImage {
        guard let rendered = context.createCGImage(image, from: image.extent, format: format,
                                                   colorSpace: outputColorSpace) else {
            throw EditEngineError.renderingFailed
        }
        return rendered
    }

    private func encode(_ image: CGImage, as format: EditExportFormat, properties: [CFString: Any],
                        in staging: EditExportStaging) throws {
        let consumer = try staging.makeConsumer()
        guard let writer = CGImageDestinationCreateWithDataConsumer(consumer, format.contentType.identifier as CFString, 1, nil) else {
            throw EditEngineError.encodingFailed
        }
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw EditEngineError.encodingFailed }
    }

}

private final class EditExportStaging {
    private static let imageName = "photo"
    private let parent: Int32
    private let directory: Int32
    private let name: String

    init(in url: URL) throws {
        let parent = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard parent >= 0 else { throw Self.posixError() }
        let name = ".image-preview-export-" + UUID().uuidString
        guard mkdirat(parent, name, 0o700) == 0 else {
            let error = Self.posixError()
            close(parent)
            throw error
        }
        let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard directory >= 0 else {
            let error = Self.posixError()
            unlinkat(parent, name, AT_REMOVEDIR)
            close(parent)
            throw error
        }
        self.parent = parent
        self.directory = directory
        self.name = name
    }

    deinit {
        // Descriptors still point to the original directories after a Finder rename.
        unlinkat(directory, Self.imageName, 0)
        if Self.isSameDirectory(directory, relativeTo: parent, name: name) {
            unlinkat(parent, name, AT_REMOVEDIR)
        }
        close(directory)
        close(parent)
    }

    func isIn(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            var opened = stat()
            var requested = stat()
            return fstat(parent, &opened) == 0 && fstatat(AT_FDCWD, path, &requested, 0) == 0
                && opened.st_dev == requested.st_dev && opened.st_ino == requested.st_ino
        }
    }

    func makeConsumer() throws -> CGDataConsumer {
        let descriptor = openat(directory, Self.imageName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw Self.posixError() }
        let file = Unmanaged.passRetained(FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
        var callbacks = CGDataConsumerCallbacks(putBytes: { info, buffer, length in
            guard let info else { return 0 }
            let fd = Unmanaged<FileHandle>.fromOpaque(info).takeUnretainedValue().fileDescriptor
            var written = 0
            while written < length {
                let amount = write(fd, buffer.advanced(by: written), length - written)
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { break }
                written += amount
            }
            return written
        }, releaseConsumer: { info in
            if let info { Unmanaged<FileHandle>.fromOpaque(info).release() }
        })
        guard let consumer = CGDataConsumer(info: file.toOpaque(), cbks: &callbacks) else {
            file.release()
            throw EditEngineError.encodingFailed
        }
        return consumer
    }

    func publish(as filename: String) throws {
        // The atomic rename fails even if the destination appeared while rendering.
        guard renameatx_np(directory, Self.imageName, parent, filename, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw EditEngineError.destinationExists }
            throw Self.posixError(code)
        }
    }

    /// Puts the staged file in the place of an existing one in a single step, so a reader sees the old file or the new one.
    func replace(_ filename: String) throws {
        guard renameat(directory, Self.imageName, parent, filename) == 0 else { throw Self.posixError() }
    }

    private static func isSameDirectory(_ descriptor: Int32, relativeTo parent: Int32, name: String) -> Bool {
        var opened = stat()
        var current = stat()
        return fstat(descriptor, &opened) == 0 && fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
            && opened.st_dev == current.st_dev && opened.st_ino == current.st_ino
    }

    private static func posixError(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}

private struct EditFileVersion: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modificationSeconds: Int
    let modificationNanoseconds: Int
    let changeSeconds: Int
    let changeNanoseconds: Int

    init?(_ info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modificationSeconds = info.st_mtimespec.tv_sec
        modificationNanoseconds = info.st_mtimespec.tv_nsec
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanoseconds = info.st_ctimespec.tv_nsec
    }

    static func read(from descriptor: Int32) -> Self? {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Self(info) : nil
    }

    static func read(at url: URL) -> Self? {
        url.withUnsafeFileSystemRepresentation { path in
            var info = stat()
            guard let path, fstatat(AT_FDCWD, path, &info, 0) == 0 else { return nil }
            return Self(info)
        }
    }
}

private struct EditInput {
    let source: CGImageSource
    let index: Int
    let version: EditFileVersion
    private let file: FileHandle

    init(url: URL, expected: EditFileVersion? = nil) throws {
        guard url.isFileURL else { throw EditEngineError.unreadablePhoto }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        }
        let fallback: EditEngineError = expected == nil ? .unreadablePhoto : .sourceChanged
        guard descriptor >= 0 else { throw fallback }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let version = EditFileVersion.read(from: descriptor) else { throw fallback }
        if let expected, version != expected { throw EditEngineError.sourceChanged }

        // Address ImageIO reads by descriptor so replacing the path cannot redirect decoding.
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, offset, count in
                guard let info else { return 0 }
                let fd = Unmanaged<FileHandle>.fromOpaque(info).takeUnretainedValue().fileDescriptor
                var received = 0
                while received < count {
                    let amount = pread(fd, buffer.advanced(by: received), count - received, offset + off_t(received))
                    if amount < 0 && errno == EINTR { continue }
                    guard amount > 0 else { break }
                    received += amount
                }
                return received
            }, releaseInfo: { info in
                if let info { Unmanaged<FileHandle>.fromOpaque(info).release() }
            }
        )
        let info = Unmanaged.passRetained(file)
        guard let provider = CGDataProvider(directInfo: info.toOpaque(), size: version.size, callbacks: &callbacks) else {
            info.release()
            throw EditEngineError.unreadablePhoto
        }
        guard let source = CGImageSourceCreateWithDataProvider(provider, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            if EditFileVersion.read(from: descriptor) != version || EditFileVersion.read(at: url) != version {
                throw EditEngineError.sourceChanged
            }
            throw EditEngineError.unreadablePhoto
        }
        self.file = file
        self.version = version
        self.source = source
        index = CGImageSourceGetPrimaryImageIndex(source)
    }

    func verifyVersion(at url: URL) throws {
        guard EditFileVersion.read(from: file.fileDescriptor) == version,
              EditFileVersion.read(at: url) == version else { throw EditEngineError.sourceChanged }
    }
}
