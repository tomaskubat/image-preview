import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ViewerSession {
    private(set) var photos: [URL]
    private(set) var index: Int
    private var multipleSelection: Set<URL>
    let isExternal: Bool

    init?(orderedPhotos: [URL], selection: Set<URL>, opening: URL) {
        let selectedPhotos = selection.count > 1 && selection.contains(opening)
            ? orderedPhotos.filter { selection.contains($0) }
            : []
        let series = selectedPhotos.count > 1 ? selectedPhotos : orderedPhotos
        guard let index = series.firstIndex(of: opening) else { return nil }
        photos = series
        self.index = index
        multipleSelection = Set(selectedPhotos.count > 1 ? selectedPhotos : [])
        isExternal = false
    }

    init?(openedPhotos: [URL]) {
        guard !openedPhotos.isEmpty else { return nil }
        var seen: Set<URL> = []
        photos = openedPhotos.filter { seen.insert($0).inserted }
        index = 0
        multipleSelection = seen.count > 1 ? seen : []
        isExternal = true
    }

    var current: URL { photos[index] }
    var canMoveBack: Bool { index > 0 }
    var canMoveForward: Bool { index < photos.count - 1 }
    var returningSelection: Set<URL> { multipleSelection.isEmpty ? [current] : multipleSelection }

    var neighbors: [URL] {
        var result: [URL] = []
        if canMoveForward { result.append(photos[index + 1]) }
        if canMoveBack { result.append(photos[index - 1]) }
        return result
    }

    mutating func move(by offset: Int) {
        let (destination, overflow) = index.addingReportingOverflow(offset)
        if !overflow, photos.indices.contains(destination) { index = destination }
    }

    mutating func relocate(_ source: URL, to destination: URL) {
        guard let position = photos.firstIndex(of: source) else { return }
        photos[position] = destination
        if multipleSelection.remove(source) != nil { multipleSelection.insert(destination) }
    }
}

enum ViewerImageRequest: Sendable {
    case display(maxPixels: Int)
    case prefetch(maxPixels: Int)
    case original
}

struct PhotoViewer<OrganizationControls: View>: View {
    let session: ViewerSession
    let revision: Int
    let move: (Int) -> Void
    let close: () -> Void
    let organizationControls: OrganizationControls
    /// The video of a Live Photo to play over the photo, and what to call when it ends.
    var liveVideo: URL? = nil
    var liveFinished: () -> Void = {}
    /// A fit-to-window frame that memory already holds, read without waiting.
    var remembered: (URL, Int) -> CGImage? = { _, _ in nil }
    let load: @Sendable (URL, ViewerImageRequest) async -> CGImage?

    @Environment(\.displayScale) private var displayScale
    @State private var windowAccess = ViewerWindowAccess()
    @State private var zoom: ViewerZoom = .fit
    @State private var pinchStart: CGFloat?
    @State private var viewportSize = CGSize.zero
    @State private var display: Frame?
    @State private var original: Frame?
    @State private var waitedLong = false

    // At most about 25 MiB per square fit frame. This leaves room for both neighbors.
    private static var fitLimit: Int { 2_560 }

