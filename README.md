# Image Preview

A local macOS photo browser built with SwiftUI, AppKit, ImageIO and Core Image. It works with folders on disk. No import or account is required. The only network use is the update check of a released build.

## Installation

Image Preview requires a Mac with Apple silicon running macOS 26 or later.

1. Open the [latest GitHub release](https://github.com/tomaskubat/image-preview/releases/latest) and download `ImagePreview-…-arm64.zip` from **Assets**.
2. Unzip the file, drag `Image Preview.app` into **Applications**, and open it.

If macOS says it cannot verify the developer on first launch, go to **System Settings → Privacy & Security** and click **Open Anyway**. [Apple’s guide](https://support.apple.com/en-us/102445)

## Updates

Image Preview checks the GitHub releases for a newer version and asks before installing it. To check manually, choose **Image Preview → Check for Updates…**. Only released builds look for updates. A local build has no update key and stays offline.

New versions keep the same signing certificate and application identifier, so macOS treats them as the same app and keeps the folder access it already granted. Installing an update does not require the signing private key. It stays on the build Mac.

## Local builds

Run `make build` to build and verify the app, or `make run` to build, verify and open it. The optimized app is written to `.build/local/Build/Products/Release/Image Preview.app`. You can also open `ImagePreview.xcodeproj` in Xcode 27.2 or later.

Xcode and command-line builds use [CodeSigning.xcconfig](Configuration/CodeSigning.xcconfig) to sign with the same certificate as releases. Building requires the matching certificate and private key in Keychain.

The build copies the 34 sample JPEGs in [Samples](Samples/README.md) into the app. The shipped Samples folders provide a safe way to try the browser.

Run these commands to regenerate the app icon after editing the Swift drawing.

```sh
xcrun --sdk macosx swift Scripts/draw-app-icon.swift .build/ImagePreview.iconset
iconutil -c icns .build/ImagePreview.iconset -o Sources/AppIcon.icns
```

## Building a release

Run `make release` on the signing Mac. It tests, builds and signs the app, pushes `main` with a new `vX.Y.Z` tag, and publishes the GitHub release with the archive and the signed update feed. The first release takes the version of the Xcode project. Later ones add a patch to the highest tag, or use `make release VERSION=X.Y.Z`. `make release-check VERSION=X.Y.Z` does everything except publishing, and `make release-verify VERSION=X.Y.Z` checks the public downloads.

Release builds must match the [Image Preview code signing certificate](Configuration/image-preview-signing.pem). Sparkle uses a separate key to verify updates. Its public half is in [sparkle-public-key.txt](Configuration/sparkle-public-key.txt) and its private half is in the Keychain of the signing Mac under the account `local.image-preview`. Installing the app on another Mac does not require either private key.

A tag pushed without `make release` is built by the [release workflow](.github/workflows/release.yml) on GitHub. It requires the `SPARKLE_PRIVATE_KEY`, `IMAGEPREVIEW_SIGNING_P12` (base64-encoded, encrypted PKCS#12) and `IMAGEPREVIEW_SIGNING_PASSWORD` secrets. Without them, use the local release target.

## Browse

- The startup disk and Users branch are expanded on first launch. Select a folder to list its photos. Click its disclosure triangle or double-click the folder to see the next level. The tree also shows mounted volumes. **Open Folder** (⌘O) jumps directly to a location.
- The tree scrolls the open folder to its middle when the folder was opened from outside the sidebar: at launch, with **Open Folder**, Back and Forward, the path bar, or on the way back from a photo opened in Finder. A folder you click in the sidebar stays where it is.
- Right-click a folder in the tree and choose **Add to Favorites** to list it above the tree. Right-click a favorite to remove it. Favorites are kept between launches.
- **Sort** orders the grid by name, date taken, date modified, size or kind, in either direction. A photo without a capture date takes the date its file was created. The choice is kept between launches.
- Type in **Search Names** (⌘F) to list the photos in the open folder and all its subfolders whose names contain every word you typed. Case and accents are ignored. The status bar names the folder of the selected match, and **Show in Folder** in the context menu opens it. Escape or the clear button returns to the folder. Packages such as apps and photo libraries are not searched, and the grid shows the first 10,000 matches.
- Use **Locations** for hidden files and samples. Hidden entries are skipped by default. The tree skips symbolic links and package contents. macOS controls access to protected folders.
- Drag the two dividers to resize the sidebar and preview. Double-click either divider to reset it. The bar under the grid shows the folder path, the photo count and the slider for thumbnail size. The size is kept between launches.
- Closing the last window quits Image Preview.
- Image Preview reopens the folder it was closed in. Back and Forward restore folder context. The grid follows the open folder: photos added, removed, renamed or rewritten in another program appear on their own. **Refresh** (⌘R) reads the folder again, which a volume that sends no change notices may need.

## View

Use Finder’s **Open With > Image Preview** to open an image in the viewer. You can also drag an image onto the app icon.

To open photos in Image Preview by double-clicking them in Finder, choose **Image Preview → Settings…** (⌘,) and open **System integration**. Each row is a format, or a group of formats such as Camera RAW, with a menu of the apps that open it. The menu shows the app macOS uses now. Choose Image Preview, or another app to hand the format back. macOS asks you to confirm the change in its own dialog. **Use for All Formats** makes Image Preview the default for everything in the list. macOS keeps one default app per format and remembers the app, not its location, so with several copies of Image Preview on the Mac it decides which one starts.

Image Preview reads the formats macOS can decode, including the HEIC files that Apple Photos exports and the camera RAW formats macOS supports. A grid thumbnail of a RAW file is drawn from the preview the camera embedded when that preview is large enough, and the viewer develops the RAW data. Resize and Export save a RAW file as a copy in another format.

**Live Photos.** A HEIC or JPEG still with a `.mov` video of the same name in the same folder is a Live Photo, as exported from Photos or imported with Image Capture. The still must carry the identifier the camera writes into both files, so a clip that only shares a name with a photo is left alone. The thumbnail shows a Live Photo badge, and the viewer has a button that plays the video once over the photo. Rename, Move To, Move to Trash and Duplicate take both files, and Undo brings both back. If the video cannot follow, the photo stays where it was.

Click a thumbnail for a preview. The preview pane shows the file name, the format and the pixel size as displayed. Use Command-click for individual photos or Shift-click for a range. Double-click, press Return or press Space to open the viewer. A single photo opens the sorted folder sequence. A multiple selection limits browsing to that selection.

Left and Right navigate within the sequence. Use **Fit to Window**, **Actual Size**, zoom controls or a pinch gesture. Drag to pan an enlarged photo. Space returns to the grid, so the same key switches between the grid and the viewer. Escape leaves full screen first, then returns to the grid. A double-click on the image also closes the viewer.

Drag a thumbnail into another app to hand it a copy of the photo. The original stays where it is.

## Organize

Rate the current photo using the star controls or number keys 1–5. Press 0 to clear the rating. **Rating Filter** shows all photos, unrated photos or an exact star count. **Photo Info** reads image dimensions, file size, orientation and available camera settings.

Right-click a thumbnail or the preview pane for the commands of a photo. **Rename…** and **Move To…** work on individual photos outside Samples. These operations affect real files and require confirmation. They preserve the extension and refuse to replace an existing destination. Move To is limited to the same volume. Dragging a thumbnail onto a folder in the tree or in the favorites asks for the same move. Use copies for testing.

A rating is written to the photo file as the extended attribute `com.apple.metadata:kMDItemStarRating`, which Spotlight reads. The attribute is not part of the image data, so the file's contents stay byte-identical. It follows the file when Finder moves, renames or copies it, and a rating changed in another program shows up in the grid. Volumes that keep no extended attributes, such as FAT and exFAT disks or most cloud folders, lose it. For those and for the bundled samples the rating is kept in `~/Library/Application Support/Image Preview/Ratings.sqlite3`. Ratings from earlier versions move from that database onto their files when a folder is opened.

## Resize, export and duplicate

These three commands are in the same context menu. Duplicate is unavailable for the bundled samples.

- **Resize** offers Small (1024 px on the longer edge), Medium (2048 px) and Large (3840 px), or a custom width or height. Proportions are kept and a photo is never enlarged. Save the result as a new photo, or choose **Replace original**. After a confirmation the resized photo takes the place of the original, and the original moves to the Trash. The resized photo keeps its format when Image Preview can write it (JPEG, PNG, HEIC, TIFF). Otherwise it is saved as a JPEG copy.
- **Export** writes a copy as JPEG, PNG, HEIC or TIFF. JPEG and HEIC take a quality setting. Camera, date and location data are included unless you turn the option off. JPEG turns transparent areas white.
- **Duplicate** copies the photo next to itself as `Name copy`, with its rating, and selects the copy.

Resize and Export keep the color space of the photo and apply its orientation to the pixels. A new file never replaces an existing one.

**Move to Trash** in the context menu, or the Delete key in the grid, moves the selected photos to the Trash after a confirmation. Undo or Finder can put them back. The bundled samples stay.

The context menu also has **Copy** (⌘C in the grid), **Share**, **Show in Finder** and **Open With**. Copy puts the photos on the clipboard as files, so Finder pastes copies and other apps paste the picture. Open With lists the apps that can open the photo, the default one first.

### Several photos at once

Select photos with ⌘ or ⇧ and right-click one of them. Resize, Export, Duplicate, Rename, Move To and Move to Trash then cover the whole selection, and the menu names the count. Resize and Export ask for one folder for the results, or replace the originals. **Rename N Photos…** gives the photos one name and a running number in the order of the grid, such as `Trip 01`, `Trip 02`. Dragging a selected photo onto a folder in the sidebar moves the selection. A banner shows the progress with a Stop button. A photo that cannot be processed is skipped, and the first reason is reported at the end.

### Undo

**Edit > Undo** (⌘Z) takes back the last move, rename, Trash, duplicate, export or replaced original, and **Redo** (⇧⌘Z) repeats it. Undo puts trashed photos back where they were and sends files the command created to the Trash. The steps are kept until the window closes. If files changed in the meantime and a step cannot be taken back in full, the app says so and forgets the earlier steps.

## Edit a copy

Choose **Edit Photo** (⌘E) from the grid or viewer. Adjust exposure, contrast and saturation. Rotate left or right, then choose **Crop**. Drag across the image or adjust the edges, and choose **Apply Crop**. Use **Before** and **After** to compare, ⌘Z to undo and ⇧⌘Z to redo.

**Export Copy** writes a new full-resolution JPEG or PNG with edits applied. Existing files are never replaced. Export converts to sRGB and omits source camera and GPS metadata. JPEG flattens transparency onto white. Choose PNG to keep transparency. Cancel discards the editing session after confirmation if changes are pending. The app does not save editing recipes between sessions.

## Verification

- `make test` runs native Swift suites on disposable fixtures.
- `make benchmark` generates temporary JPEGs and benchmarks folder listing and thumbnail delivery. It needs Python 3.9+ and roughly 4 GiB of free space.
- [Native UI scenarios](Tests/E2E.md), [design specification](docs/specifikace.md) and [performance measurements](docs/vykon.md), all in Czech

## License

Image Preview is released under the [MIT License](LICENSE). Released builds include [Sparkle](https://sparkle-project.org) under its own license. The sample photos come from Unsplash, see [Samples](Samples/README.md).
