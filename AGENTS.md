# Image Preview development

Image Preview is a native macOS photo browser. Its interface is in English. Preserve source images during editing. Only rename or move files in response to an explicit action in the app. See [the spec](docs/specifikace.md) and [the performance measurements](docs/vykon.md).

## Verification

Build with `make build` and run `make test`. Use `make benchmark` for loading performance. Launch a test session using `open -n ".build/Image Preview.app" --args -ImagePreviewTestMode YES`. This avoids loading and saving the normal folder session. Verify changes against the real UI with the scenarios in [Tests/E2E.md](Tests/E2E.md). Test mode never saves the session, so restart scenarios need the isolated copy from `Scripts/make-qa-app.sh`. Report the tested revision, actual results and anything blocked or skipped. Use the bundled samples or disposable fixtures. Never modify original photos during verification.

Keep local builds, logs, signing secrets and user pictures out of Git. Keep commits local unless the user requests publication.
