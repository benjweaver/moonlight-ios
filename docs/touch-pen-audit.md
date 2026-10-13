# Touch and Pencil audit

Branch `feature/touch-pen-input`. Read-only audit; nothing was built.

## Summary
- The client already sends Pencil input as pen events when the host advertises `LI_FF_PEN_TOUCH_EVENTS`: pressure, tilt, rotation, and hover. Multi-touch (`LiSendTouchEvent`) is never used.
- Gaps: no multi-touch, no eraser or barrel buttons (`UIPencilInteraction` is unused), no coalesced or predicted touches, no "Treat Pencil as pen" setting, and an unclamped pressure formula that divides by `sin(altitudeAngle)`.
- moonlight-common-c already has everything needed (`LiSendTouchEvent`, `LiSendPenEvent`, `LiGetHostFeatureFlags`), so no submodule update is required.
- The macOS host (Vibepollo) does not implement pen or touch; see `docs/vibepollo-macos-touch-pen-prompt.md`.

## Input pipeline (Limelight/Input)
- `StreamView.m` is the stream surface. It receives `touchesBegan/Moved/Ended/Cancelled` (lines ~321, 511, 588, 617), a pencil `UIHoverGestureRecognizer` (110-117), `UIPointerInteraction` (96), and two scroll pan recognizers (98-107).
- Handler selection is at `StreamView.m:69-74`: `RelativeTouchHandler` (trackpad) by default, `AbsoluteTouchHandler` (direct) when `settings.absoluteTouchMode`. tvOS uses relative only. Absolute mode forces on-screen controls off (79-81).
- Coordinates: `getVideoAreaSize` (179) computes the aspect-fit video rect inside the view bounds. `adjustCoordinatesForVideoArea` (187) subtracts the origin, nudges edges 1 pt, and clamps. Absolute mouse goes through `updateCursorLocation` (633-650) to `LiSendMousePositionEvent`.
- Pen: `sendStylusEvent` (243-276) maps touch phases to `LiSendPenEvent` with `LI_TOOL_TYPE_PEN`, buttons 0, and normalized x/y. Pressure is `(force/maximumPossibleForce)/sin(altitudeAngle)`, unclamped, with no zero guard (line ~273). Contact area is 0. `sendStylusHoverEvent` (279-318) sends HOVER and HOVER_LEAVE, using `zOffset` on iOS 16.1+ and azimuth/altitude on 16.4+.
- Gating is at `StreamView.m:248`. Without the host flag, Pencil falls through to the finger path.
- `touchesCancelled` sends pen events but ignores the return value (625-627).
- Other senders: `RelativeTouchHandler.m` (`LiSendMouseMoveEvent`, `LiSendHighResScrollEvent`, reference size 1280x720), `ControllerSupport.m` (GCMouse, controller touchpad). `Connection.m` has no input wrappers.

## Settings
- Core Data `Settings` entity (`Limelight.xcdatamodeld`, current version `Moonlight v1.10`) has `absoluteTouchMode` but no pen attributes. Adding one needs a new model version with lightweight migration.
- Plumbing: `DataManager.h/.m` (`saveSettingsWithBitrate...`), `TemporarySettings.h/.m`, `SettingsViewController.m` (touch mode selector at 243-244; on-screen controls selector disabled in absolute mode at 259-270).
- tvOS reads `Moonlight TV/Settings.bundle`; no iOS Settings.bundle exists.

## moonlight-common-c (submodule f900dd47, 2026-09-26)
- `LiSendTouchEvent(eventType, pointerId, x, y, pressureOrDistance, contactAreaMajor, contactAreaMinor, rotation)` and `LiSendPenEvent(eventType, toolType, penButtons, x, y, pressureOrDistance, contactAreaMajor, contactAreaMinor, rotation, tilt)`; `Limelight.h` ~615-682.
- Coordinates and pressure are normalized 0..1. Rotation is 0..360 degrees (`LI_ROT_UNKNOWN` 0xFFFF). Tilt is 0..90 degrees from vertical (`LI_TILT_UNKNOWN` 0xFF).
- Events: HOVER 0, DOWN 1, UP 2, MOVE 3, CANCEL 4, BUTTON_ONLY 5, HOVER_LEAVE 6, CANCEL_ALL 7. Tools: PEN 1, ERASER 2. Buttons: PRIMARY 1, SECONDARY 2, TERTIARY 4.
- Both calls return `LI_ERR_UNSUPPORTED` (-5501) unless the host flag `LI_FF_PEN_TOUCH_EVENTS` (0x01) is set. The flag comes from the RTSP `x-ss-general.featureFlags` line.
- Hover and move are sent unreliably and batched (1 ms interval). Pen move is unreliable only while button state is unchanged.

## Build
- Xcode 27.0. Simulators: iOS 27.0 and 17.0 (iOS 16.4 not installed). Simulator builds need no signing identity. Real devices need a signing change.
- Prebuilt FFmpeg, SDL2, and opus are committed in `libs/`. OpenSSL comes from SPM (`krzyzanowskim/OpenSSL-Package`, resolved to 3.6.3000).
- Submodules: `moonlight-common-c` and `X1Kit`, both initialized.
- Schemes: Moonlight, Moonlight TV, moonlight-common, moonlight-common-tv. iOS deployment target is `$(RECOMMENDED_IPHONEOS_DEPLOYMENT_TARGET)` (project default 15.0).
- `GCC_TREAT_WARNINGS_AS_ERRORS` is not set. Ben's rule is warnings as errors; enabling it repo-wide is out of scope, so keep new code warning-free.
- License: GPL-3.0.

## Host support (checked in ~/Dev/Vibepollo)
- Windows (10 1809+, `native_pen_touch` config) and Linux (inputtino) advertise `platform_caps::pen_touch`.
- macOS: `touch_update()` and `pen_update()` are empty stubs and `get_capabilities()` returns 0. Pen and touch events cannot work against a Mac host until that's implemented. Decision (Ben): client-only for now, tested against a Windows or Linux host.
