import AppKit
import CoreServices
import Darwin
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

func folderURL(_ url: URL) -> URL {
    URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
}

/// The closest folder above a missing one that still exists. Returns nil when the folder
/// sits on a volume that is not mounted, because the volume may come back.
/// Whether the file's content is not on this Mac, as with a photo that iCloud Drive keeps online only.
/// Reading such a file makes macOS download it first, which takes seconds and fills the disk again.
func isPlaceholder(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
}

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
        // Checking an internal volume is quick. An external disk may have to spin up first.
        let isInternal: Bool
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
                    let isInternal = (try? folder.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal == true
                    store(Entry(key: key, version: version, contents: contents, isInternal: isInternal), generation: generation)
                }
                return .success(contents)
            } catch {
                return .failure(FolderReadError(error))
            }
        }
    }

    /// A warm listing that is still current, checked on the caller's thread.
    /// Only folders on internal volumes qualify, so the check is a few system calls that cannot wait for a disk to wake.
    func cached(_ folder: URL, includeHidden: Bool = false) -> FolderContents? {
        let key = Key(path: folder.path, includeHidden: includeHidden)
        guard lock.withLock({ entries.contains { $0.key == key && $0.isInternal } }),
              let version = Version(key.path) else { return nil }
        return cached(key, version: version)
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

/// What changed directly inside a watched folder since the last report.
struct FolderChange: Sendable {
    /// A file or folder appeared, went away or was renamed, so the listing is out of date.
    var listing = false
    /// The names of files whose contents were written.
    var modified: Set<String> = []
    /// The names of files whose extended attributes were written.
    var attributes: Set<String> = []
    /// Something appeared, went away or was renamed in a subfolder.
    var deeper = false
}

/// Watches one folder and reports changes to the items directly in it. Changes deeper down are ignored.
final class FolderWatcher {
    private final class Target {
        let path: String
        let report: @Sendable (FolderChange) -> Void
        /// Asked on the watcher's queue only.
        private var imageExtensions: [String: Bool] = [:]

        func isImage(_ suffix: String) -> Bool {
            guard !suffix.isEmpty else { return false }
            let key = suffix.lowercased()
            if let known = imageExtensions[key] { return known }
            let image = UTType(filenameExtension: key)?.conforms(to: .image) == true
            imageExtensions[key] = image
            return image
        }

        init(path: String, report: @escaping @Sendable (FolderChange) -> Void) {
            self.path = path
            self.report = report
        }
    }

    private let stream: FSEventStreamRef
    private let queue = DispatchQueue(label: "Image Preview folder watcher", qos: .utility)
    private let target: Target

    /// Returns nil when the folder cannot be watched. The grid then updates on Refresh, as it did before.
    init?(_ folder: URL, report: @escaping @Sendable (FolderChange) -> Void) {
        // Events name real paths, so the folder is compared by its real path too. Foundation's own
        // resolution shortens /private/tmp to /tmp, which no event path starts with.
        guard let resolved = realpath(folder.path, nil) else { return nil }
        let path = String(cString: resolved)
        free(resolved)
        let target = Target(path: path, report: report)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(target).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        guard let stream = FSEventStreamCreate(
            nil, { _, info, count, paths, flags, _ in
                guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
                let target = Unmanaged<Target>.fromOpaque(info).takeUnretainedValue()
                var change = FolderChange()
                for index in 0..<min(count, paths.count) {
                    let flag = Int(flags[index])
                    let path = paths[index] as NSString
                    // The folder itself moved or went away, or events were dropped: read everything again.
                    if flag & (kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMustScanSubDirs) != 0 || path as String == target.path {
                        change.listing = true
                        continue
                    }
                    let moved = flag & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
                    guard path.deletingLastPathComponent == target.path else {
                        // Deeper down only folders and photos matter. Other files come and go all the time,
                        // in a home folder every few seconds.
                        if moved, flag & kFSEventStreamEventFlagItemIsDir != 0 || target.isImage(path.pathExtension) { change.deeper = true }
                        continue
                    }
                    let name = path.lastPathComponent
                    if moved { change.listing = true }
                    if flag & kFSEventStreamEventFlagItemModified != 0 { change.modified.insert(name) }
                    if flag & kFSEventStreamEventFlagItemXattrMod != 0 { change.attributes.insert(name) }
                }
                if change.listing || change.deeper || !change.modified.isEmpty || !change.attributes.isEmpty { target.report(change) }
            }, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, UInt32(flags)
        ) else { return nil }
        self.stream = stream
        self.target = target
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // A report that is already running on the queue still reads the target.
        queue.async { [target] in _ = target }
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

    /// Decode sizes for grid thumbnails. A cell uses the smallest one that covers it.
    static let thumbnailSizes = [320, 512]
    static let shared = PhotoImages()

    private final class Entry: @unchecked Sendable {
        let image: CGImage
        let version: String

        init(image: CGImage, version: String) {
            self.image = image
            self.version = version
        }
    }

    private final class Waiter: @unchecked Sendable {
        var cancelled = false
    }

    /// One decode that every request for the same file version and size waits on.
    private final class Flight: @unchecked Sendable {
        var waiters: [(waiter: Waiter, continuation: CheckedContinuation<CGImage?, Never>)] = []
        var started = false
        var queues: [OperationQueue] = []
        weak var operation: Operation?
    }

    // Thumbnails have their own budget, so a viewer frame of tens of megabytes cannot evict a screenful of them.
    private let thumbnailCache = NSCache<NSString, Entry>()
    private let frameCache = NSCache<NSString, Entry>()
    private let largestFrame: Int
    // A photo smaller than the requested size is stored once, under its own size. These map the requested key to it.
    private let thumbnailKeys = NSCache<NSString, NSString>()
    private let frameKeys = NSCache<NSString, NSString>()
    private let lock = NSLock()
    private var flights: [String: Flight] = [:]
    private var prefetches: [String: (id: UUID, task: Task<Void, Never>)] = [:]

    private let lookups = PhotoImages.queue("Image Preview image lookup", 4, .userInitiated)
    private let thumbnails = PhotoImages.queue(
        "Image Preview thumbnails", max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)), .userInitiated
    )
    private let preview = PhotoImages.queue("Image Preview preview", 1, .userInitiated)
    private let viewer = PhotoImages.queue("Image Preview viewer", 2, .userInitiated)
    private let original = PhotoImages.queue("Image Preview original size", 1, .userInitiated)
    private let neighbors = PhotoImages.queue("Image Preview viewer neighbors", 1, .utility)

    init() {
        let megabyte = 1_024 * 1_024
        let memory = Int(clamping: ProcessInfo.processInfo.physicalMemory)
        thumbnailCache.totalCostLimit = max(192 * megabyte, min(768 * megabyte, memory / 16))
        frameCache.totalCostLimit = 256 * megabyte
        largestFrame = 128 * megabyte
        thumbnailKeys.countLimit = 8_192
        frameKeys.countLimit = 1_024
    }

    private static func queue(_ name: String, _ concurrency: Int, _ qualityOfService: QualityOfService) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = name
        queue.maxConcurrentOperationCount = concurrency
        queue.qualityOfService = qualityOfService
        return queue
    }

    private static func key(_ url: URL, _ maxPixels: Int?) -> String {
        "\(url.path)|\(maxPixels ?? 0)"
    }

    private func entry(_ key: String, in cache: NSCache<NSString, Entry>) -> Entry? {
        if let entry = cache.object(forKey: key as NSString) { return entry }
        return sharedKeys(for: cache).object(forKey: key as NSString).flatMap { cache.object(forKey: $0) }
    }

    private func share(_ storedKey: String, as key: String, in cache: NSCache<NSString, Entry>) {
        // An older, larger version of the file may still sit under the requested key and would hide the shared entry.
        cache.removeObject(forKey: key as NSString)
        sharedKeys(for: cache).setObject(storedKey as NSString, forKey: key as NSString)
    }

    private func sharedKeys(for cache: NSCache<NSString, Entry>) -> NSCache<NSString, NSString> {
        cache === thumbnailCache ? thumbnailKeys : frameKeys
    }

    /// The decoded thumbnail if memory holds one, without checking the file. Safe on the main thread.
    /// Falls back to another thumbnail size, which stands in until the requested one is decoded.
    func cachedThumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        if let entry = entry(Self.key(url, maxPixels), in: thumbnailCache) { return entry.image }
        for size in Self.thumbnailSizes where size != maxPixels {
            if let entry = entry(Self.key(url, size), in: thumbnailCache) { return entry.image }
        }
        return nil
    }

    /// The decoded preview or viewer frame if memory holds one, without checking the file. Safe on the main thread.
    func cachedFrame(_ url: URL, maxPixels: Int?) -> CGImage? {
        entry(Self.key(url, maxPixels), in: frameCache)?.image
    }

    func image(_ url: URL, maxPixels: Int?, thumbnail: Bool = false) async -> CGImage? {
        await image(url, maxPixels: maxPixels, purpose: thumbnail ? .thumbnail : .preview)
    }

    func image(_ url: URL, maxPixels: Int?, purpose: Purpose, background: Bool = false) async -> CGImage? {
        let url = URL(fileURLWithPath: url.path, isDirectory: false)
        let key = Self.key(url, maxPixels)
        let cache = purpose == .thumbnail ? thumbnailCache : frameCache
        // The file check runs on its own queue, so an image already in memory never waits behind a decode.
        guard let file = await version(of: url), !Task.isCancelled else { return nil }
        let version = file.version
        if let entry = entry(key, in: cache), entry.version == version { return entry.image }
        if file.placeholder, purpose != .viewer {
            // Only the viewer downloads a photo that is kept online. The grid and the preview draw the picture
            // the system has for it, and the photos next to the viewed one are not fetched ahead.
            guard purpose != .prefetch, let maxPixels else { return nil }
            return await systemThumbnail(of: url, maxPixels: maxPixels, version: version, key: key, cache: cache)
        }

        let work: OperationQueue
        switch purpose {
        case .thumbnail: work = thumbnails
        case .preview: work = preview
        case .viewer: work = maxPixels == nil ? original : viewer
        case .prefetch: work = neighbors
        }
        return await decoded(url, maxPixels: maxPixels, version: version, thumbnail: purpose == .thumbnail, on: work, background: background)
    }

    /// Decodes thumbnails the grid is about to show. Each call replaces the previous wish list.
    func prefetchThumbnails(_ urls: [URL], maxPixels: Int) {
        let wanted = Set(urls.map { Self.key($0, maxPixels) })
        lock.lock()
        let dropped = prefetches.keys.filter { !wanted.contains($0) }.compactMap { prefetches.removeValue(forKey: $0)?.task }
        for url in urls {
            let key = Self.key(url, maxPixels)
            guard prefetches[key] == nil, entry(key, in: thumbnailCache) == nil else { continue }
            let id = UUID()
            let task = Task(priority: .utility) { [weak self] in
                _ = await self?.image(url, maxPixels: maxPixels, purpose: .thumbnail, background: true)
                self?.lock.withLock {
                    if self?.prefetches[key]?.id == id { self?.prefetches[key] = nil }
                }
            }
            prefetches[key] = (id, task)
        }
        lock.unlock()
        // Cancelling runs the task's cancellation handler on this thread, and that handler takes the lock.
        dropped.forEach { $0.cancel() }
    }

    /// The picture QuickLook has for a file. For a photo kept online it comes from iCloud Drive, without a download.
    private func systemThumbnail(
        of url: URL, maxPixels: Int, version: String, key: String, cache: NSCache<NSString, Entry>
    ) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: maxPixels, height: maxPixels), scale: 1, representationTypes: .all
        )
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage else { return nil }
        cache.setObject(Entry(image: image, version: version), forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    private func version(of url: URL) async -> (version: String, placeholder: Bool)? {
        let cancellation = Cancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lookups.addOperation {
                    let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .fileIdentifierKey]
                    // A request cancelled while it waited must not spend a file call, which can be slow on a network volume.
                    guard !cancellation.isCancelled, let values = try? url.resourceValues(forKeys: keys) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                    // A download changes none of these, so the state is part of the version: the system's picture
                    // gives way to the photo's own pixels once the file is here.
                    let placeholder = isPlaceholder(url)
                    let version = "\(values.fileIdentifier ?? 0)|\(modified)|\(values.fileSize ?? 0)\(placeholder ? "|online" : "")"
                    continuation.resume(returning: (version, placeholder))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func decoded(
        _ url: URL, maxPixels: Int?, version: String, thumbnail: Bool, on work: OperationQueue, background: Bool
    ) async -> CGImage? {
        let flightKey = "\(Self.key(url, maxPixels))|\(version)|\(thumbnail)"
        let waiter = Waiter()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                let operation = BlockOperation { [self] in
                    fly(flightKey, url: url, maxPixels: maxPixels, version: version, thumbnail: thumbnail)
                }
                if let flight = flights[flightKey] {
                    flight.waiters.append((waiter, continuation))
                    var enqueue = false
                    if !background, !flight.started {
                        flight.operation?.queuePriority = .normal
                        // Queued for the viewer's neighbors, now wanted on screen: also queue it where it starts sooner.
                        // Whichever operation runs first decodes, the other finds the flight started or gone.
                        enqueue = !flight.queues.contains { $0 === work }
                        if enqueue { flight.queues.append(work) }
                    }
                    lock.unlock()
                    if enqueue { work.addOperation(operation) }
                    return
                }
                let flight = Flight()
                flight.waiters = [(waiter, continuation)]
                flight.queues = [work]
                operation.queuePriority = background ? .low : .normal
                flight.operation = operation
                flights[flightKey] = flight
                lock.unlock()
                work.addOperation(operation)
            }
        } onCancel: {
            lock.withLock { waiter.cancelled = true }
        }
    }

    private func fly(_ flightKey: String, url: URL, maxPixels: Int?, version: String, thumbnail: Bool) {
        lock.lock()
        guard let flight = flights[flightKey], !flight.started else {
            lock.unlock()
            return
        }
        // Nobody is waiting any more, for example after a fast scroll past the cell.
        if flight.waiters.allSatisfy(\.waiter.cancelled) {
            flights[flightKey] = nil
            lock.unlock()
            flight.waiters.forEach { $0.continuation.resume(returning: nil) }
            return
        }
        flight.started = true
        lock.unlock()

        // A decode that has started always finishes and is cached, even if its cell has scrolled away.
        let image = render(url, maxPixels: maxPixels, version: version, cache: thumbnail ? thumbnailCache : frameCache)
        lock.lock()
        flights[flightKey] = nil
        let waiters = flight.waiters
        lock.unlock()
        waiters.forEach { $0.continuation.resume(returning: image) }
    }

    /// A camera RAW file takes far longer to develop than a JPEG takes to decode, and it carries a JPEG preview
    /// from the camera. A grid thumbnail is drawn from that preview when it is large enough for the cell.
    /// The viewer always develops the RAW data.
    private func embeddedPreview(of source: CGImageSource, pixelLimit: Int, thumbnail: Bool) -> CGImage? {
        guard thumbnail, let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .rawImage),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              max(preview.width, preview.height) * 4 >= pixelLimit * 3
        else { return nil }
        return preview
    }

    private func render(_ url: URL, maxPixels: Int?, version: String, cache: NSCache<NSString, Entry>) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longEdge = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let pixelLimit = longEdge > 0 ? min(maxPixels ?? longEdge, longEdge) : maxPixels ?? 1

        // Fit to Window and Actual Size of a small photo are the same pixels, so they share one entry.
        let key = Self.key(url, maxPixels)
        let storedKey = Self.key(url, pixelLimit)
        if storedKey != key, let entry = cache.object(forKey: storedKey as NSString), entry.version == version {
            share(storedKey, as: key, in: cache)
            return entry.image
        }
        guard let image = embeddedPreview(of: source, pixelLimit: pixelLimit, thumbnail: cache === thumbnailCache)
            ?? CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary) else { return nil }
        let cost = image.bytesPerRow * image.height
        if cost <= (cache === frameCache ? largestFrame : cache.totalCostLimit) {
            cache.setObject(Entry(image: image, version: version), forKey: storedKey as NSString, cost: cost)
            if storedKey != key { share(storedKey, as: key, in: cache) }
        }
        return image
    }
}
