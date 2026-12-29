import AppKit
import SwiftUI

/// What the window tells the user after a command on files.
enum PhotoNotice {
    case failure(String)
    case exported(URL)
    /// A step on several photos ended. The folder can be shown in Finder.
    case finished(String, folder: URL?)

    var title: String {
        switch self {
        case .failure: "Photo Action Failed"
        case .exported: "Copy Exported"
        case .finished: "Done"
        }
    }

    var message: String {
        switch self {
        case let .failure(message): message
        case let .exported(copy): copy.path
        case let .finished(message, _): message
        }
    }

    /// The file or folder that Show in Finder reveals.
    var revealed: URL? {
        switch self {
        case .failure: nil
        case let .exported(copy): copy
        case let .finished(_, folder): folder
        }
    }
}

/// What Resize or Export should write, as chosen in their sheets.
struct PhotoConversionRequest {
    enum Destination {
        /// One photo, saved under the name the user chose.
        case file(URL)
        /// Several photos, saved into this folder under their own names.
        case folder(URL)
        /// The result takes the place of each photo. The photo it replaces goes to the Trash.
        case replace
    }

    let photos: [URL]
    /// Nil keeps the format of each photo.
    var format: EditExportFormat?
    var quality = 0.9
    /// Nil keeps the size.
    var longEdge: Int?
    var keepsMetadata = true
    let destination: Destination
}

/// A change to files that can be taken back.
private enum FileChange {
    /// Photos moved or renamed.
    case moved([(from: URL, to: URL)])
    case trashed([Browser.TrashedFile])
    /// Files that did not exist before: copies, exports, or files put back from the Trash.
    case created([Made])
    /// Photos replaced by another version. The earlier version of each is in the Trash.
    case replaced([Replaced])

    /// A file a command made, and which file that was. Undo leaves the path alone if something else is there now.
    struct Made {
        let file: URL
        let identity: FileIdentity?

        init(_ file: URL) {
            self.file = file
            identity = FileIdentity(file)
        }
    }

    struct Replaced {
        let displaced: Browser.TrashedFile
        /// The file that stands in the photo's place since the swap.
        let current: FileIdentity?

        init(_ displaced: Browser.TrashedFile) {
            self.displaced = displaced
            current = FileIdentity(displaced.original)
        }
    }

    static func made(_ files: [URL]) -> FileChange { .created(files.map(Made.init)) }

    var isEmpty: Bool {
        switch self {
        case let .moved(pairs): pairs.isEmpty
        case let .trashed(files): files.isEmpty
        case let .replaced(files): files.isEmpty
        case let .created(files): files.isEmpty
        }
    }
}

/// The commands that change files: Trash, Move, Rename, Duplicate, Resize and Export, for one photo or a selection.
/// They run one after another, report progress, and register themselves with the window's Undo.
@MainActor @Observable
final class PhotoFileActions {
    struct Progress: Equatable {
        var title: String
        var done = 0
        var total: Int
    }

    /// Holds the change a step made, once the step has run. Undo and Redo hand it to each other.
    private final class Step {
        var change: FileChange?
    }

    @ObservationIgnored weak var browser: Browser?
    @ObservationIgnored weak var undoManager: UndoManager?
    private(set) var progress: Progress?
    private(set) var working = false
    var notice: PhotoNotice?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var stopRequested = false

    var isBusy: Bool { working }

    /// Ends a step on several photos after the photo it is working on.
    func stop() { stopRequested = true }

    // MARK: Commands

    func trash(_ photos: [URL]) {
        perform("Move to Trash") { actions, browser in
            let outcome = await browser.trash(photos)
            return (.trashed(outcome.done), outcome.failure)
        }
    }

    /// `expecting` is the one photo as the user confirmed it. A file that changed since then is not moved.
    func move(_ photos: [URL], to folder: URL, expecting: PhotoFileSelection? = nil) {
        perform(photos.count == 1 ? "Move" : "Move \(photos.count) Photos", progress: "Moving", total: photos.count) { actions, browser in
            await actions.relocate(
                photos.map { ($0, folder.appendingPathComponent($0.lastPathComponent, isDirectory: false)) },
                expecting: expecting, in: browser
            )
        }
    }

