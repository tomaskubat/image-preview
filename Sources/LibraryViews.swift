import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FolderTree: View {
    let browser: Browser
    let open: (URL) -> Void
    /// Moves the photo dragged out of the grid into the folder it was dropped on.
    let movePhoto: (_ photo: URL, _ folder: URL) -> Void

    var body: some View {
        let rows = browser.visibleFolders
        let target = browser.treeCenterTarget
        ScrollViewReader { proxy in
            tree(rows)
                // Runs again when the target changes and with every folder that is listed while it waits.
                .task(id: Centering(target: target, rows: rows.count)) {
                    guard let target, rows.contains(where: { $0.url == target }) else { return }
                    proxy.scrollTo(target, anchor: .center)
                    // Folders above the row may still be loading. Each that arrives starts this again and centers the row anew.
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { browser.treeCentered(target) }
                }
        }
    }

    private struct Centering: Equatable {
        let target: URL?
        let rows: Int
    }

    private func tree(_ rows: [(url: URL, depth: Int)]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if !browser.favorites.isEmpty {
                    heading("Favorites")
                    // A favorite is also a row of the tree below. Its own identity keeps the two rows apart.
                    ForEach(browser.favorites.map(Favorite.init), id: \.self) { favorite in
                        FavoriteRow(browser: browser, url: favorite.folder, open: open, movePhoto: movePhoto)
                    }
                    Color.clear.frame(height: 12)
                }
                heading("Locations")
                ForEach(rows, id: \.url) { row in
                    FolderRow(browser: browser, url: row.url, depth: row.depth, open: open, movePhoto: movePhoto)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 11)
        }
        .accessibilityLabel("Folder Browser")
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 7)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct Favorite: Hashable {
    let folder: URL
}

/// A favorite folder above the tree. It opens the folder, and its context menu removes it from the favorites.
private struct FavoriteRow: View {
    let browser: Browser
    let url: URL
    let open: (URL) -> Void
    let movePhoto: (URL, URL) -> Void
    @State private var dropTargeted = false

    var body: some View {
        let active = browser.folder == url
        let name = browser.folderName(url)
        Button {
            open(url)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "star")
                    .foregroundStyle(Color.accentColor)
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.path)
        .accessibilityLabel("Favorite \(name)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .padding(.leading, 22)
        .padding(.trailing, 5)
        .background(active ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 6))
        .photoDropTarget(browser: browser, folder: url, targeted: $dropTargeted, movePhoto: movePhoto)
        .contextMenu {
            Button("Remove from Favorites") { browser.removeFavorite(url) }
        }
    }
}

/// Accepts the photo dragged out of the grid and asks the window to move it into the folder.
private struct PhotoDrop: DropDelegate {
    let browser: Browser
    let folder: URL
    @Binding var targeted: Bool
    let movePhoto: (URL, URL) -> Void

    func validateDrop(info: DropInfo) -> Bool { browser.canMoveDraggedPhoto(to: folder) }
    func dropEntered(info: DropInfo) { targeted = browser.canMoveDraggedPhoto(to: folder) }
    func dropExited(info: DropInfo) { targeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: browser.canMoveDraggedPhoto(to: folder) ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard let photo = browser.draggedPhoto, browser.canMoveDraggedPhoto(to: folder) else { return false }
        movePhoto(photo, folder)
        return true
    }
}

private extension View {
    /// Outlines the row while a photo that can move into the folder is dragged over it.
    func photoDropTarget(browser: Browser, folder: URL, targeted: Binding<Bool>, movePhoto: @escaping (URL, URL) -> Void) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(targeted.wrappedValue ? Color.accentColor : .clear, lineWidth: 2)
        }
        .onDrop(of: [.fileURL], delegate: PhotoDrop(browser: browser, folder: folder, targeted: targeted, movePhoto: movePhoto))
    }
}

private struct FolderRow: View {
    let browser: Browser
    let url: URL
    let depth: Int
    let open: (URL) -> Void
    let movePhoto: (URL, URL) -> Void
    @State private var dropTargeted = false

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
            // The first click opens the folder. A second one shows or hides its subfolders, like the arrow does.
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if browser.canExpand(url) { browser.toggle(url) }
            })
            .accessibilityAddTraits(active ? .isSelected : [])
        }
        .padding(.horizontal, 5)
        .background(active ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 6))
        .photoDropTarget(browser: browser, folder: url, targeted: $dropTargeted, movePhoto: movePhoto)
        .contextMenu {
            if browser.isFavorite(url) {
                Button("Remove from Favorites") { browser.removeFavorite(url) }
            } else {
                Button("Add to Favorites") { browser.addFavorite(url) }
            }
        }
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
        let loaded = displayedRequest == request
        // An image that memory already holds is drawn in the first frame. The task below confirms it against the file.
        let shown = loaded ? image : remembered
        Group {
            if let shown {
                Group {
                    if maxPixels == nil {
                        Image(decorative: shown, scale: displayScale)
                    } else {
                        GeometryReader { geometry in
                            Image(decorative: shown, scale: 1)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                        }
                    }
                }
                .accessibilityLabel(url.lastPathComponent)
            } else if loaded {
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
                // An off-screen cell keeps no image of its own, so only the cache's budget holds thumbnails.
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

    private var remembered: CGImage? {
        let images = PhotoImages.shared
        guard let maxPixels else { return images.cachedFrame(url, maxPixels: nil) }
        if thumbnail { return images.cachedThumbnail(url, maxPixels: maxPixels) }
        // The sidebar preview starts from the grid thumbnail and sharpens when its own frame is decoded.
        return images.cachedFrame(url, maxPixels: maxPixels) ?? images.cachedThumbnail(url, maxPixels: maxPixels)
    }

    private struct Request: Equatable {
        let url: URL
        let maxPixels: Int?
        let revision: Int
    }
}
