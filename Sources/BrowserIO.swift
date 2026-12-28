import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

func folderURL(_ url: URL) -> URL {
    URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
}

/// The closest folder above a missing one that still exists. Returns nil when the folder
/// sits on a volume that is not mounted, because the volume may come back.
func nearestExistingParent(of folder: URL) -> URL? {
    var candidate = folderURL(folder)
    while candidate.path != "/" {
        candidate = folderURL(candidate.deletingLastPathComponent())
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return candidate.path == "/Volumes" ? nil : candidate
        }
    }
    return nil
}

func openedPhotoURLs(_ urls: [URL]) -> [URL] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey]
    var seen: Set<URL> = []
    return urls.compactMap { url in
        guard url.isFileURL, [nil, "", "localhost"].contains(url.host),
              let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)
        guard type?.conforms(to: .image) == true || values.contentType?.conforms(to: .image) == true else { return nil }
        let photo = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: false)
        return seen.insert(photo).inserted ? photo : nil
    }
}

private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
}

final class BrowserWork: Sendable {
    private let queue: OperationQueue

    init(name: String, concurrency: Int, qualityOfService: QualityOfService) {
        queue = OperationQueue()
        queue.name = name
        queue.maxConcurrentOperationCount = concurrency
        queue.qualityOfService = qualityOfService
    }

    func run<Value: Sendable>(
        _ operation: @escaping @Sendable (_ isCancelled: () -> Bool) -> Value?
    ) async -> Value? {
        let cancellation = Cancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.addOperation {
                    let result = cancellation.isCancelled ? nil : operation { cancellation.isCancelled }
                    continuation.resume(returning: cancellation.isCancelled ? nil : result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }
}

struct FolderContents: Sendable {
    let folders: [URL]
    let photos: [URL]

    static func read(
        _ folder: URL,
        includeHidden: Bool = false,
        includePhotos: Bool = true,
        isCancelled: () -> Bool = { false }
    ) throws -> Self {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys),
            options: includeHidden ? [] : [.skipsHiddenFiles]
        )
        var folders: [URL] = []
        var photos: [URL] = []
        var imageExtensions: [String: Bool] = [:]
        for url in urls {
            if isCancelled() { throw CancellationError() }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                if values.isPackage != true { folders.append(folderURL(url)) }
            } else if includePhotos, values.isRegularFile == true {
                let ext = url.pathExtension.lowercased()
                let isImage = imageExtensions[ext] ?? (UTType(filenameExtension: ext)?.conforms(to: .image) == true)
                imageExtensions[ext] = isImage
                if isImage || (ext.isEmpty && (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true) {
                    photos.append(url)
                }
            }
        }
        let byName: (URL, URL) -> Bool = {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        if isCancelled() { throw CancellationError() }
        return Self(folders: folders.sorted(by: byName), photos: photos.sorted(by: byName))
    }
}

final class FolderListings: @unchecked Sendable {
    private struct Key: Equatable {
        let path: String
        let includeHidden: Bool
    }

    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ path: String) {
            guard let stream = opendir(path) else { return nil }
            defer { closedir(stream) }
            let descriptor = dirfd(stream)
            var directory = stat()
            var volume = statfs()
            guard faccessat(descriptor, ".", X_OK, AT_EACCESS) == 0,
                  fstat(descriptor, &directory) == 0,
                  fstatfs(descriptor, &volume) == 0,
                  volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  directory.st_ino != 0, directory.st_mtimespec.tv_sec > 0 else { return nil }
            device = directory.st_dev
            inode = directory.st_ino
            modifiedSeconds = directory.st_mtimespec.tv_sec
            modifiedNanoseconds = directory.st_mtimespec.tv_nsec
            changedSeconds = directory.st_ctimespec.tv_sec
            changedNanoseconds = directory.st_ctimespec.tv_nsec
        }
    }

    private struct Entry {
        let key: Key
        let version: Version
        let contents: FolderContents
        var itemCount: Int { contents.folders.count + contents.photos.count }
    }

    private let work = BrowserWork(name: "Image Preview photo list", concurrency: 2, qualityOfService: .userInitiated)
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var generation = 0

    func read(_ folder: URL, includeHidden: Bool = false, force: Bool = false) async -> Result<FolderContents, FolderReadError>? {
        await work.run { [self] isCancelled in
            let key = Key(path: folder.path, includeHidden: includeHidden)
            let generation = lock.withLock {
                if force { entries.removeAll { $0.key == key } }
                return self.generation
            }
            let version = Version(key.path)
            if let version, !force, let contents = cached(key, version: version) {
                return .success(contents)
            }
            do {
                let contents = try FolderContents.read(folder, includeHidden: includeHidden, isCancelled: isCancelled)
                if !isCancelled(), let version, Version(key.path) == version {
                    store(Entry(key: key, version: version, contents: contents), generation: generation)
                }
                return .success(contents)
            } catch {
                return .failure(FolderReadError(error))
            }
        }
    }

    func invalidate(under directory: URL) {
        let path = directory.path
        let prefix = path.hasSuffix("/") ? path : path + "/"
        lock.withLock {
            generation += 1
            entries.removeAll { $0.key.path == path || $0.key.path.hasPrefix(prefix) }
        }
    }

    private func cached(_ key: Key, version: Version) -> FolderContents? {
        lock.withLock {
            guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = entries.remove(at: index)
            guard entry.version == version else { return nil }
            entries.append(entry)
            return entry.contents
        }
    }

    private func store(_ entry: Entry, generation: Int) {
        let itemLimit = 32_000
        guard entry.itemCount <= itemLimit else { return }
        lock.withLock {
            guard self.generation == generation else { return }
            entries.removeAll { $0.key == entry.key }
            entries.append(entry)
            while entries.count > 8 || entries.reduce(0, { $0 + $1.itemCount }) > itemLimit {
                entries.removeFirst()
            }
        }
    }
}