    func rename(_ photo: URL, to stem: String, expecting: PhotoFileSelection? = nil) {
        perform("Rename") { actions, browser in
            let suffix = photo.pathExtension.isEmpty ? "" : "." + photo.pathExtension
            let destination = photo.deletingLastPathComponent().appendingPathComponent(stem + suffix, isDirectory: false)
            return await actions.relocate([(photo, destination)], expecting: expecting, in: browser)
        }
    }

    /// Renames the photos to the base name followed by a running number, in the order given.
    func rename(_ photos: [URL], base: String, start: Int) {
        perform("Rename \(photos.count) Photos", progress: "Renaming", total: photos.count) { actions, browser in
            await actions.relocate(Self.numbered(photos, base: base, start: start), in: browser)
        }
    }

    /// The new place of each photo for a numbered rename. The numbers are padded to the same width.
    static func numbered(_ photos: [URL], base: String, start: Int) -> [(URL, URL)] {
        let width = String(start + photos.count - 1).count
        return photos.enumerated().map { offset, photo in
            let number = String(start + offset)
            let stem = base + " " + String(repeating: "0", count: max(0, width - number.count)) + number
            let suffix = photo.pathExtension.isEmpty ? "" : "." + photo.pathExtension
            return (photo, photo.deletingLastPathComponent().appendingPathComponent(stem + suffix, isDirectory: false))
        }
    }

    func duplicate(_ photos: [URL]) {
        perform(photos.count == 1 ? "Duplicate" : "Duplicate \(photos.count) Photos", progress: "Duplicating", total: photos.count) { actions, browser in
            var copies: [URL] = []
            var failure: String?
            for photo in photos {
                if actions.shouldStop { break }
                do {
                    let rating = browser.rating(of: photo)
                    let copy = try await EditEngine.shared.duplicate(photo)
                    if rating != .unrated { try? await browser.setRating(rating, for: copy) }
                    copies.append(copy)
                    // The copy of a Live Photo gets a copy of the video under the same new name.
                    let videoCopy = await Task.detached(priority: .userInitiated) { () -> URL? in
                        guard let video = LivePhoto.video(of: photo) else { return nil }
                        let twin = copy.deletingPathExtension().appendingPathExtension(video.pathExtension)
                        return (try? FileManager.default.copyItem(at: video, to: twin)) == nil ? nil : twin
                    }.value
                    if let videoCopy { copies.append(videoCopy) }
                } catch {
                    failure = failure ?? error.localizedDescription
                }
                actions.advance()
            }
            if let last = copies.last(where: { !$0.pathExtension.lowercased().hasPrefix("mov") }) { browser.didDuplicate(as: last) }
            return (.made(copies), failure)
        }
    }

    func convert(_ request: PhotoConversionRequest, name: String, progress: String) {
        let count = request.photos.count
        perform(count == 1 ? name : "\(name) \(count) Photos", progress: progress, total: count) { actions, browser in
            await actions.convert(request, in: browser)
        }
    }

    // MARK: Running and Undo

    private var shouldStop: Bool { stopRequested }

    private func advance() { progress?.done += 1 }

    private func perform(
        _ name: String, progress title: String? = nil, total: Int = 1,
        _ work: @escaping @MainActor (PhotoFileActions, Browser) async -> (FileChange, String?)
    ) {
        let step = Step()
        enqueue(progress: total > 1 ? title.map { Progress(title: $0, total: total) } : nil) { actions, browser in
            let (change, failure) = await work(actions, browser)
            if !change.isEmpty {
                step.change = change
                actions.register(name, undoing: step)
            }
            if let failure { actions.report(failure) }
        }
    }

    private func enqueue(progress: Progress? = nil, _ work: @escaping @MainActor (PhotoFileActions, Browser) async -> Void) {
        let previous = queue
        working = true
        queue = Task { [weak self] in
            await previous?.value
            guard let self, let browser = self.browser else { return }
            self.stopRequested = false
            self.progress = progress
            self.working = true
            await work(self, browser)
            self.progress = nil
            self.working = false
        }
    }

