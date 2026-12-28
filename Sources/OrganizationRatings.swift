import Foundation
import SQLite3

enum PhotoRating: Int, CaseIterable, Sendable {
    case unrated, one, two, three, four, five

    var title: String {
        switch self {
        case .unrated: "Unrated"
        case .one: "1 Star"
        default: "\(rawValue) Stars"
        }
    }
}

/// A rating kept on the photo file itself, in the extended attribute Spotlight reads as `kMDItemStarRating`.
/// The attribute is not part of the file's contents, and it follows the file when Finder moves or copies it.
enum RatingAttribute {
    static let name = "com.apple.metadata:kMDItemStarRating"

    /// The rating on the file, or nil when the file carries none.
    static func read(_ path: String) -> PhotoRating? {
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(path, name, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        guard length > 0,
              let value = try? PropertyListSerialization.propertyList(from: Data(buffer[..<length]), format: nil) as? NSNumber
        else { return nil }
        // The attribute is written by other programs and travels in archives, so any number can be in it.
        // Converting a value that is not finite or does not fit an Int would stop the app.
        let stars = value.doubleValue
        guard stars.isFinite, stars >= 0.5 else { return nil }
        return PhotoRating(rawValue: Int(min(stars, 5).rounded()))
    }

    /// Writes the rating, or removes the attribute for an unrated photo. False when the volume keeps no attributes
    /// or the file cannot be written.
    static func write(_ rating: PhotoRating, to path: String) -> Bool {
        if rating == .unrated {
            return removexattr(path, name, XATTR_NOFOLLOW) == 0 || errno == ENOATTR
        }
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: NSNumber(value: rating.rawValue), format: .binary, options: 0
        ) else { return false }
        return data.withUnsafeBytes { setxattr(path, name, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) == 0 }
    }
}

enum PhotoRatingFilter: Hashable, Sendable {
    case all
    case rating(PhotoRating)

    var title: String {
        switch self {
        case .all: "All Ratings"
        case let .rating(rating): rating.title
        }
    }

    func apply(to photos: [URL], ratings: FolderRatings) -> [URL] {
        guard case let .rating(rating) = self else { return photos }
        return photos.filter { ratings[$0] == rating }
    }
}

struct FolderRatings: Sendable {
    private var names: [String: PhotoRating]

    init(_ names: [String: PhotoRating] = [:]) { self.names = names }

    subscript(photo: URL) -> PhotoRating { names[photo.lastPathComponent] ?? .unrated }

    /// Takes over the ratings of a few files, so one changed star does not need the whole folder read again.
    mutating func merge(_ changes: [String: PhotoRating]) {
        for (name, rating) in changes { names[name] = rating == .unrated ? nil : rating }
    }
}

struct StoredPhotoRating {
    let rating: PhotoRating
    let fileIdentity: String
}

final class RatingsDatabase {
    private let handle: OpaquePointer

    init(url: URL?) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_PRIVATECACHE
        guard sqlite3_open_v2(url?.path ?? ":memory:", &database, flags, nil) == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw PhotoOrganizationError.ratingStorage
        }
        handle = database
        sqlite3_busy_timeout(database, 1_000)
        try execute("""
            CREATE TABLE IF NOT EXISTS ratings (
                folder TEXT NOT NULL,
                name TEXT NOT NULL,
                stars INTEGER NOT NULL CHECK (stars BETWEEN 1 AND 5),
                file_identity TEXT NOT NULL,
                PRIMARY KEY (folder, name)
            ) WITHOUT ROWID
            """)
    }

    deinit { sqlite3_close(handle) }

    func ratings(in folder: String) throws -> [String: StoredPhotoRating] {
        try query("SELECT name, stars, file_identity FROM ratings WHERE folder = ?", folder) { statement in
            var names: [String: StoredPhotoRating] = [:]
            while try nextRow(statement) {
                try Task.checkCancellation()
                if let name = sqlite3_column_text(statement, 0),
                   let rating = readRating(statement, ratingColumn: 1) {
                    names[String(cString: name)] = rating
                }
            }
            return names
        }
    }

    func rating(in folder: String, name: String) throws -> StoredPhotoRating? {
        try query("SELECT stars, file_identity FROM ratings WHERE folder = ? AND name = ?", folder, name) { statement in
            guard try nextRow(statement) else { return nil }
            return readRating(statement, ratingColumn: 0)
        }
    }

    func set(_ rating: PhotoRating, in folder: String, name: String, fileIdentity: String) throws {
        if rating == .unrated {
            try query("DELETE FROM ratings WHERE folder = ? AND name = ?", folder, name) { statement in
                _ = try nextRow(statement)
            }
        } else {
            try query("""
                INSERT INTO ratings (folder, name, file_identity, stars) VALUES (?, ?, ?, ?)
                ON CONFLICT(folder, name) DO UPDATE SET stars = excluded.stars, file_identity = excluded.file_identity
                """, folder, name, fileIdentity) { statement in
                guard sqlite3_bind_int(statement, 4, Int32(rating.rawValue)) == SQLITE_OK else {
                    throw PhotoOrganizationError.ratingStorage
                }
                _ = try nextRow(statement)
            }
        }
    }

    func begin() throws { try execute("BEGIN IMMEDIATE") }
    func commit() throws { try execute("COMMIT") }
    func rollback() { try? execute("ROLLBACK") }

    private func readRating(_ statement: OpaquePointer, ratingColumn: Int32) -> StoredPhotoRating? {
        guard let rating = PhotoRating(rawValue: Int(sqlite3_column_int(statement, ratingColumn))),
              let identity = sqlite3_column_text(statement, ratingColumn + 1) else { return nil }
        return StoredPhotoRating(rating: rating, fileIdentity: String(cString: identity))
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw PhotoOrganizationError.ratingStorage }
    }

    private func query<Value>(
        _ sql: String, _ arguments: String..., body: (OpaquePointer) throws -> Value
    ) throws -> Value {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw PhotoOrganizationError.ratingStorage
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            // Finder and file URLs can spell the same Unicode filename with different scalars.
            let key = argument.precomposedStringWithCanonicalMapping
            guard sqlite3_bind_text(statement, Int32(index + 1), key, -1, transient) == SQLITE_OK else {
                throw PhotoOrganizationError.ratingStorage
            }
        }
        return try body(statement)
    }

    private func nextRow(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: true
        case SQLITE_DONE: false
        default: throw PhotoOrganizationError.ratingStorage
        }
    }
}