    var body: some View {
        let request = FrameID(url: session.current, revision: revision)
        let neighbors = session.neighbors
        let displayedFrame = display?.id == request ? display : nil
        let originalImage = zoom.needsOriginal && original?.id == request ? original?.image : nil
        // Until the frame of a new photo arrives, draw the one memory already holds, or keep the previous photo
        // for a moment. A spinner between two photos would flash on every arrow key. A zoomed photo is not kept,
        // because it would jump to another size under the new photo's name.
        let waiting = displayedFrame == nil
        let standIn = waiting
            ? remembered(request.url, Self.fitLimit) ?? (zoom == .fit && !waitedLong ? display?.image : nil)
            : nil
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let viewport = geometry.size
                if let image = originalImage ?? displayedFrame?.image ?? standIn {
                    canvas(image, viewport: viewport, isOriginal: originalImage != nil)
                        .onTapGesture(count: 2, perform: close)
                } else if displayedFrame != nil {
                    ContentUnavailableView(
                        "Photo Could Not Be Opened", systemImage: "photo.badge.exclamationmark",
                        description: Text("The photo may have moved or been deleted, or its format could not be read.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("Loading Photo")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onGeometryChange(for: CGSize.self, of: \.size) { viewportSize = $0 }
            .overlay {
                // The video draws over the fitted photo, which stays visible until the first frame is ready.
                if let liveVideo {
                    LivePhotoPlayer(video: liveVideo, finished: liveFinished)
                        .id(liveVideo)
                        .onTapGesture(perform: liveFinished)
                }
            }
            .onChange(of: liveVideo) { _, video in
                if video != nil { zoom = .fit }
            }
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor))
            Divider()
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    Text(session.current.lastPathComponent).lineLimit(1)
                    Text("\(session.index + 1) of \(session.photos.count)").monospacedDigit().fixedSize()
                }
                .frame(maxWidth: .infinity)
                organizationControls
            }
            .padding(.horizontal, 12)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 29)
            .background(.bar)
        }
        .background {
            ViewerWindowBridge(access: windowAccess, handleKey: handleKey)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                control("Back to Folder", symbol: "chevron.left", action: close)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                control("Previous Photo", symbol: "chevron.left") { move(-1) }
                    .disabled(!session.canMoveBack)
                control("Next Photo", symbol: "chevron.right") { move(1) }
                    .disabled(!session.canMoveForward)
                control("Fit to Window", symbol: "arrow.down.right.and.arrow.up.left") { zoom = .fit }
                    .disabled(zoom == .fit)
                control("Actual Size", symbol: "1.magnifyingglass") { zoom = .actual }
                    .disabled(zoom == .actual)
                control("Zoom Out", symbol: "minus.magnifyingglass") {
                    changeZoom(by: 1 / 1.25, original: originalImage, display: displayedFrame?.image)
                }
                .disabled(displayedFrame?.image == nil)
                control("Zoom In", symbol: "plus.magnifyingglass") {
                    changeZoom(by: 1.25, original: originalImage, display: displayedFrame?.image)
                }
                .disabled(displayedFrame?.image == nil)
            }
        }
        .task(id: request, priority: .userInitiated) {
            let image = await load(request.url, .display(maxPixels: Self.fitLimit))
            guard !Task.isCancelled else { return }
            display = Frame(id: request, image: image)
        }
        .task(id: waiting) {
            // Counted from the moment the shown frame stopped matching, not per photo. Holding an arrow key
            // through photos that are not in memory shows the spinner after this time as well.
            waitedLong = false
            guard waiting else { return }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { waitedLong = true }
        }
        .task(id: displayedFrame?.id, priority: .utility) {
            // Wait for navigation to settle before decoding offscreen photos.
            guard displayedFrame != nil, !neighbors.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(90))
            for neighbor in neighbors {
                guard !Task.isCancelled else { return }
                _ = await load(neighbor, .prefetch(maxPixels: Self.fitLimit))
            }
        }
        .task(id: zoom.needsOriginal ? request : nil, priority: .userInitiated) {
            guard zoom.needsOriginal else {
                original = nil
                return
            }
            guard original?.id != request else { return }
            original = nil
            let image = await load(request.url, .original)
            guard !Task.isCancelled else { return }
            original = Frame(id: request, image: image)
        }
    }

    private func canvas(_ image: CGImage, viewport: CGSize, isOriginal: Bool) -> some View {
        let factor = zoom.relativeFactor(image: image, viewport: viewport, displayScale: displayScale, isOriginal: isOriginal)
        return ViewerCanvas(image: image, name: session.current.lastPathComponent, viewport: viewport, factor: factor)
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let start = pinchStart ?? factor
                    pinchStart = start
                    zoom = .relative(ViewerZoom.boundedFactor(from: start, multiplier: value.magnification))
                }
                .onEnded { _ in pinchStart = nil })
            .id(session.current)
    }

    private func changeZoom(by multiplier: CGFloat, original: CGImage?, display: CGImage?) {
        guard let image = original ?? display else { return }
        let current = zoom.relativeFactor(image: image, viewport: viewportSize, displayScale: displayScale, isOriginal: original != nil)
        let next = ViewerZoom.boundedFactor(from: current, multiplier: multiplier)
        if next != current { zoom = .relative(next) }
    }

    private func control(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .help(title)
            .accessibilityLabel(title)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch Int(event.keyCode) {
        case kVK_LeftArrow: move(-1)
        case kVK_RightArrow: move(1)
        case kVK_Escape:
            if !event.isARepeat, !windowAccess.leaveFullScreen() { close() }
        case kVK_Space:
            // Space opens the viewer from the grid and returns to it. A held key does not flip back and forth.
            if !event.isARepeat { close() }
        default: return false
        }
        return true
    }

    private struct FrameID: Equatable {
        let url: URL
        let revision: Int
    }

    private struct Frame {
        let id: FrameID
        let image: CGImage?
    }
}

