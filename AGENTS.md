# Bodega agent notes

Project overview, build/test/parity commands, `ui.js` driving rules, and release steps live in `README.md`. Only pitfalls not already covered there go here.

## CI and releases

- **Swift 6.2 type-checker on `macos-26` CI:** chaining 3+ overloaded SwiftUI presentation modifiers (`.sheet`, `.alert`, `.confirmationDialog`) in `ContentView.body` can compile on newer local Xcode while timing out on GitHub's `macos-26` runner. Keep presentation modifiers split across sub-views (`splitView` + `body`) with explicit `Binding<Bool>`.
- **Push `main` before tagging:** always push `main` and confirm CI passes on `macos-26` before pushing a `v*` tag (a tag immediately runs `.github/workflows/release.yml`).

## SwiftUI macOS quirks in this app

- **Package info panel:** keep `PackageInspector` as a trailing `HStack` panel controlled by `@State` rather than `NavigationSplitView.inspector` bound to a computed `Binding`, which failed to dismiss reliably and overlapped the titlebar.
- **Table cell clipping:** macOS SwiftUI `Table` cells do not clip overflowing `.fixedSize()` chips (`TagLabel`); keep `.frame(maxWidth: .infinity, alignment: .leading).clipped()` and column minimum widths on cells that contain tags so they never bleed into adjacent columns when narrow.
