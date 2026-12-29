import AVFoundation
import ImageIO
import SwiftUI

/// A Live Photo saved as files: a HEIC or JPEG still and a QuickTime video with the same name in the same folder.
/// This is how Photos exports an unmodified original and how Image Capture imports from an iPhone.
enum LivePhoto {
    static let stillExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg"]

    /// Whether the name alone allows a Live Photo, which is cheap to ask before touching the disk.
    static func mayBeLive(_ photo: URL) -> Bool { stillExtensions.contains(photo.pathExtension.lowercased()) }

    /// The video that belongs to the photo, or nil. A video with the same name is not enough: the still must
    /// carry the identifier the camera writes into both halves. A holiday clip named like a photo is left alone.
    static func video(of photo: URL) -> URL? {
        guard mayBeLive(photo) else { return nil }
        let base = photo.deletingPathExtension()
        for suffix in ["MOV", "mov"] {
            guard let name = storedName(of: base.appendingPathExtension(suffix)) else { continue }
            guard hasPairIdentifier(photo) else { return nil }
            return photo.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
        }
        return nil
    }

    /// The name of a regular file as the disk stores it. A volume that ignores case finds `IMG.MOV` for `IMG.mov`,
    /// and the stored spelling is the one to keep when the file is renamed.
    private static func storedName(of file: URL) -> String? {
        let descriptor = open(file.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(descriptor, F_GETPATH, &path) == 0 else { return file.lastPathComponent }
        // A file with several hard links can be reported under another of its names. Only another spelling
        // of the name that was asked for is taken.
        let stored = URL(fileURLWithPath: String(cString: path), isDirectory: false).lastPathComponent
        return stored.compare(file.lastPathComponent, options: .caseInsensitive) == .orderedSame ? stored : file.lastPathComponent
    }

    /// The Apple maker note holds the pair's identifier under the key 17.
    private static func hasPairIdentifier(_ photo: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              let identifier = maker["17"] as? String
        else { return false }
        return !identifier.isEmpty
    }
}

/// Remembers which photos of the grid are Live Photos, so a badge is not looked up again on every scroll.
final class LivePhotoBadges: @unchecked Sendable {
    static let shared = LivePhotoBadges()
    private let cache = NSCache<NSString, NSNumber>()

    init() { cache.countLimit = 50_000 }

    /// What is known without asking the disk.
    func known(_ photo: URL) -> Bool? { cache.object(forKey: photo.path as NSString)?.boolValue }

    func isLive(_ photo: URL) async -> Bool {
        if let known = known(photo) { return known }
        // The mark of a Live Photo is inside the still. A still that is kept online is not downloaded for a badge,
        // and the answer is asked again once the file is here.
        let live = await Task.detached(priority: .utility) { () -> Bool? in
            isPlaceholder(photo) ? nil : LivePhoto.video(of: photo) != nil
        }.value
        guard let live else { return false }
        cache.setObject(NSNumber(value: live), forKey: photo.path as NSString)
        return live
    }

    /// Files changed, so every answer is asked again.
    func forget() { cache.removeAllObjects() }
}

/// The mark on a thumbnail of a Live Photo.
struct LivePhotoBadge: View {
    let photo: URL
    let revision: Int
    @State private var live = false

    var body: some View {
        Image(systemName: "livephoto")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 1.5)
            .opacity(live ? 1 : 0)
            .accessibilityHidden(!live)
            .accessibilityLabel("Live Photo")
            .task(id: "\(photo.path) \(revision)") {
                live = LivePhotoBadges.shared.known(photo) ?? false
                let answer = await LivePhotoBadges.shared.isLive(photo)
                if !Task.isCancelled { live = answer }
            }
    }
}

/// The button of the viewer that plays the video of a Live Photo. It is absent for other photos.
struct LivePhotoButton: View {
    let photo: URL
    let isPlaying: Bool
    let toggle: (URL) -> Void
    @State private var video: URL?

    var body: some View {
        HStack(spacing: 0) {
            if let video {
                Button { toggle(video) } label: {
                    Label(isPlaying ? "Stop Live Photo" : "Play Live Photo", systemImage: isPlaying ? "stop.circle" : "livephoto.play")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(isPlaying ? "Stop the video of this Live Photo" : "Play the video of this Live Photo")
            }
        }
        .task(id: photo) {
            video = nil
            let found = await Task.detached(priority: .userInitiated) { LivePhoto.video(of: photo) }.value
            if !Task.isCancelled { video = found }
        }
    }
}

/// Plays a video once, fitted to the space of the photo, and reports its end.
struct LivePhotoPlayer: NSViewRepresentable {
    let video: URL
    let finished: () -> Void

    final class PlayerView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            playerLayer.videoGravity = .resizeAspect
            layer = playerLayer
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    }

    final class Coordinator {
        var player: AVPlayer?
        var observer: NSObjectProtocol?

        func stop() {
            player?.pause()
            player = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        deinit { stop() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        let player = AVPlayer(url: video)
        view.playerLayer.player = player
        context.coordinator.player = player
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [finished] _ in
            MainActor.assumeIsolated { finished() }
        }
        player.play()
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {}

    static func dismantleNSView(_ view: PlayerView, coordinator: Coordinator) {
        coordinator.stop()
        view.playerLayer.player = nil
    }
}
