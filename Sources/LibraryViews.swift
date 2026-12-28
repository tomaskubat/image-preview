import AppKit
import SwiftUI

struct FolderTree: View {
    let browser: Browser
    let open: (URL) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                Text("Locations")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 7)
                    .padding(.bottom, 4)
                ForEach(browser.visibleFolders, id: \.url) { row in
                    FolderRow(browser: browser, url: row.url, depth: row.depth, open: open)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 11)
        }
        .accessibilityLabel("Folder Browser")
    }
}

private struct FolderRow: View {
    let browser: Browser
    let url: URL
    let depth: Int
    let open: (URL) -> Void

    var body: some View {
        let expanded = browser.expanded.contains(url)
        let active = browser.folder == url
        let name = browser.folderName(url)
        HStack(spacing: 3) {
            if browser.canExpand(url) {
                Button {
                    browser.toggle(url)
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(expanded ? "Collapse" : "Expand") \(name)")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            Button {
                open(url)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: depth == 0 && name != "Samples" ? "externaldrive" : "folder")
                        .foregroundStyle(Color.accentColor)
                    Text(name).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
        }
        .padding(.horizontal, 5)
        .background(active ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 6))
        .padding(.leading, CGFloat(depth) * 13)
    }
}

struct PhotoView: View {
    let url: URL
    let maxPixels: Int?
    var showsErrorMessage = false
    var thumbnail = false
    var revision = 0

    @Environment(\.displayScale) private var displayScale
    @State private var visible = false
    @State private var displayedRequest: Request?
    @State private var image: CGImage?

    var body: some View {
        let request = Request(url: url, maxPixels: maxPixels, revision: revision)
        Group {
            if displayedRequest == request, let image {
                Group {
                    if maxPixels == nil {
                        Image(decorative: image, scale: displayScale)
                    } else {
                        GeometryReader { geometry in
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                        }
                    }
                }
                .accessibilityLabel(url.lastPathComponent)
            } else if displayedRequest == request {
                VStack(spacing: 6) {
                    Image(systemName: "photo.badge.exclamationmark")
                    if showsErrorMessage {
                        Text("Photo Could Not Be Opened")
                            .font(.callout)
                            .multilineTextAlignment(.center)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Photo Could Not Be Opened")
            } else {
                Color.clear
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: thumbnail && !visible ? nil : request) {
            if thumbnail && !visible {
                image = nil
                displayedRequest = nil
                return
            }
            let result = await PhotoImages.shared.image(url, maxPixels: maxPixels, thumbnail: thumbnail)
            guard !Task.isCancelled else { return }
            image = result
            displayedRequest = request
        }
    }

    private struct Request: Equatable {
        let url: URL
        let maxPixels: Int?
        let revision: Int
    }
}
