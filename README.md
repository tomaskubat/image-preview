# Image Preview

A local macOS photo browser built with SwiftUI, AppKit, ImageIO and Core Image. It works with folders on disk. No import, account or network service is required.

## Build and launch

Development target: macOS 26, tested on Apple Silicon with Xcode 27.2. Run `make run` from the repository root or open `ImagePreview.xcodeproj`. The Makefile sets DEVELOPER_DIR for this process only. `make build` creates an optimized, locally ad hoc signed [Image Preview.app](<.build/Image Preview.app>). The app has no update service or distribution signature.

The build copies the 34 sample JPEGs in [Samples](Samples/README.md) into the app. The shipped Samples folders provide a safe way to try the browser.

Run these commands to regenerate the app icon after editing the Swift drawing.

```sh
xcrun --sdk macosx swift Scripts/draw-app-icon.swift .build/ImagePreview.iconset
iconutil -c icns .build/ImagePreview.iconset -o Sources/AppIcon.icns
```

## Browse

- The startup disk and Users branch are expanded on first launch. Select a folder to list its photos. Expand its disclosure triangle to see the next level. The tree also shows mounted volumes. **Open Folder** (⌘O) jumps directly to a location.
- Use **Locations** for hidden files and samples. Hidden entries are skipped by default. The tree skips symbolic links and package contents. macOS controls access to protected folders.
- Drag the two dividers to resize the sidebar and preview. Double-click either divider to reset it. Use the bottom slider for thumbnail size.
- Image Preview reopens the folder it was closed in. Back and Forward restore folder context. Use **Refresh** (⌘R) after changing files in another program. In particular, changing visibility flags or replacing a photo outside Image Preview may leave an older view until refreshed.

## View

Use Finder’s **Open With > Image Preview** to open an image in the viewer. You can also drag an image onto the app icon.

Click a thumbnail for a preview. Use Command-click for individual photos or Shift-click for a range. Double-click, press Return or press Space to open the viewer. A single photo opens the sorted folder sequence. A multiple selection limits browsing to that selection.

Left and Right navigate within the sequence. Use **Fit to Window**, **Actual Size**, zoom controls or a pinch gesture. Drag to pan an enlarged photo. Escape leaves full screen first, then returns to the grid. A double-click on the image also closes the viewer.

## Organize

Rate the current photo using the star controls or number keys 1–5. Press 0 to clear the rating. **Rating Filter** shows all photos, unrated photos or an exact star count. **Photo Info** reads image dimensions, file size, orientation and available camera settings.

**Photo Actions** provides Rename and Move To for individual photos outside Samples. These operations affect real files and require confirmation. They preserve the extension and refuse to replace an existing destination. Move To is limited to the same volume. Use copies for testing.

Ratings are stored in `~/Library/Application Support/Image Preview/Ratings.sqlite3`. They follow changes made through Image Preview. External file moves, replaced files and volumes mounted under a different identity can lose the association. Ratings are kept outside the original photos.

## Edit a copy

Choose **Edit Photo** (⌘E) from the grid or viewer. Adjust exposure, contrast and saturation. Rotate left or right, then choose **Crop**. Drag across the image or adjust the edges, and choose **Apply Crop**. Use **Before** and **After** to compare, ⌘Z to undo and ⇧⌘Z to redo.

**Export Copy** writes a new full-resolution JPEG or PNG with edits applied. Existing files are never replaced. Export converts to sRGB and omits source camera and GPS metadata. JPEG flattens transparency onto white. Choose PNG to keep transparency. Cancel discards the editing session after confirmation if changes are pending. The app does not save editing recipes between sessions.

## Verification

- `make test` runs native Swift suites on disposable fixtures.
- `make benchmark` generates temporary JPEGs and benchmarks folder listing and thumbnail delivery. It needs Python 3.9+ and roughly 4 GiB of free space.
- [Native UI scenarios](Tests/E2E.md), [design specification](docs/specifikace.md) and [performance measurements](docs/vykon.md), all in Czech
