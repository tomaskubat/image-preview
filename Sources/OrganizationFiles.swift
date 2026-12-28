import Darwin
import Foundation

enum PhotoOrganizationError: LocalizedError, Sendable {
    case invalidName, unchangedName, sameFolder, conflict, unavailable, changed, symbolicLink
    case permission, samplesReadOnly, differentVolume, unsupportedVolume, fileOperation, ratingStorage, ratingCouldNotFollow
    case livePhotoVideo

    var errorDescription: String? {
        switch self {
        case .invalidName: "Enter a name without slashes, colons, or control characters."
        case .unchangedName: "Enter a different name."
        case .sameFolder: "The photo is already in that folder."
        case .conflict: "An item with that name already exists in the destination folder."
        case .unavailable: "The photo or destination folder is unavailable."
        case .changed: "The photo has changed. Select it again and retry."
        case .symbolicLink: "Choose a photo and folder without symbolic links."
        case .permission: "Image Preview doesn’t have permission to change files in this location."
        case .samplesReadOnly: "The bundled sample photos are read-only."
        case .differentVolume: "Choose a destination folder on the same volume as the photo."
        case .unsupportedVolume: "This volume doesn’t support moving a photo safely without replacing another item."
        case .fileOperation: "Image Preview couldn’t change the photo’s location."
        case .ratingStorage: "Image Preview couldn’t access its rating library."
        case .ratingCouldNotFollow: "The photo moved, but Image Preview couldn’t transfer its rating."
        case .livePhotoVideo: "The video of this Live Photo couldn’t follow, so the photo was left where it was."
        }
    }

    fileprivate init(errno: Int32) {
        switch errno {
        case EACCES, EPERM, EROFS: self = .permission
        case ENOENT, ENOTDIR, ENODEV, ENXIO: self = .unavailable
        case EEXIST, ENOTEMPTY: self = .conflict
        case ELOOP: self = .symbolicLink
        case ENAMETOOLONG: self = .invalidName
        case EXDEV: self = .differentVolume
        case ENOTSUP: self = .unsupportedVolume
        default: self = .fileOperation
        }
    }
}

struct PhotoFileSelection: Sendable {
    let url: URL
    fileprivate let version: FileVersion
    fileprivate let directory: FileNode

    static func nameStem(of url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    static func isValidStem(_ name: String) -> Bool {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        return name != "." && name != ".." && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.rangeOfCharacter(from: forbidden) == nil
    }

    fileprivate func renamed(to stem: String) throws -> String {
        guard Self.isValidStem(stem) else { throw PhotoOrganizationError.invalidName }
        let suffix = url.pathExtension
        let name = suffix.isEmpty ? stem : "\(stem).\(suffix)"
        guard name != url.lastPathComponent else { throw PhotoOrganizationError.unchangedName }
        return name
    }
}

struct PhotoLocationChange: Sendable {
    let source: URL
    let destination: URL
}

enum PhotoOrganizationChange: Sendable {
    case rating(URL)
    case location(PhotoLocationChange)
}

struct PhotoOrganizationUpdate: Sendable {
    let change: PhotoOrganizationChange
    let origin: UUID?
}

actor PhotoOrganization {
    private static let persistent = PhotoOrganization(databaseURL: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
    )[0].appendingPathComponent("Image Preview/Ratings.sqlite3"), writesAttributes: true)
    private static let testing = PhotoOrganization(databaseURL: nil)

    static func shared(testMode: Bool) -> PhotoOrganization {
        #if IMAGE_PREVIEW_TESTING
        testing
        #else
        testMode ? testing : persistent
        #endif
    }

    private let databaseURL: URL?
    private let samples: URL?
    /// Ratings are written to the photo files as an attribute. A test session leaves the files alone
    /// and keeps its ratings in memory.
    private let writesAttributes: Bool
    private var database: RatingsDatabase?
    private var observers: [UUID: AsyncStream<PhotoOrganizationUpdate>.Continuation] = [:]

    init(
        databaseURL: URL?, samples: URL? = Bundle.main.resourceURL?.appendingPathComponent("Samples", isDirectory: true),
        writesAttributes: Bool = false
    ) {
        self.databaseURL = databaseURL
        self.samples = samples
        self.writesAttributes = writesAttributes
    }

