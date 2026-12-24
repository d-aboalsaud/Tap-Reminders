# Waqt Reminders (repo: Tap-Reminders)

SwiftUI iOS 17+ app, SwiftData storage, iPhone only. Bundle ID `com.tap.reminders`, team `LS39J8HZ3C`, scheme `Waqt`. The bundle ID still says "tap" because Apple never lets it change; everything else is named Waqt.
**Live on the App Store** since December 2026 (1.0.0, build 2). Every change ships as a new version.

## Naming
Always call the app **Waqt** (store name "Waqt Reminders") when talking to the owner, never "Tap". "Tap" survives only in the bundle ID and the GitHub repo name.

## Project layout
- `project.yml` is the source of truth (xcodegen). Edit it, never `Waqt.xcodeproj` by hand.
  On a Mac run `xcodegen generate`. Xcode Cloud regenerates it in `ci_scripts/ci_post_clone.sh`.
- `Waqt/Capture`: natural-language parser (`CaptureParser`) and voice capture
- `Waqt/Scheduling`: notifications, geofences, time/place "race" logic
- `WaqtTests`: unit tests (parser etc.). `WaqtUITests`: UI tests (`testStoreScreenshots` runs only with `STORE_SHOTS=1`)
- `docs/`: the public website (GitHub Pages). Don't put private notes there.
- `AppStore/`: listing text, screenshots, and the App Review reply (reuse it when submitting)
- `ROADMAP.md`: planned features

## Working without a Mac (cloud sessions)
There's no Xcode in the cloud, so you can't build, run the Simulator, or run tests there.
Make careful, small changes, keep `project.yml` in sync when adding files under existing folders (xcodegen picks up
files in `Waqt/` automatically), and push a branch / open a PR. Xcode Cloud builds `main` and sends it to TestFlight.

## Releasing
Bump `MARKETING_VERSION` (e.g. 1.0.1) in `project.yml` for a store update. Xcode Cloud sets the build number itself.
The owner approves each commit, push and merge.
