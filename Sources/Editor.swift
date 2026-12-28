import AppKit
import SwiftUI

@MainActor
struct PhotoEditor: View {
    let url: URL
    let onExport: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source: EditPreviewSource?
    @State private var original: CGImage?
    @State private var rendered: RenderedEdit?
    @State private var recipe = EditRecipe.original
    @State private var undoHistory: [EditRecipe] = []
    @State private var redoHistory: [EditRecipe] = []
    @State private var sliderStart: EditRecipe?
    @State private var comparison = Comparison.after
    @State private var crop: CropSelection?
    @State private var loadError: String?
    @State private var renderError: String?
    @State private var exportError: String?
    @State private var loadAttempt = 0
    @State private var renderAttempt = 0
    @State private var format = EditExportFormat.jpeg
    @State private var choosingDestination = false
    @State private var exportTask: Task<Void, Never>?
    @State private var cancellingExport = false
    @State private var confirmingDiscard = false

    private let engine = EditEngine.shared

    init(url: URL, onExport: @escaping (URL) -> Void) {
        self.url = url
        self.onExport = onExport
    }

    private enum Comparison: Hashable { case before, after }

    private struct RenderedEdit {
        let recipe: EditRecipe
        let image: CGImage
    }

    private struct RenderRequest: Equatable {
        let ready: Bool
        let recipe: EditRecipe
        let attempt: Int
    }

    private var busy: Bool { choosingDestination || exportTask != nil }
    private var hasChanges: Bool { recipe != .original || crop?.hasChanges == true }
    private var canEdit: Bool { source != nil && !busy }
    private var previewReady: Bool { previewRecipe == .original ? original != nil : rendered?.recipe == previewRecipe }
    private var canExport: Bool { canEdit && crop == nil && previewReady && loadError == nil && renderError == nil }

    private var previewRecipe: EditRecipe {
        var preview = recipe
        if crop != nil { preview.crop = nil }
        return preview
    }

