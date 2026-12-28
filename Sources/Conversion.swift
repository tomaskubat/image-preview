import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The sizes Resize offers for one photo. A photo only gets smaller, and its proportions are kept.
struct PhotoResizePlan: Equatable {
    enum Preset: String, CaseIterable, Identifiable {
        case small, medium, large

        var id: Self { self }
        var title: String { rawValue.capitalized }

        /// The longer edge in pixels: enough for a message, for a web page, and for a 4K screen.
        var longEdge: Int {
            switch self {
            case .small: 1024
            case .medium: 2048
            case .large: 3840
            }
        }
    }

    /// The size of the photo as it is shown.
    let width: Int
    let height: Int

    var longEdge: Int { max(width, height) }

    /// A preset is offered when it makes the photo smaller.
    func offers(_ preset: Preset) -> Bool { preset.longEdge < longEdge }

    /// The size to start with: Medium, or the largest preset that still shrinks the photo, or half the photo.
    var suggestedLongEdge: Int {
        if offers(.medium) { return Preset.medium.longEdge }
        if offers(.small) { return Preset.small.longEdge }
        return max(1, longEdge / 2)
    }

    func preset(for longEdge: Int) -> Preset? {
        Preset.allCases.first { $0.longEdge == longEdge && offers($0) }
    }

    func bounded(_ longEdge: Int) -> Int { min(max(1, longEdge), self.longEdge) }

    func size(longEdge: Int) -> (width: Int, height: Int) {
        let long = bounded(longEdge)
        let short = max(1, Int((Double(min(width, height)) * Double(long) / Double(self.longEdge)).rounded()))
        return width >= height ? (long, short) : (short, long)
    }

    func longEdge(forWidth value: Int) -> Int {
        width >= height ? bounded(value) : bounded(Int((Double(value) * Double(height) / Double(width)).rounded()))
    }

    func longEdge(forHeight value: Int) -> Int {
        height > width ? bounded(value) : bounded(Int((Double(value) * Double(width) / Double(height)).rounded()))
    }

    func percent(longEdge: Int) -> Int {
        Int((Double(bounded(longEdge)) * 100 / Double(self.longEdge)).rounded())
    }
}

/// Asks where to write a new photo. A name that is taken or a folder inside the app is refused by the panel.
@MainActor
private func chooseNewPhoto(
    title: String, prompt: String, name: String, format: EditExportFormat, source: URL,
    completion: @escaping (URL?) -> Void
) {
    let panel = NSSavePanel()
    let delegate = NewCopySaveDelegate()
    panel.delegate = delegate
    panel.title = title
    panel.prompt = prompt
    panel.allowedContentTypes = [format.contentType]
    panel.allowsOtherFileTypes = false
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.directoryURL = EditExportLocation.current.suggestedDirectory(for: source)
    panel.nameFieldStringValue = name + "." + format.fileExtension
    let finished: (NSApplication.ModalResponse) -> Void = { response in
        withExtendedLifetime(delegate) { completion(response == .OK ? panel.url : nil) }
    }
    if let window = NSApp.keyWindow, window.attachedSheet == nil {
        panel.beginSheetModal(for: window, completionHandler: finished)
    } else {
        panel.begin(completionHandler: finished)
    }
}

/// The name, format and size of the photo a sheet works on.
private struct ConversionHeader: View {
    let title: String
    let photo: URL
    let metadata: PhotoMetadata?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(photo.lastPathComponent).font(.subheadline).lineLimit(1).truncationMode(.middle)
            Text(metadata?.summary ?? " ").font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// The state both sheets share: reading the photo, writing the result and reporting a failure.
@MainActor @Observable
private final class ConversionWork {
    var metadata: PhotoMetadata?
    var loaded = false
    var choosing = false
    var running = false
    var failure: String?

    var busy: Bool { choosing || running }

    func load(_ photo: URL) async {
        let result = await PhotoMetadata.read(photo)
        guard !Task.isCancelled else { return }
        metadata = result
        loaded = true
    }