    private func report(_ failure: String) {
        // A notice that is already up, such as the result of an export, is not replaced by a later one.
        if notice == nil { notice = .failure(failure) }
    }

    /// Registers the step with Undo. Undo and Redo are told apart by the undo manager itself: whatever is
    /// registered while it undoes becomes Redo. The opposite step is registered at once and filled in when
    /// the files have actually changed, which is always before the user can ask for it.
    private func register(_ name: String, undoing step: Step) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { actions in
            let opposite = Step()
            actions.register(name, undoing: opposite)
            actions.enqueue { actions, browser in
                guard let change = step.change else { return }
                let (reverted, failure) = await actions.revert(change, in: browser)
                opposite.change = reverted.isEmpty ? nil : reverted
                if let failure {
                    actions.report(failure)
                    // The files are not where the remaining steps expect them.
                    actions.undoManager?.removeAllActions(withTarget: actions)
                }
            }
        }
        undoManager.setActionName(name)
    }

    private func revert(_ change: FileChange, in browser: Browser) async -> (FileChange, String?) {
        switch change {
        case let .moved(pairs):
            // The pairs already name every file the step moved, the video of a Live Photo included.
            return await relocate(pairs.reversed().map { ($0.to, $0.from) }, takingVideos: false, in: browser)
        case let .trashed(files):
            let outcome = await browser.restore(files)
            return (.made(outcome.done), outcome.failure)
        case let .created(files):
            // Only the files the step made go to the Trash. A path that holds another file by now is left alone.
            let unchanged = files.filter { $0.identity != nil && FileIdentity($0.file) == $0.identity }
            let outcome = await browser.trashFiles(unchanged.map(\.file))
            return (.trashed(outcome.done), outcome.failure ?? Self.changedNote(files.count - unchanged.count))
        case let .replaced(files):
            var swapped: [FileChange.Replaced] = []
            var failure: String?
            var changed = 0
            for file in files {
                guard file.current != nil, FileIdentity(file.displaced.original) == file.current else {
                    changed += 1
                    continue
                }
                do {
                    swapped.append(.init(try await browser.replace(file.displaced.original, with: file.displaced.trashed)))
                } catch {
                    failure = failure ?? error.localizedDescription
                }
            }
            browser.filesChanged(in: files.map { $0.displaced.original.deletingLastPathComponent() })
            return (.replaced(swapped), failure ?? Self.changedNote(changed))
        }
    }

    private static func changedNote(_ count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "One file has changed since then and was left as it is."
        default: "\(count) files have changed since then and were left as they are."
        }
    }

    private func relocate(
        _ moves: [(URL, URL)], expecting: PhotoFileSelection? = nil, takingVideos: Bool = true, in browser: Browser
    ) async -> (FileChange, String?) {
        var done: [(from: URL, to: URL)] = []
        var failure: String?
        await browser.batch {
            for (source, destination) in moves {
                if shouldStop { break }
                do {
                    let video = try await browser.relocate(
                        source, to: destination, expecting: moves.count == 1 ? expecting : nil, takingVideo: takingVideos
                    )
                    done.append((source, destination))
                    if let video { done.append(video) }
                } catch {
                    failure = failure ?? error.localizedDescription
                }
                advance()
            }
        }
        return (.moved(done), failure)
    }

    // MARK: Resize and Export

    private func convert(_ request: PhotoConversionRequest, in browser: Browser) async -> (FileChange, String?) {
        var created: [URL] = []
        var replaced: [FileChange.Replaced] = []
        var failure: String?
        var unchanged = 0
        for photo in request.photos {
            if shouldStop { break }
            defer { advance() }
            let metadata = await PhotoMetadata.read(photo)
            let source = EditExportFormat(contentType: metadata?.contentType)
            if let longEdge = request.longEdge, let size = metadata?.displayedSize, max(size.width, size.height) <= longEdge {
                // Resize only makes photos smaller.
                unchanged += 1
                continue
            }
            do {
                switch request.destination {
                case let .file(destination):
                    let conversion = PhotoConversion(
                        format: request.format ?? source ?? .jpeg, quality: request.quality,
                        longEdge: request.longEdge, keepsMetadata: request.keepsMetadata
                    )
                    created.append(try await EditEngine.shared.convert(photo, to: destination, conversion))
                case let .folder(folder):
                    let format = request.format ?? source ?? .jpeg
                    let conversion = PhotoConversion(
                        format: format, quality: request.quality, longEdge: request.longEdge, keepsMetadata: request.keepsMetadata
                    )
                    var stem = photo.deletingPathExtension().lastPathComponent
                    if let longEdge = request.longEdge, let size = metadata?.displayedSize {
                        let target = PhotoResizePlan(width: size.width, height: size.height).size(longEdge: longEdge)
                        stem += " \(target.width)x\(target.height)"
                    }
                    created.append(try await write(photo, conversion, as: stem, in: folder))
                case .replace:
                    guard let source else { throw EditEngineError.encodingFailed }
                    let conversion = PhotoConversion(
                        format: source, quality: request.quality, longEdge: request.longEdge, keepsMetadata: request.keepsMetadata
                    )
                    // Written next to the photo under a hidden name, then swapped with it.
                    let draft = photo.deletingLastPathComponent().appendingPathComponent(
                        ".\(UUID().uuidString).\(source.fileExtension)", isDirectory: false
                    )
                    try await EditEngine.shared.convert(photo, to: draft, conversion)
                    do {
                        replaced.append(.init(try await browser.replace(photo, with: draft)))
                    } catch {
                        try? FileManager.default.removeItem(at: draft)
                        throw error
                    }
                }
            } catch {
                failure = failure ?? "\(photo.lastPathComponent): \(error.localizedDescription)"
            }
        }
        // One copy saved next to its photo is selected in the grid, and that says where it went.
        var beside: URL?
        if case .file = request.destination, let copy = created.first, let photo = request.photos.first,
           copy.deletingLastPathComponent().standardizedFileURL == photo.deletingLastPathComponent().standardizedFileURL {
            beside = copy
        }
        browser.filesChanged(
            in: (created + replaced.map(\.displaced.original)).map { $0.deletingLastPathComponent() }, selecting: beside?.lastPathComponent
        )

        let skipped = unchanged == 0 ? "" : unchanged == 1 ? " 1 photo was already that small." : " \(unchanged) photos were already that small."
        if failure == nil {
            switch request.destination {
            case .file:
                if let copy = created.first {
                    // A copy saved in another folder is not in the grid, so the notice tells where it is.
                    if beside == nil { notice = .exported(copy) }
                } else if unchanged > 0 {
                    notice = .finished(skipped.trimmingCharacters(in: .whitespaces), folder: nil)
                }
            case let .folder(folder):
                notice = .finished("\(created.count) \(created.count == 1 ? "photo" : "photos") saved to “\(folder.lastPathComponent)”." + skipped, folder: folder)
            case .replace:
                if unchanged > 0 { notice = .finished("\(replaced.count) \(replaced.count == 1 ? "photo" : "photos") replaced." + skipped, folder: nil) }
            }
        }
        // One step holds either new files or replaced ones, since a request has one destination.
        return (replaced.isEmpty ? .made(created) : .replaced(replaced), failure)
    }

    /// Writes the photo into the folder under the stem, or under the stem with a number when that name is taken.
    private func write(_ photo: URL, _ conversion: PhotoConversion, as stem: String, in folder: URL) async throws -> URL {
        for number in 1...999 {
            let name = (number == 1 ? stem : "\(stem) \(number)") + "." + conversion.format.fileExtension
            do {
                return try await EditEngine.shared.convert(photo, to: folder.appendingPathComponent(name, isDirectory: false), conversion)
            } catch EditEngineError.destinationExists {
                continue
            }
        }
        throw EditEngineError.destinationExists
    }
}
