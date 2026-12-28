import Darwin
import Foundation
import UniformTypeIdentifiers

/// The names of every photo under one folder, read once in the background and searched in memory.
///
/// Typing a query must not wait for the disk, so the tree is walked a single time with `readdir`, which reports
/// the kind of each entry without a second call per file. Names are kept as lower-case bytes in one buffer and
/// matched with `memmem`. A search runs over what has been read so far, so results appear while the walk continues.
final class PhotoNameIndex: @unchecked Sendable {
    struct Results: Sendable {
        /// The matches in name order, at most the requested limit.
        let photos: [URL]
        /// How many names matched, including those over the limit.
        let total: Int
        /// False while the walk is still reading folders.
        let complete: Bool
        /// The folder holds more photos than the index takes, so some names were not searched.
        let truncated: Bool
    }

    /// More photos than this are not indexed. The search then says that it is incomplete.
    static let capacity = 2_000_000

    let root: URL
    let includeHidden: Bool

    private let lock = NSLock()
    private var folded: [UInt8] = []
    private var foldedEnds: [Int] = []
    private var names: [String] = []
    private var folderOf: [Int32] = []
    private var folders: [String] = []
    private var finished = false
    private var stopped = false
    private var truncated = false

    init(root: URL, includeHidden: Bool) {
        self.root = root
        self.includeHidden = includeHidden
        let thread = Thread { [self] in walk() }
        thread.name = "Image Preview search index"
        thread.qualityOfService = .userInitiated
        thread.stackSize = 1 << 20
        thread.start()
    }

    /// Stops the walk. The index is thrown away after this.
    func cancel() { lock.withLock { stopped = true } }

    var isComplete: Bool { lock.withLock { finished } }
    var count: Int { lock.withLock { names.count } }

    /// Lower-cases the text and removes accents, the way indexed names are stored.
    static func fold(_ text: String) -> [UInt8] {
        var bytes = Array(text.utf8)
        if bytes.allSatisfy({ $0 < 0x80 }) {
            for index in bytes.indices where bytes[index] >= 0x41 && bytes[index] <= 0x5A { bytes[index] += 0x20 }
            return bytes
        }
        return Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
    }

    /// The words of a query. A name matches when it contains every word.
    static func tokens(_ query: String) -> [[UInt8]] {
        query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    func search(_ tokens: [[UInt8]], limit: Int) -> Results {
        guard !tokens.isEmpty else { return Results(photos: [], total: 0, complete: isComplete, truncated: false) }
        var matches: [(name: String, path: String)] = []
        var total = 0
        let (complete, truncated): (Bool, Bool) = lock.withLock {
            folded.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                var start = 0
                for index in foldedEnds.indices {
                    let end = foldedEnds[index]
                    defer { start = end }
                    let length = end - start
                    let hit = tokens.allSatisfy { token in
                        token.count <= length && token.withUnsafeBufferPointer { memmem(base + start, length, $0.baseAddress, token.count) != nil }
                    }
                    guard hit else { continue }
                    total += 1
                    if matches.count < limit {
                        matches.append((names[index], folders[Int(folderOf[index])] + "/" + names[index]))
                    }
                }
            }
            return (finished, truncated)
        }
        matches.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order != .orderedSame ? order == .orderedAscending : $0.path < $1.path
        }
        return Results(
            photos: matches.map { URL(fileURLWithPath: $0.path, isDirectory: false) }, total: total,
            complete: complete, truncated: truncated
        )
    }

    private func walk() {
        defer { lock.withLock { finished = true } }
        var imageExtensions: [String: Bool] = [:]
        var packageExtensions: [String: Bool] = [:]
        let rootPath = root.path
        // The system volumes show the user's files a second time, and other disks are searched from their own folder.
        let skipped = ["/System/Volumes", "/Volumes", "/dev", "/Network"].filter { !(rootPath + "/").hasPrefix($0 + "/") }
        var pending = [rootPath == "/" ? "" : rootPath]
        var indexed = 0

        while let directory = pending.popLast() {
            if lock.withLock({ stopped }) { return }
            guard let stream = opendir(directory.isEmpty ? "/" : directory) else { continue }
            var found: [String] = []
            while let entry = readdir(stream) {
                let type = entry.pointee.d_type
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." || (!includeHidden && name.hasPrefix(".")) { continue }
                var kind = type
                if kind == DT_UNKNOWN {
                    var info = stat()
                    guard lstat(directory + "/" + name, &info) == 0 else { continue }
                    kind = (info.st_mode & S_IFMT) == S_IFDIR ? UInt8(DT_DIR) : (info.st_mode & S_IFMT) == S_IFREG ? UInt8(DT_REG) : UInt8(DT_LNK)
                }
                let suffix = name.lastIndex(of: ".").map { name[name.index(after: $0)...].lowercased() } ?? ""
                if kind == DT_DIR {
                    let path = directory + "/" + name
                    if skipped.contains(path) { continue }
                    // A package such as an app or a photo library is one item to the user, not a folder of pictures.
                    let isPackage = suffix.isEmpty ? false : packageExtensions[suffix] ?? {
                        let value = UTType(filenameExtension: suffix, conformingTo: .directory)?.conforms(to: .package) == true
                        packageExtensions[suffix] = value
                        return value
                    }()
                    if !isPackage { pending.append(path) }
                } else if kind == DT_REG, !suffix.isEmpty {
                    let isImage = imageExtensions[suffix] ?? {
                        let value = UTType(filenameExtension: suffix)?.conforms(to: .image) == true
                        imageExtensions[suffix] = value
                        return value
                    }()
                    if isImage { found.append(name) }
                }
            }
            closedir(stream)
            guard !found.isEmpty else { continue }
            let foldedNames = found.map(Self.fold)
            let full = lock.withLock { () -> Bool in
                let folder = Int32(folders.count)
                folders.append(directory)
                for (name, bytes) in zip(found, foldedNames) {
                    folded.append(contentsOf: bytes)
                    foldedEnds.append(folded.count)
                    names.append(name)
                    folderOf.append(folder)
                }
                indexed = names.count
                truncated = indexed >= Self.capacity
                return truncated
            }
            if full { return }
        }
    }
}
