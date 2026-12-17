# Contributing to workin’ on it

Thanks for your interest in contributing to **workin’ on it**!

## Requirements

- macOS 14.0 or later
- Swift 6.0+ and Xcode Command Line Tools (`xcrun swift --version`)

## Project Layout

- `Sources/WorkinOnItCore/` — Pure Foundation core models and package validation (`AnimationPackage`, `AnimationLibrary`)
- `Sources/WorkinOnItApp/` — macOS AppKit / WebKit / Carbon / IOKit menu bar app and overlay windows
- `Resources/BuiltInAnimations/` — Built-in animation packages (default: `orbits`)
- `Tests/WorkinOnItCoreTests/` — Unit tests for core package logic
- `Scripts/build-app.sh` — Builds, bundles, and ad-hoc signs `WorkinOnIt.app`
- `docs/` — Documentation and animation authoring guides

## Development Workflow

1. Create a feature or fix branch from `main` (e.g. `feat/my-change` or `fix/my-fix`).
2. Run unit tests:
   ```bash
   xcrun swift test
   ```
3. Build and launch the macOS app bundle:
   ```bash
   /bin/zsh Scripts/build-app.sh "$PWD/.build/WorkinOnIt.app"
   /usr/bin/codesign --verify --strict "$PWD/.build/WorkinOnIt.app"
   /usr/bin/open "$PWD/.build/WorkinOnIt.app"
   ```
4. Open a pull request against `main` describing the change and how it was verified.

## Design Boundaries

- Keep external animation content strictly sandboxed (local files only; no network access or host control).
- Keep host responsibilities (window overlays, hotkeys, power assertions, AI status collection) cleanly separated from animation rendering.