    var body: some View {
        let request = RenderRequest(ready: source != nil, recipe: previewRecipe, attempt: renderAttempt)
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                Divider()
                tools
                    .frame(width: 254)
                    .background(.regularMaterial)
            }
            Divider()
            footer
        }
        .frame(minWidth: 680, idealWidth: 960, minHeight: 448, idealHeight: 620)
        .interactiveDismissDisabled(hasChanges || busy)
        .task(id: loadAttempt) { await loadPreview() }
        .task(id: request) { await updatePreview(request.recipe) }
        .onDisappear { exportTask?.cancel() }
        .confirmationDialog("Discard your edits?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Edits", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Couldn’t Export Copy", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) {
            Button("OK") { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit Photo").font(.headline)
                Text(url.lastPathComponent)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Picker("Compare Preview", selection: $comparison) {
                Text("Before").tag(Comparison.before)
                Text("After").tag(Comparison.after)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 146)
            .disabled(!canEdit || crop != nil)
            .accessibilityIdentifier("editor.compare")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    @ViewBuilder private var preview: some View {
        if let message = loadError ?? (comparison == .after ? renderError : nil) {
            ContentUnavailableView {
                Label("Preview Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    if loadError != nil { loadAttempt += 1 }
                    else { renderAttempt += 1 }
                }
            }
        } else if let image = comparison == .before || previewRecipe == .original ? original : rendered?.image ?? original {
            EditorImage(
                image: image,
                label: comparison == .before ? "Original Preview" : "Edited Preview",
                whiteMatte: comparison == .after && format == .jpeg,
                crop: previewReady ? crop?.rect : nil,
                updateCrop: { if canEdit { crop?.rect = $0 } }
            )
            .padding(14)
            .overlay(alignment: .topTrailing) {
                if comparison == .after && !previewReady {
                    ProgressView("Updating Preview…")
                        .controlSize(.small)
                        .padding(8)
                        .background(.regularMaterial, in: .rect(cornerRadius: 6))
                        .padding(14)
                        .allowsHitTesting(false)
                }
            }
        } else {
            ProgressView("Loading Photo")
        }
    }

    private var tools: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let crop {
                    cropTools(crop)
                } else {
                    transformTools
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Adjustments").font(.headline)
                        adjustment("Exposure", value: \.exposure, range: EditRecipe.exposureRange, suffix: " EV")
                        adjustment("Contrast", value: \.contrast, range: EditRecipe.contrastRange)
                        adjustment("Saturation", value: \.saturation, range: EditRecipe.saturationRange)
                    }
                    Divider()
                    historyTools
                }
            }
            .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(!canEdit)
    }

    private var transformTools: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transform").font(.headline)
            HStack(spacing: 8) {
                Button { rotate(-1) } label: { Image(systemName: "rotate.left") }
                    .accessibilityLabel("Rotate Left")
                    .help("Rotate Left")
                    .accessibilityIdentifier("editor.rotateLeft")
                Button { rotate(1) } label: { Image(systemName: "rotate.right") }
                    .accessibilityLabel("Rotate Right")
                    .help("Rotate Right")
                    .accessibilityIdentifier("editor.rotateRight")
                Button {
                    comparison = .after
                    crop = CropSelection(existing: recipe.displayCrop)
                } label: { Label("Crop", systemImage: "crop") }
                .accessibilityIdentifier("editor.crop")
            }
        }
    }

    private func cropTools(_ selection: CropSelection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Crop").font(.headline)
            Text("Drag across the photo to select an area.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(CropSelection.Edge.allCases, id: \.self) { edge in
                Slider(value: Binding(
                    get: { crop?.coordinate(for: edge) ?? 0 },
                    set: { crop?.set($0, for: edge) }
                ), in: 0...1) { Text(edge.rawValue) }
                .accessibilityLabel(edge.rawValue)
                .accessibilityValue(selection.coordinate(for: edge).formatted(.percent.precision(.fractionLength(0))))
            }
            Button("Reset Crop") { crop?.rect = CropSelection.full }
                .disabled(selection.rect == CropSelection.full)
            HStack {
                Button("Cancel Crop") { crop = nil }
                Spacer()
                Button("Apply Crop") {
                    guard let crop else { return }
                    var updated = recipe
                    updated.displayCrop = crop.rect == CropSelection.full ? nil : crop.rect
                    self.crop = nil
                    commit(updated)
                }
                .accessibilityIdentifier("editor.applyCrop")
            }
        }
    }

    private func adjustment(_ name: String, value path: WritableKeyPath<EditRecipe, Float>,
                            range: ClosedRange<Float>, suffix: String = "") -> some View {
        let value = recipe[keyPath: path]
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text(value.formatted(.number.precision(.fractionLength(2))) + suffix)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { recipe[keyPath: path] },
                set: { newValue in
                    var updated = recipe
                    updated[keyPath: path] = newValue
                    if sliderStart == nil { commit(updated) }
                    else {
                        recipe = updated
                        comparison = .after
                    }
                }
            ), in: range, step: 0.01, onEditingChanged: adjustmentTracking)
            .accessibilityLabel(name)
            .accessibilityIdentifier("editor.\(name.lowercased())")
        }
    }

    private var historyTools: some View {
        HStack(spacing: 8) {
            Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .help("Undo")
                .accessibilityLabel("Undo")
                .accessibilityIdentifier("editor.undo")
                .keyboardShortcut("z", modifiers: .command)
                .disabled(undoHistory.isEmpty || sliderStart != nil)
            Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .help("Redo")
                .accessibilityLabel("Redo")
                .accessibilityIdentifier("editor.redo")
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(redoHistory.isEmpty || sliderStart != nil)
            Spacer(minLength: 3)
            Button("Reset All") { commit(.original) }
                .accessibilityIdentifier("editor.reset")
                .disabled(recipe == .original || sliderStart != nil)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(busy)
                .accessibilityIdentifier("editor.cancel")
            Spacer()
            if exportTask != nil {
                ProgressView().controlSize(.small)
                Text(cancellingExport ? "Canceling Export…" : "Exporting Copy…")
                Button("Cancel Export") {
                    cancellingExport = true
                    exportTask?.cancel()
                }
                .disabled(cancellingExport)
            } else {
                Picker("Format", selection: $format) {
                    Text("JPEG").tag(EditExportFormat.jpeg)
                    Text("PNG").tag(EditExportFormat.png)
                }
                .fixedSize()
                .disabled(!canEdit || crop != nil)
                .help(format == .jpeg ? "JPEG replaces transparency with white." : "PNG preserves transparency.")
                .accessibilityIdentifier("editor.exportFormat")
                Button("Export Copy…", action: chooseExportLocation)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canExport)
                    .accessibilityIdentifier("editor.exportCopy")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func loadPreview() async {
        loadError = nil
        do {
            let loaded = try await engine.makePreviewSource(from: url, maxPixelSize: 1_600)
            let unedited = try await engine.preview(loaded, applying: .original)
            try Task.checkCancellation()
            original = unedited
            source = loaded
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    private func updatePreview(_ request: EditRecipe) async {
        renderError = nil
        guard let source, request != .original, rendered?.recipe != request else { return }
        // Coalesce rapid slider changes and cancel stale work on the engine actor.
        do {
            try await Task.sleep(for: .milliseconds(24))
            let image = try await engine.preview(source, applying: request)
            try Task.checkCancellation()
            guard request == previewRecipe else { return }
            rendered = RenderedEdit(recipe: request, image: image)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, request == previewRecipe else { return }
            renderError = error.localizedDescription
        }
    }

    private func rotate(_ direction: Int) {
        var updated = recipe
        updated.quarterTurnsClockwise = (updated.quarterTurnsClockwise + direction + 4) % 4
        commit(updated)
    }

    private func commit(_ updated: EditRecipe) {
        guard updated != recipe else { return }
        recordUndo(recipe)
        recipe = updated
        comparison = .after
    }

    private func recordUndo(_ previous: EditRecipe) {
        undoHistory.append(previous)
        if undoHistory.count > 100 { undoHistory.removeFirst() }
        redoHistory.removeAll()
    }

    private func adjustmentTracking(_ editing: Bool) {
        if editing {
            if sliderStart == nil { sliderStart = recipe }
        } else if let previous = sliderStart {
            if previous != recipe { recordUndo(previous) }
            sliderStart = nil
        }
    }

    private func undo() {
        guard let previous = undoHistory.popLast() else { return }
        redoHistory.append(recipe)
        recipe = previous
        comparison = .after
    }

    private func redo() {
        guard let next = redoHistory.popLast() else { return }
        undoHistory.append(recipe)
        recipe = next
        comparison = .after
    }

    private func cancel() {
        guard !busy else { return }
        if hasChanges { confirmingDiscard = true }
        else { dismiss() }
    }

    private func chooseExportLocation() {
        guard let source, canExport else { return }
        let pendingRecipe = recipe
        let pendingFormat = format
        let panel = NSSavePanel()
        let delegate = NewCopySaveDelegate()
        panel.delegate = delegate
        panel.title = "Export Copy"
        panel.prompt = "Export"
        panel.allowedContentTypes = [pendingFormat.contentType]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = EditExportLocation.current.suggestedDirectory(for: url)
        let name = url.deletingPathExtension().lastPathComponent + " Copy"
        let fileExtension = pendingFormat == .jpeg ? "jpg" : "png"
        panel.nameFieldStringValue = name + "." + fileExtension
        choosingDestination = true
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            withExtendedLifetime(delegate) {
                choosingDestination = false
                if response == .OK, let destination = panel.url {
                    export(source, to: destination, format: pendingFormat, recipe: pendingRecipe)
                }
            }
        }
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func export(_ preview: EditPreviewSource, to destination: URL,
                        format: EditExportFormat, recipe: EditRecipe) {
        exportTask = Task {
            defer {
                exportTask = nil
                cancellingExport = false
            }
            do {
                let copy = try await engine.exportCopy(from: preview, to: destination, format: format, applying: recipe)
                onExport(copy)
                dismiss()
            } catch is CancellationError {
            } catch {
                exportError = error.localizedDescription
            }
        }
    }
}

@MainActor
private final class NewCopySaveDelegate: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard let panel = sender as? NSSavePanel, let url else { return }
        panel.canCreateDirectories = !EditExportLocation.current.isProtectedDirectory(url)
    }

    func panel(_ sender: Any, validate url: URL) throws {
        _ = try EditExportLocation.current.validateDirectory(url.deletingLastPathComponent())
        if FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw EditEngineError.destinationExists
        }
    }
}

