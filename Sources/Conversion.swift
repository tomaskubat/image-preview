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

/// Asks for the folder that takes the results of a step on several photos.
@MainActor
private func chooseFolder(title: String, prompt: String, source: URL, completion: @escaping (URL?) -> Void) {
    let panel = NSOpenPanel()
    panel.title = title
    panel.prompt = prompt
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = EditExportLocation.current.suggestedDirectory(for: source)
    let finished: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK, let folder = panel.url else { return completion(nil) }
        completion((try? EditExportLocation.current.validateDirectory(folder)) ?? nil)
    }
    if let window = NSApp.keyWindow, window.attachedSheet == nil {
        panel.beginSheetModal(for: window, completionHandler: finished)
    } else {
        panel.begin(completionHandler: finished)
    }
}

/// The name, format and size of the photo a sheet works on, or how many photos it works on.
private struct ConversionHeader: View {
    let title: String
    let photos: [URL]
    let metadata: PhotoMetadata?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(photos.count == 1 ? "\(title) Photo" : "\(title) \(photos.count) Photos").font(.headline)
            if photos.count == 1 {
                Text(photos[0].lastPathComponent).font(.subheadline).lineLimit(1).truncationMode(.middle)
                Text(metadata?.summary ?? " ").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text("\(photos[0].lastPathComponent) and \(photos.count - 1) more")
                    .font(.subheadline).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

/// Reads the photo a sheet for one photo works on.
@MainActor @Observable
private final class ConversionSource {
    var metadata: PhotoMetadata?
    var loaded = false
    var choosing = false

    func load(_ photos: [URL]) async {
        guard photos.count == 1 else {
            loaded = true
            return
        }
        let result = await PhotoMetadata.read(photos[0])
        guard !Task.isCancelled else { return }
        metadata = result
        loaded = true
    }
}

/// Chooses a smaller size for one photo or for a selection. The window runs the request the sheet hands back.
struct PhotoResizeSheet: View {
    let photos: [URL]
    let submit: (PhotoConversionRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source = ConversionSource()
    @State private var longEdge = PhotoResizePlan.Preset.medium.longEdge
    @State private var custom = false
    @State private var replaces = false
    @State private var confirmingReplace = false

    private var single: Bool { photos.count == 1 }

    var body: some View {
        let plan = source.metadata?.displayedSize.map { PhotoResizePlan(width: $0.width, height: $0.height) }
        let sourceFormat = EditExportFormat(contentType: source.metadata?.contentType)
        let readable = !single || plan != nil
        VStack(alignment: .leading, spacing: 16) {
            ConversionHeader(title: "Resize", photos: photos, metadata: source.metadata)
            if !source.loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            } else if readable {
                sizes(plan)
                destination(canReplace: !single || sourceFormat != nil, sourceFormat: sourceFormat)
            } else {
                Text("Image Preview couldn’t read this photo.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(replaces ? "Replace…" : "Save…") { confirm(plan, sourceFormat: sourceFormat) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!source.loaded || !readable || source.choosing || longEdge < 1 || (plan.map { longEdge >= $0.longEdge } ?? false))
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            await source.load(photos)
            if let size = source.metadata?.displayedSize {
                longEdge = PhotoResizePlan(width: size.width, height: size.height).suggestedLongEdge
            }
        }
        .confirmationDialog(
            single ? "Replace “\(photos[0].lastPathComponent)” with the resized photo?" : "Replace \(photos.count) photos with their resized versions?",
            isPresented: $confirmingReplace
        ) {
            Button("Replace", role: .destructive) {
                submit(PhotoConversionRequest(photos: photos, longEdge: longEdge, destination: .replace))
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The \(single ? "original moves" : "originals move") to the Trash. Undo or Finder can bring \(single ? "it" : "them") back.")
        }
    }

    private func sizes(_ plan: PhotoResizePlan?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(PhotoResizePlan.Preset.allCases) { preset in
                    let offered = plan?.offers(preset) ?? true
                    let target = plan?.size(longEdge: preset.longEdge)
                    let detail = !offered ? "Larger than photo" : target.map { "\($0.width) × \($0.height)" } ?? "\(preset.longEdge) px"
                    sizeCard(preset.title, detail, selected: !custom && longEdge == preset.longEdge && offered) {
                        custom = false
                        longEdge = preset.longEdge
                    }
                    .disabled(!offered)
                }
                sizeCard(
                    "Custom", "Any smaller size",
                    selected: custom || !PhotoResizePlan.Preset.allCases.contains { $0.longEdge == longEdge && (plan?.offers($0) ?? true) }
                ) { custom = true }
            }
            HStack(spacing: 6) {
                if let plan {
                    let size = plan.size(longEdge: longEdge)
                    dimension("Width", size.width) { longEdge = plan.longEdge(forWidth: min(max(1, $0), plan.width)) }
                    Text("×").foregroundStyle(.secondary)
                    dimension("Height", size.height) { longEdge = plan.longEdge(forHeight: min(max(1, $0), plan.height)) }
                    Text("px").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(plan.percent(longEdge: longEdge)) % of the original")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("Longer edge").foregroundStyle(.secondary)
                    dimension("Longer Edge", longEdge) { longEdge = min(max(1, $0), 30_000) }
                    Text("px").foregroundStyle(.secondary)
                    Spacer()
                }
            }
            Text(single ? "Proportions are kept. A photo is not enlarged."
                        : "Proportions are kept. Photos that are already this small are left as they are.")
                .font(.caption).foregroundStyle(.secondary)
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

    private func dimension(_ name: String, _ value: Int, set: @escaping (Int) -> Void) -> some View {
        TextField(name, value: Binding(get: { value }, set: { typed in
            custom = true
            set(typed)
        }), format: .number.grouping(.never))
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.trailing)
        .frame(width: 70)
        .accessibilityLabel(name)
    }

    private func destination(canReplace: Bool, sourceFormat: EditExportFormat?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Save as", selection: $replaces) {
                Text(single ? "New photo" : "New photos").tag(false)
                Text(single ? "Replace original" : "Replace originals").tag(true)
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            .disabled(!canReplace)
            Group {
                if !canReplace {
                    Text("Image Preview can’t write this format, so the resized photo is saved as a JPEG copy.")
                } else if replaces {
                    Text("The \(single ? "original moves" : "originals move") to the Trash. You are asked to confirm first.")
                } else if single {
                    Text("The original stays as it is. The copy is saved as \(sourceFormat?.title ?? "JPEG").")
                } else {
                    Text("The originals stay as they are. You choose the folder for the copies next.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirm(_ plan: PhotoResizePlan?, sourceFormat: EditExportFormat?) {
        guard !source.choosing else { return }
        if replaces {
            confirmingReplace = true
            return
        }
        source.choosing = true
        if single, let plan {
            let size = plan.size(longEdge: longEdge)
            let name = "\(photos[0].deletingPathExtension().lastPathComponent) \(size.width)x\(size.height)"
            chooseNewPhoto(title: "Save Resized Photo", prompt: "Save", name: name, format: sourceFormat ?? .jpeg, source: photos[0]) { destination in
                source.choosing = false
                guard let destination else { return }
                submit(PhotoConversionRequest(photos: photos, longEdge: longEdge, destination: .file(destination)))
                dismiss()
            }
        } else {
            chooseFolder(title: "Save Resized Photos", prompt: "Save Here", source: photos[0]) { folder in
                source.choosing = false
                guard let folder else { return }
                submit(PhotoConversionRequest(photos: photos, longEdge: longEdge, destination: .folder(folder)))
                dismiss()
            }
        }
    }
}

/// Chooses a format for a copy of one photo or of a selection.
struct PhotoExportSheet: View {
    let photos: [URL]
    let submit: (PhotoConversionRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source = ConversionSource()
    @State private var format = EditExportFormat.jpeg
    @State private var quality = 0.9
    @State private var keepsMetadata = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ConversionHeader(title: "Export", photos: photos, metadata: source.metadata)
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
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!source.loaded || (photos.count == 1 && source.metadata?.readable != true) || source.choosing)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            await source.load(photos)
            // Start with a format other than the photo's own, since that is why Export was opened.
            if EditExportFormat(contentType: source.metadata?.contentType) == .jpeg { format = .png }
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
        guard !source.choosing else { return }
        source.choosing = true
        let finish: (PhotoConversionRequest.Destination?) -> Void = { destination in
            source.choosing = false
            guard let destination else { return }
            submit(PhotoConversionRequest(
                photos: photos, format: format, quality: quality, keepsMetadata: keepsMetadata, destination: destination
            ))
            dismiss()
        }
        if photos.count == 1 {
            let name = photos[0].deletingPathExtension().lastPathComponent
            chooseNewPhoto(title: "Export Photo", prompt: "Export", name: name, format: format, source: photos[0]) {
                finish($0.map { .file($0) })
            }
        } else {
            chooseFolder(title: "Export Photos", prompt: "Export Here", source: photos[0]) { finish($0.map { .folder($0) }) }
        }
    }
}

/// Names for a selection: one base name and a running number.
struct PhotoBatchRenameSheet: View {
    let photos: [URL]
    let submit: (_ base: String, _ start: Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var base = ""
    @State private var start = 1
    @FocusState private var baseFocused: Bool

    var body: some View {
        let start = min(max(start, 0), 999_999)
        let renamed = PhotoFileActions.numbered(photos, base: base, start: start)
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename \(photos.count) Photos").font(.headline)
            HStack(spacing: 8) {
                TextField("Name", text: $base)
                    .focused($baseFocused)
                    .accessibilityLabel("Base Name")
                Text("starting at").foregroundStyle(.secondary)
                TextField("Start", value: $start, format: .number.grouping(.never))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
                    .accessibilityLabel("First Number")
            }
            .textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 3) {
                example(renamed.first)
                if photos.count > 2 { Text("…").foregroundStyle(.secondary) }
                if photos.count > 1 { example(renamed.last) }
            }
            .font(.callout)
            Text("Photos are numbered in the order of the grid. Extensions are kept, and a name that is taken is skipped.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    submit(base.trimmingCharacters(in: .whitespaces), start)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!PhotoFileSelection.isValidStem(base.trimmingCharacters(in: .whitespaces) + " 1"))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            // The words the names already share make a sensible start.
            base = PhotoFileSelection.nameStem(of: photos[0]).trimmingCharacters(in: .decimalDigits.union(.whitespaces).union(.punctuationCharacters))
            baseFocused = true
        }
    }

    private func example(_ pair: (URL, URL)?) -> some View {
        HStack(spacing: 6) {
            Text(pair?.0.lastPathComponent ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
            Text(pair?.1.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle)
        }
    }
}
