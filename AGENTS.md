# Image Preview development

Image Preview is a native macOS photo browser. Its interface is in English. Preserve source images during editing. Only rename or move files in response to an explicit action in the app. The one command that changes what a photo's name points to is Resize with Replace original. It asks for confirmation first and moves the original to the Trash. Commands that change files register with Undo. See [the spec](docs/specifikace.md) and [the performance measurements](docs/vykon.md).

## Verification

Build with `make build` and run `make test`. Use `make benchmark` for loading performance. Launch a test session using `open -n ".build/local/Build/Products/Release/Image Preview.app" --args -ImagePreviewTestMode YES`. This avoids loading and saving the normal folder session. Verify changes against the real UI with the scenarios in [Tests/E2E.md](Tests/E2E.md). Test mode never saves the session, so restart scenarios need the isolated copy from `Scripts/make-qa-app.sh`. Report the tested revision, actual results and anything blocked or skipped. Use the bundled samples or disposable fixtures. Never modify original photos during verification.

Keep local builds, logs, signing secrets and user pictures out of Git. Keep commits local unless the user requests publication.

## Builds, signing and releases

- `make build` and `make run` build with Xcode and verify the signature. `make test` compiles the sources with `swiftc` and without Sparkle, so code that needs Sparkle stays behind `#if canImport(Sparkle)`.
- Local builds and releases use the existing `Image Preview Local Code Signing` certificate. Ad hoc signing changes the app's identity between builds, and macOS then asks again for access to protected folders.
- [Configuration/CodeSigning.xcconfig](Configuration/CodeSigning.xcconfig) selects the identity. [Configuration/image-preview-signing.pem](Configuration/image-preview-signing.pem) is its public certificate. Keep them consistent and use [Scripts/app-signature.sh](Scripts/app-signature.sh) to verify signing.
- The private key stays in the signing Mac's Keychain. Use the existing identity instead of generating a replacement to fix a build failure.
- Sparkle update signing uses a separate key under the Keychain account `local.image-preview`. Only release builds carry its public half, so local, QA and test builds never look for updates.
- Preserve the bundle identifier `local.image-preview` and the release asset name `ImagePreview-X.Y.Z-arm64.zip`. Installed copies find their updates through them.
- `make release` publishes from this Mac. Run it only when the user asks for a release. See [README.md](README.md) for the release steps.
