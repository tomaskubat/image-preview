import Foundation
import ImageIO

/// What the grid is ordered by. Photos that are equal in it stay in name order.
enum PhotoSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case name, dateTaken, dateModified, size, kind

    var id: Self { self }

    var title: String {
        switch self {
        case .name: "Name"
        case .dateTaken: "Date Taken"
        case .dateModified: "Date Modified"
        case .size: "Size"
        case .kind: "Kind"
        }
    }

    /// The two directions, named for what comes first.
    var directions: (ascending: String, descending: String) {
        switch self {
        case .name, .kind: ("A to Z", "Z to A")
        case .dateTaken, .dateModified: ("Oldest First", "Newest First")
        case .size: ("Smallest First", "Largest First")
        }
    }
}

enum PhotoOrdering {
    private final class TakenDate {
        let modified: Date?
        let key: String

        init(modified: Date?, key: String) {
            self.modified = modified
            self.key = key
        }
    }

    /// Dates read from photo files, kept while the file is unchanged. Reading one opens the file.
    private static let takenDates: NSCache<NSString, TakenDate> = {
        let cache = NSCache<NSString, TakenDate>()
        cache.countLimit = 100_000
        return cache
    }()

    private static let fallbackFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    /// Orders photos that are listed by name. It reads the files, so it runs off the main thread.
    /// Returns nil when cancelled.
    static func order(_ photos: [URL], by sort: PhotoSort, isCancelled: () -> Bool = { false }) -> [URL]? {
        switch sort {
        case .name:
            return photos
        case .kind:
            return sorted(photos, keys: photos.map { $0.pathExtension.lowercased() })
        case .size:
            let keys = photos.map { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
            return isCancelled() ? nil : sorted(photos, keys: keys)
        case .dateModified:
            let keys = photos.map { modified($0) ?? .distantPast }
            return isCancelled() ? nil : sorted(photos, keys: keys)
        case .dateTaken:
            var keys = [String](repeating: "", count: photos.count)
            let stopped = Stopped()
            keys.withUnsafeMutableBufferPointer { buffer in
                // Each worker writes its own slots.
                nonisolated(unsafe) let slots = buffer
                DispatchQueue.concurrentPerform(iterations: photos.count) { index in
                    if stopped.value { return }
                    if index % 64 == 0, isCancelled() {
                        stopped.set()
                        return
                    }
                    slots[index] = takenDate(photos[index])
                }
            }
            return stopped.value ? nil : sorted(photos, keys: keys)
        }
    }

    private final class Stopped: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false

        var value: Bool { lock.withLock { stopped } }
        func set() { lock.withLock { stopped = true } }
    }

    private static func sorted<Key: Comparable>(_ photos: [URL], keys: [Key]) -> [URL] {
        // The index breaks ties, so equal photos keep the name order they arrived in.
        photos.indices.sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }.map { photos[$0] }
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// When the photo was taken, as EXIF writes it: "2024:07:14 08:32:20". These strings sort by time.
    /// A photo without the tag takes the date its file was created.
    private static func takenDate(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        if isPlaceholder(url) {
            // The tag is inside the file, and reading a photo that is kept online would download it. Its creation
            // date stands in. It is not remembered, so the tag is read once the file is here.
            return (values?.creationDate ?? values?.contentModificationDate).map(fallbackFormat.string(from:)) ?? ""
        }
        if let known = takenDates.object(forKey: url.path as NSString), known.modified == values?.contentModificationDate {
            return known.key
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let properties = CGImageSourceCreateWithURL(url as CFURL, options).flatMap {
            CGImageSourceCopyPropertiesAtIndex($0, 0, options) as? [CFString: Any]
        }
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let taken = exif?[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
        let key = taken.flatMap { $0.count >= 19 ? $0 : nil }
            ?? (values?.creationDate ?? values?.contentModificationDate).map(fallbackFormat.string(from:)) ?? ""
        takenDates.setObject(TakenDate(modified: values?.contentModificationDate, key: key), forKey: url.path as NSString)
        return key
    }
}
