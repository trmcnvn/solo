<p align="center">
  <img src="assets/AppIcon.png" alt="Solo app icon" width="128" height="128" />
</p>

# Solo

A lightweight native macOS menu bar window manager for **single-app floating mode**:

- Only the focused app stays visible in the foreground; other regular apps are hidden instantly in-process (`NSRunningApplication.hide()`), keeping macOS glass windows visually clean.
- Every standard window of the focused app fills its display's usable area with outer padding (default `20pt` on all sides).
- Popups, updaters, 1Password prompts, sheets, and Settings modals are detected across 3 layers and **left untouched** while keeping the underlying app visible behind them:
  1. **App & WindowServer layer filter**: ignores non-regular apps (`activationPolicy != .regular`) and non-normal layers (`CGWindowLayer != 0`).
  2. **Static Accessibility filter**: checks `AXRole`, `AXSubrole == AXStandardWindow`, `AXModal`, `AXFullScreen`, `AXMinimized`, `AXParent`, resizability (`AXSize` settable), and zoom/fullscreen button capability.
  3. **Expansion-readback guard**: if a window claims to be standard and resizable yet refuses to expand to `minExpansionRatio` (default `0.85`) of the padded frame, Solo rolls it back to its original frame, caches its `CGWindowID` as floating, and skips hiding the underlying app.

## Build & Install

```bash
# Run tests
swift test

# Build build/Solo.app
./scripts/build-app.sh

# Build and install into /Applications/Solo.app
./scripts/build-app.sh --install
```

## Setup

1. Launch `/Applications/Solo.app`.
2. Grant **Accessibility** permission to `Solo` in **System Settings → Privacy & Security → Accessibility**.
3. Optionally enable **Start at Login** from the Solo menu bar icon.

## Configuration

Adjust padding directly from the menu bar (**Padding** presets, `±4 pt`, or custom uniform/per-side values), or edit `~/.config/solo/config.json` (auto-created and hot-reloaded on save):

- `padding`: default `{ "top": 20, "right": 20, "bottom": 20, "left": 20 }`.
- `displayProfiles`: resolution- and name-based rulesets (`minWidth`, optional `maxWidth`, optional `displayNameContains`, optional `padding`, `hideOtherApps`, `enabled`). Most specific matching profile wins.
- `ignoreApps`: bundle IDs completely ignored (never managed, never hidden, never trigger hiding).
- `floatApps`: bundle IDs whose windows always float without hiding the active app.
- `manageApps`: bundle IDs whose standard windows are force-managed.
- `windowRules`: fine-grained overrides matching `bundleId`, `titleContains`, `titleRegex`, and/or `subrole` with `action: "manage" | "float" | "ignore"`.

## Debugging / Inspecting Windows

Click the Solo menu bar icon to see the live classification of the currently focused window, copy its full AX diagnostic, or set a one-click per-app override.

You can also inspect from the terminal (requires Accessibility permission for your terminal):

```bash
/Applications/Solo.app/Contents/MacOS/Solo --inspect
/Applications/Solo.app/Contents/MacOS/Solo --inspect-focused
```
