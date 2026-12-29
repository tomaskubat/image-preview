import Foundation

struct PhotoTrashError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The Trash of macOS, with the case where the system refuses a photo that iCloud Drive syncs.
/// A synced folder, such as the Desktop, keeps its Trash inside iCloud Drive. When the app may read the folder but not
/// iCloud Drive, macOS refuses the move with a permission error and asks nothing. Reading that Trash makes macOS ask.
/// The system call can keep refusing after the answer is yes, while a plain move into that Trash is allowed, so the
/// last step moves the file there itself. iCloud Drive notices the move and records where the file came from.
enum SystemTrash {
    static let cloudTrash = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Mobile Documents/.Trash", isDirectory: true)

    static func move(_ file: URL) throws -> URL {
        try move(
            file,
            trash: { file in
                var trashed: NSURL?
                try FileManager.default.trashItem(at: file, resultingItemURL: &trashed)
                guard let trashed = trashed as URL? else { throw PhotoTrashError(message: "The Trash did not say where the file went.") }
                return trashed
            },
            inCloudDrive: { FileManager.default.isUbiquitousItem(at: $0) },
            // The read blocks while macOS shows its question, so this runs off the main thread.
            requestCloudDrive: { (try? FileManager.default.contentsOfDirectory(atPath: cloudTrash.path)) != nil },
            moveToCloudTrash: { try place($0, in: cloudTrash) }
        )
    }

    static func move(
        _ file: URL,
        trash: (URL) throws -> URL,
        inCloudDrive: (URL) -> Bool,
        requestCloudDrive: () -> Bool,
        moveToCloudTrash: (URL) throws -> URL
    ) throws -> URL {
        do {
            return try trash(file)
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
            guard inCloudDrive(file) else { throw error }
            let advice = PhotoTrashError(message: "macOS did not let Image Preview move \u{201C}\(file.lastPathComponent)\u{201D} to the Trash. The photo is in a folder that iCloud Drive syncs, and such a folder keeps its Trash in iCloud Drive. Allow Image Preview to use iCloud Drive in System Settings > Privacy & Security > Files and Folders, then try again.")
            guard requestCloudDrive() else { throw advice }
            do {
                return try trash(file)
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {
                do { return try moveToCloudTrash(file) } catch { throw advice }
            }
        }
    }

    /// Moves a file into a folder under its own name, or under a numbered one when that name is taken. Nothing is replaced.
    static func place(_ file: URL, in folder: URL) throws -> URL {
        let base = file.deletingPathExtension().lastPathComponent
        let kind = file.pathExtension
        for attempt in 1...100 {
            let name = attempt == 1 ? file.lastPathComponent : kind.isEmpty ? "\(base) \(attempt)" : "\(base) \(attempt).\(kind)"
            let target = folder.appendingPathComponent(name)
            if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.appendingPathComponent(file.lastPathComponent).path])
    }
}