private struct CropSelection {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let original: CGRect
    var rect: CGRect

    enum Edge: String, CaseIterable {
        case left = "Left Edge", top = "Top Edge", right = "Right Edge", bottom = "Bottom Edge"
    }

    init(existing: CGRect?) {
        original = existing ?? Self.full
        rect = original
    }

    var hasChanges: Bool { rect != original }

    func coordinate(for edge: Edge) -> Double {
        switch edge {
        case .left: rect.minX
        case .top: rect.minY
        case .right: rect.maxX
        case .bottom: rect.maxY
        }
    }

    mutating func set(_ coordinate: Double, for edge: Edge) {
        let gap = min(0.01, edge == .left || edge == .right ? rect.width : rect.height)
        var left = rect.minX
        var right = rect.maxX
        var top = rect.minY
        var bottom = rect.maxY
        switch edge {
        case .left: left = min(coordinate, right - gap)
        case .top: top = min(coordinate, bottom - gap)
        case .right: right = max(coordinate, left + gap)
        case .bottom: bottom = max(coordinate, top + gap)
        }
        rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

private struct EditorImage: View {
    let image: CGImage
    let label: String
    let whiteMatte: Bool
    let crop: CGRect?
    let updateCrop: (CGRect) -> Void

    var body: some View {
        GeometryReader { geometry in
            let size = fittedSize(in: geometry.size)
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
                .background(whiteMatte ? Color.white : Color.clear)
                .overlay {
                    if let crop {
                        cropOverlay(crop, in: size)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(crop == nil ? label : "Crop Selection")
                .accessibilityIdentifier(crop == nil ? "editor.preview" : "editor.cropSelection")
        }
    }

    private func fittedSize(in area: CGSize) -> CGSize {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(area.width / width, area.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private func cropOverlay(_ crop: CGRect, in size: CGSize) -> some View {
        let selection = CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
                               width: crop.width * size.width, height: crop.height * size.height)
        return Canvas { context, canvas in
            var mask = Path(CGRect(origin: .zero, size: canvas))
            mask.addRect(selection)
            context.fill(mask, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))
            context.stroke(Path(selection), with: .color(.black), lineWidth: 3)
            context.stroke(Path(selection), with: .color(.white), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3).onChanged { drag in
            guard size.width > 0, size.height > 0 else { return }
            let start = normalized(drag.startLocation, in: size)
            let end = normalized(drag.location, in: size)
            let width = abs(start.x - end.x)
            let height = abs(start.y - end.y)
            guard width * size.width >= 1, height * size.height >= 1 else { return }
            updateCrop(CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: width, height: height))
        })
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
    }
}