private enum ViewerZoom: Equatable {
    case fit
    case actual
    case relative(CGFloat)

    static func boundedFactor(from current: CGFloat, multiplier: CGFloat) -> CGFloat {
        let lower = min(0.125, current)
        let upper = max(16, current)
        return min(upper, max(lower, current * multiplier))
    }

    var needsOriginal: Bool {
        switch self {
        case .fit: false
        case .actual: true
        case .relative(let factor): factor > 1
        }
    }

    func relativeFactor(image: CGImage, viewport: CGSize, displayScale: CGFloat, isOriginal: Bool) -> CGFloat {
        switch self {
        case .fit: return 1
        case .relative(let factor): return factor
        case .actual:
            guard isOriginal, viewport.width > 0, viewport.height > 0 else { return 1 }
            let originalFit = min(viewport.width / CGFloat(image.width), viewport.height / CGFloat(image.height))
            return 1 / (originalFit * displayScale)
        }
    }
}

private struct ViewerCanvas: View {
    let image: CGImage
    let name: String
    let viewport: CGSize
    let factor: CGFloat

    @State private var position = ScrollPosition()
    @State private var contentOffset = CGPoint.zero
    @State private var dragStart: CGPoint?

    var body: some View {
        let fit = min(viewport.width / CGFloat(image.width), viewport.height / CGFloat(image.height))
        let width = CGFloat(image.width) * fit * factor
        let height = CGFloat(image.height) * fit * factor
        let canPan = width > viewport.width || height > viewport.height
        ScrollView([.horizontal, .vertical]) {
            Image(image, scale: 1, label: Text(name))
                .resizable()
                .frame(width: width, height: height)
                .frame(width: max(width, viewport.width), height: max(height, viewport.height))
        }
        .defaultScrollAnchor(.center, for: .initialOffset)
        .defaultScrollAnchor(.center, for: .sizeChanges)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGPoint.self, of: \.contentOffset) { _, value in contentOffset = value }
        .simultaneousGesture(DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard canPan else { return }
                let start = dragStart ?? contentOffset
                dragStart = start
                position.scrollTo(point: CGPoint(
                    x: min(max(0, width - viewport.width), max(0, start.x - value.translation.width)),
                    y: min(max(0, height - viewport.height), max(0, start.y - value.translation.height))
                ))
            }
            .onEnded { _ in dragStart = nil })
    }
}

@MainActor
private final class ViewerWindowAccess {
    weak var window: NSWindow?

    func leaveFullScreen() -> Bool {
        guard let window, window.styleMask.contains(.fullScreen) else { return false }
        window.toggleFullScreen(nil)
        return true
    }
}

private struct ViewerWindowBridge: NSViewRepresentable {
    let access: ViewerWindowAccess
    let handleKey: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView(access: access) }
    func updateNSView(_ view: MonitorView, context: Context) { view.handleKey = handleKey }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stopMonitoring() }

    final class MonitorView: NSView {
        var handleKey: (NSEvent) -> Bool = { _ in false }
        private let access: ViewerWindowAccess
        private var monitor: Any?

        init(access: ViewerWindowAccess) {
            self.access = access
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            access.window = window
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, NSApp.isActive, NSApp.keyWindow === window,
                      event.window == nil || event.window === window,
                      NSApp.modalWindow == nil, window.attachedSheet == nil, window.sheetParent == nil,
                      !(window.firstResponder is NSTextView) else { return event }
                return self.handleKey(event) ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            access.window = nil
        }
    }
}