enum FolderReadError: String, Error, Sendable {
    case permission = "Image Preview doesn’t have permission to read this folder."
    case unavailable = "This folder is unavailable."
    case unreadable = "This folder couldn’t be read."

    init(_ error: Error) {
        let failure = error as NSError
        switch (failure.domain, failure.code) {
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSPOSIXErrorDomain, 1), (NSPOSIXErrorDomain, 13):
            self = .permission
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError), (NSCocoaErrorDomain, NSFileNoSuchFileError),
             (NSPOSIXErrorDomain, 2), (NSPOSIXErrorDomain, 20):
            self = .unavailable
        default:
            if let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError {
                self.init(underlying)
            } else {
                self = .unreadable
            }
        }
    }
}

final class PhotoImages: @unchecked Sendable {
    enum Purpose { case thumbnail, preview, viewer, prefetch }

    static let shared = PhotoImages()
    private let cache = NSCache<NSString, CGImage>()
    private let thumbnails = BrowserWork(name: "Image Preview thumbnails", concurrency: 3, qualityOfService: .userInitiated)
    private let preview = BrowserWork(name: "Image Preview preview", concurrency: 1, qualityOfService: .userInitiated)
    private let viewer = BrowserWork(name: "Image Preview viewer", concurrency: 2, qualityOfService: .userInitiated)
    private let original = BrowserWork(name: "Image Preview original size", concurrency: 1, qualityOfService: .userInitiated)
    private let neighbors = BrowserWork(name: "Image Preview viewer neighbors", concurrency: 1, qualityOfService: .utility)

    init() {
        cache.totalCostLimit = 96 * 1_024 * 1_024
        cache.countLimit = 1_024
    }

    func image(_ url: URL, maxPixels: Int?, thumbnail: Bool = false) async -> CGImage? {
        await image(url, maxPixels: maxPixels, purpose: thumbnail ? .thumbnail : .preview)
    }

    func image(_ url: URL, maxPixels: Int?, purpose: Purpose) async -> CGImage? {
        let work: BrowserWork
        switch purpose {
        case .thumbnail: work = thumbnails
        case .preview: work = preview
        case .viewer: work = maxPixels == nil ? original : viewer
        case .prefetch: work = neighbors
        }
        return await work.run { [self] isCancelled in
            let url = URL(fileURLWithPath: url.path, isDirectory: false)
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .fileIdentifierKey]) else { return nil }
            let version = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let key = "\(url.path)|\(values.fileIdentifier ?? 0)|\(version)|\(values.fileSize ?? 0)|\(maxPixels ?? 0)" as NSString
            if let result = cache.object(forKey: key) { return result }
            guard !isCancelled(), let source = CGImageSourceCreateWithURL(url as CFURL, [
                kCGImageSourceShouldCache: false,
            ] as CFDictionary) else { return nil }

            let pixelLimit: Int
            if let maxPixels {
                pixelLimit = maxPixels
            } else {
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 1
                let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 1
                pixelLimit = max(width, height)
            }
            guard !isCancelled(),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary), !isCancelled() else { return nil }
            let cost = image.bytesPerRow * image.height
            if cost <= cache.totalCostLimit {
                cache.setObject(image, forKey: key, cost: cost)
            }
            return image
        }
    }
}