    /// The ratings of the photos in a folder. A rating on the file itself comes first. The database holds
    /// the ratings of files that cannot carry one, and those given before ratings moved to the files.
    func ratings(in folder: URL) throws -> FolderRatings {
        try Task.checkCancellation()
        let database = try ratingDatabase()
        let records = try database.ratings(in: organizationPath(folder))
        try Task.checkCancellation()
        let directory = try PhotoDirectory(folder)
        var matches: [String: PhotoRating] = [:]
        var stored: [String: String] = [:]
        for (name, record) in records where record.rating != .unrated {
            try Task.checkCancellation()
            if (try? directory.fileVersion(name).ratingIdentity) == record.fileIdentity {
                matches[name] = record.rating
                stored[name] = record.fileIdentity
            }
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let writes = writesAttributes && !((try? directory.isWithin(samples)) ?? true)
        for name in names where !name.hasPrefix(".") {
            try Task.checkCancellation()
            let path = directory.path + "/" + name
            if let rating = RatingAttribute.read(path) {
                matches[name] = rating
            } else if writes, let rating = matches[name], let identity = stored[name], RatingAttribute.write(rating, to: path) {
                // An earlier rating moves from the database onto its file, where it survives a move in Finder.
                try? database.set(.unrated, in: directory.path, name: name, fileIdentity: identity)
            }
        }
        return FolderRatings(matches)
    }

    /// The ratings of the named files only. A change to a few files of a large folder asks for these
    /// and leaves the other files unread.
    func ratings(in folder: URL, named names: Set<String>) throws -> [String: PhotoRating] {
        let database = try ratingDatabase()
        let directory = try PhotoDirectory(folder)
        let records = names.count > 8 ? try database.ratings(in: directory.path) : [:]
        var result: [String: PhotoRating] = [:]
        for name in names {
            try Task.checkCancellation()
            if let rating = RatingAttribute.read(directory.path + "/" + name) {
                result[name] = rating
                continue
            }
            let record = names.count > 8 ? records[name] : try database.rating(in: directory.path, name: name)
            let stored = record.flatMap { record in
                (try? directory.fileVersion(name).ratingIdentity) == record.fileIdentity ? record.rating : nil
            }
            result[name] = stored ?? .unrated
        }
        return result
    }

    func setRating(_ rating: PhotoRating, for photo: URL, origin: UUID? = nil) throws {
        let directory = try PhotoDirectory(photo.deletingLastPathComponent())
        let name = photo.lastPathComponent
        let version = try directory.fileVersion(name)
        let path = directory.path + "/" + name
        let writes = writesAttributes && !((try? directory.isWithin(samples)) ?? true)
        if writes, RatingAttribute.write(rating, to: path) {
            // The file carries the rating now, so the database keeps none for it.
            try? ratingDatabase().set(.unrated, in: directory.path, name: name, fileIdentity: version.ratingIdentity)
        } else {
            // The file cannot take the rating, or must not be touched: it stays in the database, and a rating
            // left on the file from before must not answer for it.
            if writes || RatingAttribute.read(path) != nil { _ = RatingAttribute.write(.unrated, to: path) }
            try ratingDatabase().set(rating, in: directory.path, name: name, fileIdentity: version.ratingIdentity)
        }
        publish(.rating(photo), origin: origin)
    }

    func selectFile(_ photo: URL) throws -> PhotoFileSelection {
        let directory = try PhotoDirectory(photo.deletingLastPathComponent())
        try checkSampleProtection(directory)
        return PhotoFileSelection(url: photo, version: try directory.fileVersion(photo.lastPathComponent), directory: directory.node)
    }

    func rename(_ photo: PhotoFileSelection, to stem: String, origin: UUID? = nil) throws -> PhotoLocationChange {
        try relocate(photo, to: photo.url.deletingLastPathComponent(), name: photo.renamed(to: stem), origin: origin)
    }

    func move(_ photo: PhotoFileSelection, to folder: URL, origin: UUID? = nil) throws -> PhotoLocationChange {
        try relocate(photo, to: folder, name: photo.url.lastPathComponent, origin: origin)
    }

    func changes() -> AsyncStream<PhotoOrganizationUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PhotoOrganizationUpdate>.makeStream()
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    private func publish(_ change: PhotoOrganizationChange, origin: UUID?) {
        let update = PhotoOrganizationUpdate(change: change, origin: origin)
        for observer in observers.values { observer.yield(update) }
    }

    private func ratingDatabase() throws -> RatingsDatabase {
        if let database { return database }
        do {
            let database = try RatingsDatabase(url: databaseURL)
            self.database = database
            return database
        } catch {
            throw PhotoOrganizationError.ratingStorage
        }
    }

    private func checkSampleProtection(_ directory: PhotoDirectory) throws {
        if let samples, try directory.isWithin(samples) { throw PhotoOrganizationError.samplesReadOnly }
    }

    private func relocate(_ photo: PhotoFileSelection, to folder: URL, name: String, origin: UUID?) throws -> PhotoLocationChange {
        let source = try PhotoDirectory(photo.url.deletingLastPathComponent())
        let destination = try PhotoDirectory(folder)
        let originalName = photo.url.lastPathComponent
        guard source.node == photo.directory, try source.fileVersion(originalName) == photo.version else {
            throw PhotoOrganizationError.changed
        }
        try checkSampleProtection(source)
        try checkSampleProtection(destination)
        guard source.node != destination.node || originalName != name else { throw PhotoOrganizationError.sameFolder }
        guard source.node.device == destination.node.device else { throw PhotoOrganizationError.differentVolume }

        let database = try ratingDatabase()
        let change = PhotoLocationChange(source: photo.url, destination: folder.appendingPathComponent(name, isDirectory: false))
        try database.begin()
        defer { database.rollback() }
        let identity = photo.version.ratingIdentity
        let stored = try database.rating(in: source.path, name: originalName)
        let rating = stored.flatMap { $0.fileIdentity == identity ? $0.rating : nil } ?? .unrated
        try database.set(.unrated, in: source.path, name: originalName, fileIdentity: identity)
        try database.set(rating, in: destination.path, name: name, fileIdentity: identity)
        guard try source.fileVersion(originalName) == photo.version else { throw PhotoOrganizationError.changed }
        try source.move(originalName, to: destination, name: name)

        do {
            try database.commit()
        } catch {
            // Restore the original name if a failed commit leaves the rating there.
            do {
                guard try destination.fileVersion(name).ratingIdentity == identity else { throw PhotoOrganizationError.changed }
                try destination.move(name, to: source, name: originalName)
            } catch {
                publish(.location(change), origin: nil)
                throw PhotoOrganizationError.ratingCouldNotFollow
            }
            throw PhotoOrganizationError.ratingStorage
        }
        publish(.location(change), origin: origin)
        return change
    }
}

func organizationPath(_ url: URL) -> String {
    let path = url.standardizedFileURL.path
    for alias in ["/tmp", "/var", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
        return "/private" + path
    }
    return path
}

fileprivate struct FileNode: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

fileprivate struct FileVersion: Equatable, Sendable {
    let node: FileNode
    let createdSeconds: Int
    let createdNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    var ratingIdentity: String { "\(node.device):\(node.inode):\(createdSeconds):\(createdNanoseconds)" }

    init(_ info: stat) {
        node = FileNode(info)
        createdSeconds = info.st_birthtimespec.tv_sec
        createdNanoseconds = info.st_birthtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}

private final class PhotoDirectory {
    let path: String
    let node: FileNode
    private let descriptor: Int32
    private static let searchFlags = O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC

    init(_ url: URL) throws {
        guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else {
            throw PhotoOrganizationError.unavailable
        }
        path = organizationPath(url)
        let opened = open(path, Self.searchFlags)
        guard opened >= 0 else { throw PhotoOrganizationError(errno: errno) }
        var info = stat()
        guard fstat(opened, &info) == 0 else {
            let error = PhotoOrganizationError(errno: errno)
            close(opened)
            throw error
        }
        descriptor = opened
        node = FileNode(info)
    }

    deinit { close(descriptor) }

    func fileVersion(_ name: String) throws -> FileVersion {
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw PhotoOrganizationError(errno: errno)
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return FileVersion(info)
        case S_IFLNK: throw PhotoOrganizationError.symbolicLink
        default: throw PhotoOrganizationError.unavailable
        }
    }

    func move(_ original: String, to destination: PhotoDirectory, name: String) throws {
        let flags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
        guard renameatx_np(descriptor, original, destination.descriptor, name, flags) == 0 else {
            throw PhotoOrganizationError(errno: errno)
        }
    }

    /// A folder that is not set is never an ancestor.
    func isWithin(_ protectedDirectory: URL?) throws -> Bool {
        guard let protectedDirectory else { return false }
        return try isWithin(protectedDirectory)
    }

    func isWithin(_ protectedDirectory: URL) throws -> Bool {
        var protectedInfo = stat()
        guard stat(organizationPath(protectedDirectory), &protectedInfo) == 0 else {
            if errno == ENOENT { return false }
            throw PhotoOrganizationError(errno: errno)
        }

        let protectedNode = FileNode(protectedInfo)
        var currentNode = node
        var current = dup(descriptor)
        guard current >= 0 else { throw PhotoOrganizationError(errno: errno) }
        defer { close(current) }
        while currentNode != protectedNode {
            let parent = openat(current, "..", Self.searchFlags)
            guard parent >= 0 else { throw PhotoOrganizationError(errno: errno) }
            close(current)
            current = parent

            var parentInfo = stat()
            guard fstat(current, &parentInfo) == 0 else { throw PhotoOrganizationError(errno: errno) }
            let parentNode = FileNode(parentInfo)
            if parentNode == currentNode { return false }
            currentNode = parentNode
        }
        return true
    }
}