    func run(_ photo: URL, to destination: URL, _ conversion: PhotoConversion, replacing: Bool = false, done: @escaping (URL) -> Void) {
        running = true
        failure = nil
        Task {
            defer { running = false }
            do {
                done(try await EditEngine.shared.convert(photo, to: destination, conversion, replacingSource: replacing))
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct PhotoResizeSheet: View {
    let photo: URL
    /// A resized copy was written to a new file.
    let onExport: (URL) -> Void
    /// The photo itself was replaced with its resized version.
    let onReplace: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var work = ConversionWork()
    @State private var longEdge = 0
    @State private var custom = false
    @State private var replaces = false
    @State private var confirmingReplace = false

    var body: some View {
        let plan = work.metadata?.displayedSize.map { PhotoResizePlan(width: $0.width, height: $0.height) }
        let sourceFormat = EditExportFormat(contentType: work.metadata?.contentType)
        VStack(alignment: .leading, spacing: 16) {
            ConversionHeader(title: "Resize Photo", photo: photo, metadata: work.metadata)
            if let plan {
                sizes(plan)
                destination(plan, sourceFormat: sourceFormat)
            } else if work.loaded {
                Text("Image Preview couldn’t read this photo.").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
            if let failure = work.failure {
                Text(failure).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if work.running { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(work.running)
                Button(replaces ? "Replace…" : "Save…") { confirm(plan, sourceFormat: sourceFormat) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.map { work.busy || longEdge >= $0.longEdge } ?? true)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            await work.load(photo)
            if let size = work.metadata?.displayedSize {
                longEdge = PhotoResizePlan(width: size.width, height: size.height).suggestedLongEdge
            }
        }
        .confirmationDialog(
            "Replace “\(photo.lastPathComponent)” with the resized photo?", isPresented: $confirmingReplace
        ) {
            Button("Replace", role: .destructive) {
                guard let sourceFormat else { return }
                work.run(photo, to: photo, PhotoConversion(format: sourceFormat, longEdge: longEdge), replacing: true) {
                    onReplace($0)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The original file is overwritten with the smaller photo. This can’t be undone.")
        }
    }

    private func sizes(_ plan: PhotoResizePlan) -> some View {
        let size = plan.size(longEdge: longEdge)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(PhotoResizePlan.Preset.allCases) { preset in
                    let target = plan.size(longEdge: preset.longEdge)
                    sizeCard(
                        preset.title, plan.offers(preset) ? "\(target.width) × \(target.height)" : "Larger than photo",
                        selected: !custom && plan.preset(for: longEdge) == preset
                    ) {
                        custom = false
                        longEdge = preset.longEdge
                    }
                    .disabled(!plan.offers(preset))
                }
                sizeCard("Custom", "Any smaller size", selected: custom || plan.preset(for: longEdge) == nil) { custom = true }
            }
            HStack(spacing: 6) {
                dimension("Width", size.width, limit: plan.width) { longEdge = plan.longEdge(forWidth: $0) }
                Text("×").foregroundStyle(.secondary)
                dimension("Height", size.height, limit: plan.height) { longEdge = plan.longEdge(forHeight: $0) }
                Text("px").foregroundStyle(.secondary)
                Spacer()
                Text("\(plan.percent(longEdge: longEdge)) % of the original")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Text("Proportions are kept. A photo is not enlarged.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func sizeCard(_ title: String, _ detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption2).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 4)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06), in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
            }
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func dimension(_ name: String, _ value: Int, limit: Int, set: @escaping (Int) -> Void) -> some View {
        TextField(name, value: Binding(get: { value }, set: { typed in
            custom = true
            set(min(max(1, typed), limit))
        }), format: .number.grouping(.never))
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.trailing)
        .frame(width: 70)
        .accessibilityLabel(name)
    }

    private func destination(_ plan: PhotoResizePlan, sourceFormat: EditExportFormat?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Save as", selection: $replaces) {
                Text("New photo").tag(false)
                Text("Replace original").tag(true)
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            .disabled(sourceFormat == nil)
            Group {
                if let sourceFormat {
                    Text(replaces
                         ? "The original file is overwritten. You are asked to confirm first."
                         : "The original stays as it is. The copy is saved as \(sourceFormat.title).")
                } else {
                    Text("Image Preview can’t write this format, so the resized photo is saved as a JPEG copy.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirm(_ plan: PhotoResizePlan?, sourceFormat: EditExportFormat?) {
        guard let plan, !work.busy else { return }
        if replaces, sourceFormat != nil {
            confirmingReplace = true
            return
        }
        let format = sourceFormat ?? .jpeg
        let size = plan.size(longEdge: longEdge)
        let name = "\(photo.deletingPathExtension().lastPathComponent) \(size.width)x\(size.height)"
        let conversion = PhotoConversion(format: format, longEdge: longEdge)
        work.choosing = true
        chooseNewPhoto(title: "Save Resized Photo", prompt: "Save", name: name, format: format, source: photo) { destination in
            work.choosing = false
            guard let destination else { return }
            work.run(photo, to: destination, conversion) {
                onExport($0)
                dismiss()
            }
        }
    }
}

struct PhotoExportSheet: View {
    let photo: URL
    let onExport: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var work = ConversionWork()
    @State private var format = EditExportFormat.jpeg
    @State private var quality = 0.9
    @State private var keepsMetadata = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ConversionHeader(title: "Export Photo", photo: photo, metadata: work.metadata)
            VStack(alignment: .leading, spacing: 12) {
                row("Format") {
                    Picker("Format", selection: $format) {
                        ForEach(EditExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                row("Quality") {
                    if format.isLossy {
                        Slider(value: $quality, in: 0.3...1, step: 0.05)
                            .accessibilityLabel("Quality")
                        Text("\(Int((quality * 100).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                    } else {
                        Text("Lossless").foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
                .frame(height: 22)
                row("") {
                    Toggle("Include camera, date and location data", isOn: $keepsMetadata)
                    Spacer(minLength: 0)
                }
            }
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let failure = work.failure {
                Text(failure).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if work.running { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(work.running)
                Button("Export…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!work.loaded || work.metadata?.readable != true || work.busy)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            await work.load(photo)
            // Start with a format other than the photo's own, since that is why Export was opened.
            if EditExportFormat(contentType: work.metadata?.contentType) == .jpeg { format = .png }
        }
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            content()
        }
    }

    private var note: String {
        switch format {
        case .jpeg: "JPEG opens everywhere. Transparent areas turn white."
        case .png: "PNG keeps every pixel and transparency. Files of photos are large."
        case .heic: "HEIC makes the smallest files. Older software can’t open it."
        case .tiff: "TIFF keeps every pixel and suits printing. Files are large."
        }
    }

    private func export() {
        guard !work.busy else { return }
        let conversion = PhotoConversion(format: format, quality: quality, keepsMetadata: keepsMetadata)
        let name = photo.deletingPathExtension().lastPathComponent
        work.choosing = true
        chooseNewPhoto(title: "Export Photo", prompt: "Export", name: name, format: format, source: photo) { destination in
            work.choosing = false
            guard let destination else { return }
            work.run(photo, to: destination, conversion) {
                onExport($0)
                dismiss()
            }
        }
    }
}
