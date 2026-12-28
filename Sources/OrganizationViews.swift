import ImageIO
import SwiftUI

struct PhotoRatingFilterMenu: View {
    @Binding var filter: PhotoRatingFilter

    var body: some View {
        Menu {
            Picker("Rating Filter", selection: $filter) {
                Text("All Ratings").tag(PhotoRatingFilter.all)
                ForEach(PhotoRating.allCases, id: \.self) { rating in
                    Text(rating.title).tag(PhotoRatingFilter.rating(rating))
                }
            }
        } label: {
            Label("Rating Filter", systemImage: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Filter photos by rating")
        .accessibilityLabel("Rating Filter")
        .accessibilityValue(filter.title)
    }
}

struct PhotoStarRating: View {
    let rating: PhotoRating
    let update: (PhotoRating) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PhotoRating.allCases.dropFirst(), id: \.self) { value in
                let filled = value.rawValue <= rating.rawValue
                Button { update(value) } label: {
                    Image(systemName: filled ? "star.fill" : "star")
                        .foregroundStyle(filled ? Color.accentColor : .secondary)
                        .frame(width: 19, height: 23)
                        .contentShape(Rectangle())
                }
                .keyboardShortcut(KeyEquivalent(Character(String(value.rawValue))), modifiers: [])
                .help("Rate \(value.title)")
                .accessibilityLabel("Rate \(value.title)")
                .accessibilityAddTraits(value == rating ? .isSelected : [])
            }
            Button { update(.unrated) } label: {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 19, height: 23)
                    .contentShape(Rectangle())
            }
            .keyboardShortcut("0", modifiers: [])
            .disabled(rating == .unrated)
            .help("Clear Rating")
            .accessibilityLabel("Clear Rating")
        }
        .buttonStyle(.plain)
        .font(.system(size: 13))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo Rating")
        .accessibilityValue(rating.title)
    }
}

struct PhotoRatingBadge: View {
    let rating: PhotoRating

    var body: some View {
        if rating != .unrated {
            Label("\(rating.rawValue)", systemImage: "star.fill")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.black.opacity(0.72), in: Capsule())
                .accessibilityHidden(true)
        }
    }
}

struct PhotoMetadataInspector: View {
    let photo: URL
    let revision: Int
    @State private var metadata: PhotoMetadata?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Photo Info").font(.headline)
            Text(photo.lastPathComponent).font(.subheadline).lineLimit(2)
            if loading {
                ProgressView("Reading Photo Info")
            } else if let metadata {
                if !metadata.readable {
                    Text("Image metadata couldn’t be read.").foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    row("Dimensions", dimensions(metadata))
                    row("File Size", metadata.fileSize?.formatted(.byteCount(style: .file).locale(Locale(identifier: "en"))))
                    row("Orientation", metadata.orientation?.description)
                    row("Camera", metadata.camera)
                    row("Lens", metadata.lens)
                    row("Exposure", metadata.exposureSeconds.map(exposure))
                    row("Aperture", metadata.aperture.map { "f/\($0.formatted())" })
                    row("ISO", metadata.iso.map(String.init))
                    row("Date Taken", metadata.capturedAt)
                }
                .font(.callout)
            } else {
                Text("Photo info is unavailable.").foregroundStyle(.secondary)
            }
        }
        .frame(width: 318, alignment: .leading)
        .padding(16)
        .task(id: Request(photo: photo, revision: revision)) {
            loading = true
            metadata = nil
            let result = await PhotoMetadata.read(photo)
            guard !Task.isCancelled else { return }
            metadata = result
            loading = false
        }
    }

    private struct Request: Equatable {
        let photo: URL
        let revision: Int
    }

    private func row(_ title: String, _ value: String?) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "—")
                .lineLimit(3)
                .textSelection(.enabled)
                .accessibilityLabel(value ?? "Unavailable")
        }
    }

    private func dimensions(_ metadata: PhotoMetadata) -> String? {
        guard let width = metadata.pixelWidth, let height = metadata.pixelHeight else { return nil }
        return "\(width) × \(height) px"
    }

    private func exposure(_ seconds: Double) -> String {
        if seconds < 0.5, seconds >= 0.00001 {
            return "1/\(Int((1 / seconds).rounded())) s"
        }
        return "\(seconds.formatted(.number.precision(.significantDigits(3)))) s"
    }
}

private extension CGImagePropertyOrientation {
    var description: String {
        switch self {
        case .up: "Normal"
        case .upMirrored: "Flipped Horizontally"
        case .down: "Rotated 180°"
        case .downMirrored: "Flipped Vertically"
        case .leftMirrored: "Transposed"
        case .right: "Rotated 90° Clockwise"
        case .rightMirrored: "Transverse"
        case .left: "Rotated 90° Counterclockwise"
        @unknown default: "Unknown"
        }
    }
}

enum PhotoFilePrompt: Identifiable {
    case rename(PhotoFileSelection)
    case move(PhotoFileSelection, to: URL)

    var photo: PhotoFileSelection {
        switch self {
        case let .rename(photo), let .move(photo, _): photo
        }
    }

    var title: String {
        switch self {
        case .rename: "Rename Photo"
        case .move: "Move Photo"
        }
    }

    var action: String {
        switch self {
        case .rename: "Rename"
        case .move: "Move"
        }
    }

    var id: String { "\(action) \(photo.url.absoluteString)" }
}

struct PhotoFileConfirmation: View {
    let prompt: PhotoFilePrompt
    let cancel: () -> Void
    let confirm: (String) -> Void
    @State private var name: String
    @FocusState private var nameFocused: Bool

    init(prompt: PhotoFilePrompt, cancel: @escaping () -> Void, confirm: @escaping (String) -> Void) {
        self.prompt = prompt
        self.cancel = cancel
        self.confirm = confirm
        _name = State(initialValue: PhotoFileSelection.nameStem(of: prompt.photo.url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title).font(.headline)
            Text(prompt.photo.url.lastPathComponent).font(.subheadline)
            switch prompt {
            case .rename:
                HStack {
                    TextField("Name", text: $name)
                        .accessibilityLabel("Photo Name")
                        .focused($nameFocused)
                    if !prompt.photo.url.pathExtension.isEmpty {
                        Text(".\(prompt.photo.url.pathExtension)").foregroundStyle(.secondary)
                    }
                }
            case let .move(_, destination):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Destination").foregroundStyle(.secondary)
                    Text(destination.path).textSelection(.enabled)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(prompt.action) { confirm(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canConfirm)
            }
        }
        .padding(20)
        .frame(width: 390)
        .onAppear {
            if case .rename = prompt { nameFocused = true }
        }
    }

    private var canConfirm: Bool {
        guard case .rename = prompt else { return true }
        return PhotoFileSelection.isValidStem(name) && name != PhotoFileSelection.nameStem(of: prompt.photo.url)
    }
}
